// Adapted from Compressaton, a target-size compressor by the same author.
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Reads technical details out of a media file: ffprobe for anything with a
/// timeline, ImageIO for stills (it knows about orientation and alpha in a way
/// ffprobe doesn't, and costs no subprocess).
enum MediaInspector {

    enum InspectionError: LocalizedError {
        case unreadable(URL)
        case noVideoStream(URL)
        case zeroDuration(URL)

        var errorDescription: String? {
            switch self {
            case let .unreadable(url):
                return "Can't read \(url.lastPathComponent) — the file may be corrupt or an unsupported format."
            case let .noVideoStream(url):
                return "\(url.lastPathComponent) has no video track to compress."
            case let .zeroDuration(url):
                return "\(url.lastPathComponent) reports zero duration, so there's no way to compute a bitrate."
            }
        }
    }

    static func inspect(_ url: URL) async throws -> MediaInfo {
        let kind = MediaKindDetector.kind(for: url)

        // Try the cheap, precise path first for anything that looks like a still.
        if kind == .image || kind == nil {
            if let info = inspectImage(url) { return info }
        }

        // Everything else (and any still ImageIO couldn't open) goes to ffprobe.
        let probed = try await probe(url)
        if kind == nil, probed.kind == .image, let imageInfo = inspectImage(url) {
            return imageInfo
        }
        return probed
    }

    // MARK: - Images (ImageIO)

    static func inspectImage(_ url: URL) -> MediaInfo? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let uti = CGImageSourceGetType(source) as String?,
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }

        let pixelWidth = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let pixelHeight = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }

        // EXIF orientations 5–8 mean the stored buffer is transposed relative
        // to how it should be shown.
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let swapped = (5...8).contains(orientation)
        let displayWidth = swapped ? pixelHeight : pixelWidth
        let displayHeight = swapped ? pixelWidth : pixelHeight

        let hasAlpha = props[kCGImagePropertyHasAlpha] as? Bool ?? false
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0

        let formatName = UTType(uti)?.preferredFilenameExtension
            ?? url.pathExtension.lowercased()

        return MediaInfo(
            url: url,
            kind: .image,
            fileSize: fileSize,
            formatName: formatName,
            duration: nil,
            overallBitrate: nil,
            video: nil,
            audio: nil,
            imagePixelSize: (width: displayWidth, height: displayHeight),
            imageHasAlpha: hasAlpha
        )
    }

    // MARK: - Anything with a timeline (ffprobe)

    static func probe(_ url: URL) async throws -> MediaInfo {
        let ffprobe = try FFmpegLocator.url(for: .ffprobe)

        let result = try await ProcessRunner.run(ffprobe, [
            "-v", "error",
            "-print_format", "json",
            "-show_format",
            "-show_streams",
            url.path,
        ])

        guard result.succeeded,
              let data = result.stdout.data(using: .utf8),
              let output = try? JSONDecoder().decode(FFProbeOutput.self, from: data)
        else {
            throw InspectionError.unreadable(url)
        }

        let streams = output.streams ?? []
        let videoStream = streams.first { $0.codec_type == "video" }
        let audioStream = streams.first { $0.codec_type == "audio" }

        let fileSize = output.format?.size.flatMap { Int($0) }
            ?? (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            ?? 0

        let duration = output.format?.duration.flatMap(Double.init)
            ?? videoStream?.duration.flatMap(Double.init)

        var video: VideoStreamInfo?
        if let vs = videoStream {
            let width = vs.width ?? vs.coded_width ?? 0
            let height = vs.height ?? vs.coded_height ?? 0
            guard width > 0, height > 0 else { throw InspectionError.noVideoStream(url) }

            video = VideoStreamInfo(
                codec: vs.codec_name ?? "unknown",
                codecLongName: vs.codec_long_name,
                width: width,
                height: height,
                rotation: rotation(from: vs),
                frameRate: frameRate(from: vs),
                bitrate: vs.bit_rate.flatMap { Int($0) },
                pixelFormat: vs.pix_fmt,
                frameCount: vs.nb_frames.flatMap { Int($0) },
                colorTransfer: vs.color_transfer,
                colorPrimaries: vs.color_primaries,
                colorSpace: vs.color_space
            )
        }

        var audio: AudioStreamInfo?
        if let audioStream {
            audio = AudioStreamInfo(
                codec: audioStream.codec_name ?? "unknown",
                channels: audioStream.channels ?? 2,
                sampleRate: audioStream.sample_rate.flatMap { Int($0) },
                bitrate: audioStream.bit_rate.flatMap { Int($0) }
            )
        }

        // A single-frame "video" with no duration is a still image that
        // happened to reach ffprobe (an obscure format ImageIO declined).
        let looksLikeStill = (duration ?? 0) <= 0
            && (video?.frameCount ?? 0) <= 1
            && audio == nil

        let kind: MediaKind = looksLikeStill ? .image : .video

        if kind == .video {
            guard video != nil else { throw InspectionError.noVideoStream(url) }
            guard let d = duration, d > 0 else { throw InspectionError.zeroDuration(url) }
        }

        return MediaInfo(
            url: url,
            kind: kind,
            fileSize: fileSize,
            formatName: output.format?.format_name?
                .split(separator: ",").first.map(String.init)
                ?? url.pathExtension.lowercased(),
            duration: kind == .video ? duration : nil,
            overallBitrate: output.format?.bit_rate.flatMap { Int($0) },
            video: video,
            audio: audio,
            imagePixelSize: kind == .image && video != nil
                ? (width: video!.displayWidth, height: video!.displayHeight)
                : nil,
            imageHasAlpha: video?.hasAlpha ?? false
        )
    }

    // MARK: - Field parsing

    /// ffprobe reports rotation either as a Display Matrix side-data entry
    /// (modern) or a `rotate` tag (legacy MOV/MP4). Normalise to 0/90/180/270.
    private static func rotation(from stream: FFProbeOutput.Stream) -> Int {
        var degrees: Double?

        if let matrix = stream.side_data_list?.first(where: {
            $0.side_data_type?.localizedCaseInsensitiveContains("display matrix") == true
        }) {
            degrees = matrix.rotation
        }
        if degrees == nil, let tag = stream.tags?["rotate"] {
            degrees = Double(tag)
        }

        guard let raw = degrees, raw.isFinite else { return 0 }

        // Snap to the nearest quarter turn; a display matrix can carry tiny
        // floating-point drift that would otherwise fail an == 90 check.
        let snapped = (raw / 90).rounded() * 90
        return ((Int(snapped) % 360) + 360) % 360
    }

    /// Parses ffprobe's rational frame rates ("30000/1001" → 29.97).
    /// Prefers the average rate, which is truthful for variable-frame-rate
    /// phone footage where `r_frame_rate` reports an absurd base like 600.
    private static func frameRate(from stream: FFProbeOutput.Stream) -> Double {
        func parse(_ text: String?) -> Double? {
            guard let text else { return nil }
            let parts = text.split(separator: "/")
            if parts.count == 2,
               let num = Double(parts[0]), let den = Double(parts[1]), den > 0 {
                let value = num / den
                return value.isFinite && value > 0 && value < 1000 ? value : nil
            }
            return Double(text).flatMap { $0 > 0 && $0 < 1000 ? $0 : nil }
        }
        return parse(stream.avg_frame_rate) ?? parse(stream.r_frame_rate) ?? 30
    }
}

// MARK: - ffprobe JSON shape

private struct FFProbeOutput: Decodable {
    struct Format: Decodable {
        let filename: String?
        let format_name: String?
        let format_long_name: String?
        let duration: String?
        let size: String?
        let bit_rate: String?
    }

    struct SideData: Decodable {
        let side_data_type: String?
        let rotation: Double?
    }

    struct Stream: Decodable {
        let index: Int?
        let codec_name: String?
        let codec_long_name: String?
        let codec_type: String?
        let width: Int?
        let height: Int?
        let coded_width: Int?
        let coded_height: Int?
        let pix_fmt: String?
        let color_transfer: String?
        let color_primaries: String?
        let color_space: String?
        let r_frame_rate: String?
        let avg_frame_rate: String?
        let bit_rate: String?
        let nb_frames: String?
        let duration: String?
        let channels: Int?
        let sample_rate: String?
        let side_data_list: [SideData]?
        let tags: LenientStringDictionary?
    }

    let streams: [Stream]?
    let format: Format?
}

/// ffprobe tag values are usually strings but occasionally decode as numbers.
/// A strict `[String: String]` would fail the whole probe over one odd tag.
private struct LenientStringDictionary: Decodable {
    let values: [String: String]

    subscript(key: String) -> String? { values[key] }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        var result: [String: String] = [:]
        for key in container.allKeys {
            if let string = try? container.decode(String.self, forKey: key) {
                result[key.stringValue] = string
            } else if let double = try? container.decode(Double.self, forKey: key) {
                result[key.stringValue] = String(double)
            } else if let bool = try? container.decode(Bool.self, forKey: key) {
                result[key.stringValue] = String(bool)
            }
        }
        values = result
    }
}
