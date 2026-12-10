// Adapted from Compressaton, a target-size compressor by the same author.
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

/// Compresses stills to a byte budget.
///
/// The approach is a binary search on encoder quality, run entirely in memory:
/// encoding a JPEG is fast enough that a dozen attempts cost a fraction of a
/// second, and that gets us to the *highest quality that still fits* rather
/// than a guess. When even the quality floor overshoots, an outer loop shrinks
/// the pixel dimensions and searches again.
enum ImageCompressor {

    /// How many quality probes per scale. Each halves the interval, so 10 gets
    /// us within ~0.1% of the ideal quality value.
    private static let qualityIterations = 10

    /// Ceiling on downscale rounds before we give up and report a miss.
    private static let maxScaleAttempts = 8

    static func compress(
        info: MediaInfo,
        targetBytes: Int,
        settings: ImageSettings,
        destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> CompressionOutcome {

        // An unreadable source might still be something ffmpeg can decode
        // (JPEG XL variants, exotic RAW, PPM oddities). Transcode to PNG in a
        // temp file and run the normal pipeline on that.
        var workingURL = info.url
        var scratch: URL?
        defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }

        let directlyReadable = CGImageSourceCreateWithURL(info.url as CFURL, nil)
            .map { CGImageSourceGetCount($0) > 0 } ?? false
        if !directlyReadable {
            let converted = try await transcodeToPNGViaFFmpeg(info.url)
            scratch = converted
            workingURL = converted
        }

        guard let source = CGImageSourceCreateWithURL(workingURL as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else {
            throw CompressionError.cannotReadImage(info.url)
        }

        let format = try resolveFormat(settings.format, info: info)
        let metadata = settings.stripMetadata ? [:] : preservedMetadata(from: props)

        let pixelWidth = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let pixelHeight = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let transposed = (5...8).contains(orientation)
        let displayLongEdge = max(
            transposed ? pixelHeight : pixelWidth,
            transposed ? pixelWidth : pixelHeight
        )
        guard displayLongEdge > 0 else { throw CompressionError.cannotReadImage(info.url) }

        // Nothing to do: already small enough, no resize asked for, and we
        // aren't being asked to change format. Copying is more honest than
        // re-encoding something that would only get worse.
        let formatUnchanged = settings.format == .auto
            || format.uti == (CGImageSourceGetType(source) as String?)
        if info.fileSize <= targetBytes, settings.maxDimension == nil, formatUnchanged, scratch == nil {
            try copyFile(from: info.url, to: destination)
            let size = fileSize(destination)
            return CompressionOutcome(
                outputURL: destination,
                outputBytes: size,
                targetBytes: targetBytes,
                originalBytes: info.fileSize,
                hitTarget: true,
                detail: "Already under target — copied unchanged",
                warning: nil
            )
        }

        var longEdge = min(settings.maxDimension ?? displayLongEdge, displayLongEdge)
        var attempt = 0
        var fallback: (data: Data, quality: Double?, longEdge: Int)?

        while attempt < maxScaleAttempts {
            try Task.checkCancellation()
            progress(Double(attempt) / Double(maxScaleAttempts) * 0.9)

            let image = try renderImage(from: source, longEdge: longEdge)
            let renderedLongEdge = max(image.width, image.height)

            if format.supportsLossyQuality {
                switch searchQuality(
                    image: image,
                    format: format,
                    metadata: metadata,
                    targetBytes: targetBytes,
                    floor: settings.minQuality
                ) {
                case let .fits(data, quality):
                    try write(data, to: destination)
                    progress(1.0)
                    return outcome(
                        destination: destination,
                        data: data,
                        targetBytes: targetBytes,
                        info: info,
                        format: format,
                        quality: quality,
                        image: image,
                        resized: renderedLongEdge < displayLongEdge,
                        hitTarget: true,
                        warning: nil
                    )

                case let .overshootsAtFloor(floorData):
                    fallback = (floorData, settings.minQuality, renderedLongEdge)
                    guard settings.allowDownscale else {
                        try write(floorData, to: destination)
                        progress(1.0)
                        return outcome(
                            destination: destination,
                            data: floorData,
                            targetBytes: targetBytes,
                            info: info,
                            format: format,
                            quality: settings.minQuality,
                            image: image,
                            resized: renderedLongEdge < displayLongEdge,
                            hitTarget: false,
                            warning: "Couldn't reach \(ByteSize.format(targetBytes)) "
                                   + "without resizing, and resizing is switched off."
                        )
                    }
                    // Lossy file size tracks pixel count fairly linearly at a
                    // fixed quality, so scale the *linear* dimension by the
                    // square root of how far over we are.
                    longEdge = nextLongEdge(
                        current: renderedLongEdge,
                        actualBytes: floorData.count,
                        targetBytes: targetBytes
                    )

                case let .failed(reason):
                    throw CompressionError.encodeFailed(reason)
                }
            } else {
                // Lossless (PNG): pixels are the only dial.
                guard let data = encode(image, format: format, quality: nil, metadata: metadata) else {
                    throw CompressionError.encodeFailed("\(format.displayName) encoder rejected the image")
                }
                fallback = (data, nil, renderedLongEdge)

                if data.count <= targetBytes {
                    try write(data, to: destination)
                    progress(1.0)
                    return outcome(
                        destination: destination,
                        data: data,
                        targetBytes: targetBytes,
                        info: info,
                        format: format,
                        quality: nil,
                        image: image,
                        resized: renderedLongEdge < displayLongEdge,
                        hitTarget: true,
                        warning: nil
                    )
                }
                guard settings.allowDownscale else { break }
                longEdge = nextLongEdge(
                    current: renderedLongEdge,
                    actualBytes: data.count,
                    targetBytes: targetBytes
                )
            }

            // Below this the result stops being a usable picture.
            if longEdge < 64 { break }
            attempt += 1
        }

        // Out of attempts. Write the best we managed and say so honestly.
        guard let best = fallback else {
            throw CompressionError.encodeFailed("no encode attempt produced usable data")
        }
        try write(best.data, to: destination)
        progress(1.0)

        return CompressionOutcome(
            outputURL: destination,
            outputBytes: best.data.count,
            targetBytes: targetBytes,
            originalBytes: info.fileSize,
            hitTarget: best.data.count <= targetBytes,
            detail: describe(format: format, quality: best.quality, longEdge: best.longEdge, resized: true),
            warning: "Stopped at \(ByteSize.format(best.data.count)) — going smaller would "
                   + "drop below \(Int(settings.minQuality * 100))% quality or 64 px."
        )
    }

    // MARK: - Quality search

    private enum QualitySearch {
        case fits(data: Data, quality: Double)
        case overshootsAtFloor(floorData: Data)
        case failed(reason: String)
    }

    /// Finds the highest quality whose encoded size still fits the budget.
    private static func searchQuality(
        image: CGImage,
        format: ImageOutputFormat,
        metadata: [CFString: Any],
        targetBytes: Int,
        floor: Double
    ) -> QualitySearch {
        func size(at quality: Double) -> Data? {
            encode(image, format: format, quality: quality, metadata: metadata)
        }

        // If maximum quality already fits, there's nothing to search for.
        guard let atMax = size(at: 1.0) else {
            return .failed(reason: "\(format.displayName) encoder returned no data")
        }
        if atMax.count <= targetBytes {
            return .fits(data: atMax, quality: 1.0)
        }

        // If the floor still overshoots, quality alone can't save us.
        guard let atFloor = size(at: floor) else {
            return .failed(reason: "\(format.displayName) encoder returned no data")
        }
        if atFloor.count > targetBytes {
            return .overshootsAtFloor(floorData: atFloor)
        }

        var low = floor          // known to fit
        var high = 1.0           // known to overshoot
        var best = atFloor
        var bestQuality = floor

        for _ in 0..<qualityIterations {
            let mid = (low + high) / 2
            guard let data = size(at: mid) else { break }
            if data.count <= targetBytes {
                best = data
                bestQuality = mid
                low = mid
            } else {
                high = mid
            }
        }

        return .fits(data: best, quality: bestQuality)
    }

    // MARK: - Rendering

    /// Decodes at (or below) `longEdge`, baking EXIF orientation into the
    /// pixels so the output can't come out sideways in a viewer that ignores
    /// the tag. ImageIO won't upscale, so passing the native size is a no-op.
    private static func renderImage(from source: CGImageSource, longEdge: Int) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,   // never reuse an embedded preview
            kCGImageSourceCreateThumbnailWithTransform: true,     // apply EXIF orientation
            kCGImageSourceThumbnailMaxPixelSize: max(64, longEdge),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw CompressionError.encodeFailed("couldn't decode the image at \(longEdge) px")
        }
        return image
    }

    private static func encode(
        _ image: CGImage,
        format: ImageOutputFormat,
        quality: Double?,
        metadata: [CFString: Any]
    ) -> Data? {
        guard let uti = format.uti else { return nil }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            buffer as CFMutableData, uti as CFString, 1, nil
        ) else { return nil }

        var properties = metadata
        if let quality {
            properties[kCGImageDestinationLossyCompressionQuality] = quality
        }

        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return buffer as Data
    }

    /// Scale the linear dimension by √(target/actual): lossy size tracks pixel
    /// count, and pixel count is the square of the edge length. The 0.97 nudge
    /// biases slightly small so we converge from below instead of oscillating.
    private static func nextLongEdge(current: Int, actualBytes: Int, targetBytes: Int) -> Int {
        guard actualBytes > 0 else { return current / 2 }
        let ratio = Double(targetBytes) / Double(actualBytes)
        let scale = (sqrt(ratio) * 0.97).clamped(to: 0.3...0.92)
        return max(32, Int(Double(current) * scale))
    }

    // MARK: - Format resolution

    /// Decides the output format from the source's properties alone.
    ///
    /// Deliberately free of any CGImageSource: the queue calls this up front to
    /// work out the output file's extension, and it has to agree exactly with
    /// what `compress` goes on to write.
    static func resolvedFormat(
        for requested: ImageOutputFormat,
        info: MediaInfo
    ) -> ImageOutputFormat {
        if requested != .auto {
            return requested.isWritableOnThisSystem ? requested : .jpeg
        }

        // Transparency has to survive, so JPEG is off the table.
        if info.imageHasAlpha {
            for candidate in [ImageOutputFormat.heic, .webp, .png]
            where candidate.isWritableOnThisSystem {
                return candidate
            }
            return .png
        }

        // Staying in HEIC keeps the size advantage the source already had.
        let source = info.formatName.lowercased()
        if source == "heic" || source == "heif",
           ImageOutputFormat.heic.isWritableOnThisSystem {
            return .heic
        }

        return .jpeg
    }

    private static func resolveFormat(
        _ requested: ImageOutputFormat,
        info: MediaInfo
    ) throws -> ImageOutputFormat {
        if requested != .auto, !requested.isWritableOnThisSystem {
            throw CompressionError.noWritableFormat(requested.displayName)
        }
        return resolvedFormat(for: requested, info: info)
    }

    private static func preservedMetadata(from props: [CFString: Any]) -> [CFString: Any] {
        var out: [CFString: Any] = [:]

        for key in [
            kCGImagePropertyExifDictionary,
            kCGImagePropertyGPSDictionary,
            kCGImagePropertyIPTCDictionary,
            kCGImagePropertyTIFFDictionary,
        ] {
            if let dict = props[key] as? [CFString: Any] {
                out[key] = dict
            }
        }

        // Orientation is baked into the pixels now, so every surviving tag has
        // to read "up" or viewers will rotate it a second time.
        out[kCGImagePropertyOrientation] = 1
        if var tiff = out[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            out[kCGImagePropertyTIFFDictionary] = tiff
        }

        // These record the *original* dimensions and would be a lie after a
        // resize; ImageIO fills in correct ones when they're absent.
        if var exif = out[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
            exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
            out[kCGImagePropertyExifDictionary] = exif
        }

        return out
    }

    // MARK: - ffmpeg fallback

    /// Last resort for stills ImageIO declines to open. ffmpeg decodes far more
    /// image formats than ImageIO does; PNG is a lossless handoff.
    private static func transcodeToPNGViaFFmpeg(_ url: URL) async throws -> URL {
        let ffmpeg = try FFmpegLocator.url(for: .ffmpeg)
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("compressaton-\(UUID().uuidString).png")

        _ = try await ProcessRunner.runChecked(ffmpeg, [
            "-hide_banner", "-nostdin", "-y",
            "-i", url.path,
            "-frames:v", "1",
            scratch.path,
        ])

        guard FileManager.default.fileExists(atPath: scratch.path) else {
            throw CompressionError.cannotReadImage(url)
        }
        return scratch
    }

    // MARK: - Output helpers

    private static func outcome(
        destination: URL,
        data: Data,
        targetBytes: Int,
        info: MediaInfo,
        format: ImageOutputFormat,
        quality: Double?,
        image: CGImage,
        resized: Bool,
        hitTarget: Bool,
        warning: String?
    ) -> CompressionOutcome {
        CompressionOutcome(
            outputURL: destination,
            outputBytes: data.count,
            targetBytes: targetBytes,
            originalBytes: info.fileSize,
            hitTarget: hitTarget,
            detail: describe(
                format: format,
                quality: quality,
                longEdge: max(image.width, image.height),
                resized: resized,
                dimensions: (image.width, image.height)
            ),
            warning: warning
        )
    }

    private static func describe(
        format: ImageOutputFormat,
        quality: Double?,
        longEdge: Int,
        resized: Bool,
        dimensions: (Int, Int)? = nil
    ) -> String {
        var parts = [format.displayName]
        if let quality {
            parts.append("quality \(Int((quality * 100).rounded()))%")
        }
        if resized {
            if let dimensions {
                parts.append("\(dimensions.0)×\(dimensions.1)")
            } else {
                parts.append("resized to \(longEdge) px")
            }
        }
        return parts.joined(separator: " · ")
    }

    private static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    private static func copyFile(from source: URL, to destination: URL) throws {
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        // Toolbelt: never delete a file that appeared under this name meanwhile.
        if FileManager.default.fileExists(atPath: destination.path) {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination.path])
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    private static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
}
