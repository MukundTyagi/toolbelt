import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Video and audio work on AVFoundation, with ffmpeg used only where Apple's
/// frameworks can't (WebM/MKV/AVI input, WebM/MP3 output, nicer GIFs).
enum MediaEngine {
    enum Failure: LocalizedError {
        case unreadable(URL)
        case exportFailed(String)
        case noVideo, noAudio

        var errorDescription: String? {
            switch self {
            case let .unreadable(url): return "macOS can't open \(url.lastPathComponent)."
            case let .exportFailed(why): return "Export failed: \(why)"
            case .noVideo: return "This file has no video track."
            case .noAudio: return "This file has no audio track."
            }
        }
    }

    // MARK: - Export helper

    static func export(_ asset: AVAsset, preset: String, to out: URL, type: AVFileType,
                       metadata: [AVMetadataItem]? = nil, stripMetadata: Bool = false) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw Failure.exportFailed("preset \(preset) isn't available for this file")
        }
        guard session.supportedFileTypes.contains(type) else {
            throw Failure.exportFailed("can't write \(out.pathExtension.uppercased()) from this file")
        }
        session.outputURL = out
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        if stripMetadata {
            session.metadata = []
            session.metadataItemFilter = AVMetadataItemFilter.forSharing()
        }
        if let metadata { session.metadata = metadata }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { cont.resume() }
        }
        if session.status != .completed {
            try? FileManager.default.removeItem(at: out)
            throw Failure.exportFailed(session.error?.localizedDescription ?? "unknown error")
        }
    }

    static func asset(_ url: URL) async throws -> AVURLAsset {
        let asset = AVURLAsset(url: url)
        let playable = (try? await asset.load(.isExportable)) ?? false
        guard playable else { throw Failure.unreadable(url) }
        return asset
    }

    static func fileType(for ext: String) -> AVFileType {
        switch ext.lowercased() {
        case "mp4": return .mp4
        case "m4v": return .m4v
        case "m4a": return .m4a
        case "mov", "qt": return .mov
        default: return .mov
        }
    }

    // MARK: - Video convert

    enum VideoTarget: String, CaseIterable {
        case mp4, hevc, mov, gif, webm

        var title: String {
            switch self {
            case .mp4: return "MP4"
            case .hevc: return "HEVC"
            case .mov: return "MOV"
            case .gif: return "GIF"
            case .webm: return "WebM"
            }
        }

        var ext: String {
            switch self {
            case .mp4, .hevc: return "mp4"
            case .mov: return "mov"
            case .gif: return "gif"
            case .webm: return "webm"
            }
        }
    }

    static func convertVideo(_ url: URL, to target: VideoTarget) async throws -> URL {
        let out = OutputNamer.url(for: url, suffix: target == .hevc ? "HEVC" : "converted", ext: target.ext,
                                  preferPlainName: target != .hevc)
        switch target {
        case .gif:
            return try await makeGIF(url, to: out)
        case .webm:
            try await FFmpegBridge.run(["-i", url.path, "-c:v", "libvpx-vp9", "-b:v", "0", "-crf", "32",
                                        "-row-mt", "1", "-c:a", "libopus", "-b:a", "128k", out.path])
            return out
        default:
            break
        }

        if FFmpegOnlyFormats.needsFFmpeg(url) {
            let codec = target == .hevc ? ["-c:v", "hevc_videotoolbox", "-q:v", "60", "-tag:v", "hvc1"]
                                        : ["-c:v", "h264_videotoolbox", "-q:v", "65"]
            try await FFmpegBridge.run(["-i", url.path] + codec + ["-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", out.path])
            return out
        }

        let asset = try await asset(url)
        switch target {
        case .mp4:
            try await export(asset, preset: AVAssetExportPresetHighestQuality, to: out, type: .mp4)
        case .hevc:
            try await export(asset, preset: AVAssetExportPresetHEVCHighestQuality, to: out, type: .mp4)
        case .mov:
            do {
                try await export(asset, preset: AVAssetExportPresetPassthrough, to: out, type: .mov)
            } catch {
                try await export(asset, preset: AVAssetExportPresetHighestQuality, to: out, type: .mov)
            }
        default:
            break
        }
        return out
    }

    // MARK: - Shrink by resolution

    enum VideoSize: String, CaseIterable {
        case p1080, p720, p540

        var title: String {
            switch self {
            case .p1080: return "1080p"
            case .p720: return "720p"
            case .p540: return "540p"
            }
        }

        var preset: String {
            switch self {
            case .p1080: return AVAssetExportPreset1920x1080
            case .p720: return AVAssetExportPreset1280x720
            case .p540: return AVAssetExportPreset960x540
            }
        }

        var shortEdge: Int {
            switch self {
            case .p1080: return 1080
            case .p720: return 720
            case .p540: return 540
            }
        }
    }

    static func downscale(_ url: URL, to size: VideoSize) async throws -> URL {
        let out = OutputNamer.url(for: url, suffix: size.title, ext: "mp4")
        if FFmpegOnlyFormats.needsFFmpeg(url) {
            let scale = "scale='if(gt(iw,ih),-2,\(size.shortEdge))':'if(gt(iw,ih),\(size.shortEdge),-2)'"
            try await FFmpegBridge.run(["-i", url.path, "-vf", scale, "-c:v", "h264_videotoolbox", "-q:v", "60",
                                        "-c:a", "aac", "-b:a", "160k", "-movflags", "+faststart", out.path])
            return out
        }
        try await export(try await asset(url), preset: size.preset, to: out, type: .mp4)
        return out
    }

    // MARK: - Metadata

    /// Copies the streams untouched and drops container metadata (location,
    /// device, software, dates).
    static func stripMetadata(_ url: URL) async throws -> URL {
        let out = OutputNamer.url(for: url, suffix: "clean")
        if FFmpegOnlyFormats.needsFFmpeg(url) || !isAVContainer(url) {
            try await FFmpegBridge.run(["-i", url.path, "-map", "0", "-map_metadata", "-1", "-map_chapters", "-1",
                                        "-c", "copy", "-fflags", "+bitexact", out.path])
            return out
        }
        let asset = try await asset(url)
        try await export(asset, preset: AVAssetExportPresetPassthrough, to: out,
                         type: fileType(for: url.pathExtension), stripMetadata: true)
        // AVFoundation can carry some track-level items through; ffmpeg gives a
        // fully clean container when available.
        if FFmpegBridge.isAvailable, try await hasLeftoverMetadata(out) {
            try? FileManager.default.removeItem(at: out)
            try await FFmpegBridge.run(["-i", url.path, "-map", "0", "-map_metadata", "-1", "-map_chapters", "-1",
                                        "-c", "copy", "-fflags", "+bitexact", out.path])
        }
        return out
    }

    static func hasLeftoverMetadata(_ url: URL) async throws -> Bool {
        let asset = AVURLAsset(url: url)
        let items = try await asset.load(.metadata)
        return items.contains { item in
            guard let key = item.commonKey else { return true }
            return key != .commonKeyFormat   // "format" is structural, not personal
        }
    }

    static func isAVContainer(_ url: URL) -> Bool {
        ["mp4", "m4v", "mov", "qt", "m4a"].contains(url.pathExtension.lowercased())
    }

    static func writeMetadata(_ url: URL, fields: MetadataFields, stripFirst: Bool, to out: URL? = nil) async throws -> URL {
        let out = out ?? OutputNamer.url(for: url, suffix: "tagged")
        let asset = try await asset(url)
        var items: [AVMetadataItem] = []
        if !stripFirst {
            items = try await asset.load(.metadata)
            if case .clear = fields.location {
                items.removeAll { $0.commonKey == .commonKeyLocation || $0.identifier == .quickTimeMetadataLocationISO6709 }
            }
        }
        func add(_ identifier: AVMetadataIdentifier, _ value: Any) {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as? NSCopying & NSObjectProtocol
            item.extendedLanguageTag = "und"
            items.removeAll { $0.identifier == identifier }
            items.append(item)
        }
        let isMOV = fileType(for: url.pathExtension) == .mov
        if !fields.title.isEmpty {
            add(.commonIdentifierTitle, fields.title)
            add(isMOV ? .quickTimeMetadataTitle : .iTunesMetadataSongName, fields.title)
        }
        if !fields.author.isEmpty {
            add(.commonIdentifierArtist, fields.author)
            add(isMOV ? .quickTimeMetadataArtist : .iTunesMetadataArtist, fields.author)
        }
        if !fields.copyright.isEmpty {
            add(.commonIdentifierCopyrights, fields.copyright)
            add(isMOV ? .quickTimeMetadataCopyright : .iTunesMetadataCopyright, fields.copyright)
        }
        if !fields.description.isEmpty {
            add(.commonIdentifierDescription, fields.description)
            add(isMOV ? .quickTimeMetadataDescription : .iTunesMetadataDescription, fields.description)
        }
        if !fields.keywords.isEmpty, isMOV {
            add(.quickTimeMetadataKeywords, fields.keywords.joined(separator: ", "))
        }
        if let date = fields.date {
            let iso = ISO8601DateFormatter().string(from: date)
            add(.commonIdentifierCreationDate, iso)
            if isMOV { add(.quickTimeMetadataCreationDate, iso) }
        }
        if case let .set(lat, lon) = fields.location {
            let iso6709 = String(format: "%+09.5f%+010.5f/", lat, lon)
            add(.quickTimeMetadataLocationISO6709, iso6709)
        }
        try await export(asset, preset: AVAssetExportPresetPassthrough, to: out,
                         type: fileType(for: url.pathExtension), metadata: items)
        return out
    }

    static func readFields(_ url: URL) async -> MetadataFields {
        guard let items = try? await AVURLAsset(url: url).load(.commonMetadata) else { return MetadataFields() }
        var f = MetadataFields()
        for item in items {
            let value = (try? await item.load(.stringValue)) ?? ""
            switch item.commonKey {
            case .commonKeyTitle?: f.title = value
            case .commonKeyArtist?, .commonKeyAuthor?, .commonKeyCreator?: if f.author.isEmpty { f.author = value }
            case .commonKeyCopyrights?: f.copyright = value
            case .commonKeyDescription?: f.description = value
            case .commonKeyCreationDate?: f.date = ISO8601DateFormatter().date(from: value)
            default: break
            }
        }
        return f
    }

    // MARK: - Frames, GIF, audio extraction

    static func grabFrame(_ url: URL) async throws -> URL {
        let out = OutputNamer.url(for: url, suffix: "frame", ext: "png")
        if FFmpegOnlyFormats.needsFFmpeg(url) {
            try await FFmpegBridge.run(["-ss", "1", "-i", url.path, "-frames:v", "1", out.path])
            return out
        }
        let asset = try await asset(url)
        let duration = try await asset.load(.duration)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let time = CMTimeMultiplyByFloat64(duration, multiplier: 0.5)
        let (image, _) = try await generator.image(at: time)
        try ImageEngine.write(image, properties: [:], type: UTType.png.identifier, to: out)
        return out
    }

    static func makeGIF(_ url: URL, to out: URL) async throws -> URL {
        if FFmpegBridge.isAvailable {
            let filter = "fps=12,scale='min(540,iw)':-2:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4"
            try await FFmpegBridge.run(["-t", "30", "-i", url.path, "-vf", filter, "-loop", "0", out.path])
            return out
        }
        let asset = try await asset(url)
        let duration = min(try await asset.load(.duration).seconds, 20)
        let fps = 10.0
        let count = max(1, Int(duration * fps))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)

        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw Failure.exportFailed("couldn't create the GIF")
        }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary
        for i in 0..<count {
            let t = CMTime(seconds: Double(i) / fps, preferredTimescale: 600)
            if let (image, _) = try? await generator.image(at: t) {
                CGImageDestinationAddImage(dest, image, frameProps)
            }
        }
        guard CGImageDestinationFinalize(dest) else { throw Failure.exportFailed("couldn't finish the GIF") }
        return out
    }

    static func extractAudio(_ url: URL) async throws -> URL {
        let out = OutputNamer.url(for: url, suffix: "audio", ext: "m4a", preferPlainName: true)
        if FFmpegOnlyFormats.needsFFmpeg(url) {
            try await FFmpegBridge.run(["-i", url.path, "-vn", "-c:a", "aac", "-b:a", "192k", out.path])
            return out
        }
        let asset = try await asset(url)
        guard !(try await asset.loadTracks(withMediaType: .audio)).isEmpty else { throw Failure.noAudio }
        try await export(asset, preset: AVAssetExportPresetAppleM4A, to: out, type: .m4a)
        return out
    }

    // MARK: - Audio convert / shrink

    enum AudioTarget: String, CaseIterable {
        case m4a, wav, aiff, flac, mp3

        var title: String { rawValue.uppercased() }
    }

    static func convertAudio(_ url: URL, to target: AudioTarget, bitrate: Int = 256_000) async throws -> URL {
        let out = OutputNamer.url(for: url, suffix: target == .m4a && url.pathExtension.lowercased() == "m4a" ? "\(bitrate / 1000)k" : "converted",
                                  ext: target.rawValue, preferPlainName: target.rawValue != url.pathExtension.lowercased())
        if target == .mp3 || FFmpegOnlyFormats.needsFFmpeg(url) {
            let codec: [String]
            switch target {
            case .mp3: codec = ["-c:a", "libmp3lame", "-b:a", "\(min(bitrate, 320_000) / 1000)k"]
            case .m4a: codec = ["-c:a", "aac", "-b:a", "\(bitrate / 1000)k"]
            case .wav: codec = ["-c:a", "pcm_s16le"]
            case .aiff: codec = ["-c:a", "pcm_s16be"]
            case .flac: codec = ["-c:a", "flac"]
            }
            try await FFmpegBridge.run(["-i", url.path, "-vn"] + codec + [out.path])
            return out
        }

        if target == .m4a {
            try await encodeAAC(url, to: out, bitrate: bitrate)
            return out
        }

        // Lossless targets: decode with AVAudioFile and write PCM / FLAC.
        // Video files: pull the audio out first.
        var input = url
        var scratch: URL?
        defer { if let scratch { try? FileManager.default.removeItem(at: scratch) } }
        if FileKind.of(url) == .video {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("toolbelt-\(UUID().uuidString).m4a")
            try await export(try await asset(url), preset: AVAssetExportPresetAppleM4A, to: tmp, type: .m4a)
            scratch = tmp
            input = tmp
        }

        let reader = try AVAudioFile(forReading: input)
        let format = reader.processingFormat
        var settings: [String: Any] = [
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
        ]
        if target == .flac {
            settings[AVFormatIDKey] = kAudioFormatFLAC
        } else {
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 16
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = target == .aiff
            settings[AVLinearPCMIsNonInterleaved] = false
        }
        // AVAudioFile picks the container from the extension. Scope the writer
        // so it's closed (and the file finalised) before we return.
        do {
            let writer = try AVAudioFile(forWriting: out, settings: settings,
                                         commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768) else {
                throw Failure.exportFailed("couldn't allocate an audio buffer")
            }
            while reader.framePosition < reader.length {
                try reader.read(into: buffer)
                if buffer.frameLength == 0 { break }
                try writer.write(from: buffer)
            }
        }
        return out
    }

    /// AAC at a chosen bitrate. AVAudioFile ignores AVEncoderBitRateKey, so
    /// this goes through AVAssetReader → AVAssetWriter, which honours it.
    /// Works for video files too (it reads their first audio track).
    static func encodeAAC(_ url: URL, to out: URL, bitrate: Int) async throws {
        let asset = try await asset(url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw Failure.noAudio }
        let descs = try await track.load(.formatDescriptions)
        var channels = 2
        var sampleRate = 44_100.0
        if let d = descs.first, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee {
            channels = Int(max(1, min(2, asbd.mChannelsPerFrame)))
            sampleRate = min(48_000, max(8_000, asbd.mSampleRate))
        }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)

        let writer = try AVAssetWriter(outputURL: out, fileType: .m4a)
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: min(bitrate, 160_000 * channels),
        ])
        input.expectsMediaDataInRealTime = false
        writer.add(input)

        guard reader.startReading() else { throw Failure.exportFailed(reader.error?.localizedDescription ?? "couldn't read audio") }
        guard writer.startWriting() else { throw Failure.exportFailed(writer.error?.localizedDescription ?? "couldn't write audio") }
        writer.startSession(atSourceTime: .zero)

        let queue = DispatchQueue(label: "toolbelt.aac")
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData {
                    if let sample = output.copyNextSampleBuffer() {
                        input.append(sample)
                    } else {
                        input.markAsFinished()
                        cont.resume()
                        return
                    }
                }
            }
        }
        await writer.finishWriting()
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: out)
            throw Failure.exportFailed(writer.error?.localizedDescription ?? "AAC encode failed")
        }
    }
}

/// Runs the user's ffmpeg (Homebrew or similar) when it's installed.
enum FFmpegBridge {
    static var isAvailable: Bool { (try? FFmpegLocator.url(for: .ffmpeg)) != nil }
    static var probeAvailable: Bool { (try? FFmpegLocator.url(for: .ffprobe)) != nil }

    static func run(_ arguments: [String]) async throws {
        guard let ffmpeg = try? FFmpegLocator.url(for: .ffmpeg) else { throw ActionError.needsFFmpeg }
        try await ProcessRunner.runChecked(ffmpeg, ["-hide_banner", "-nostdin", "-y", "-loglevel", "error"] + arguments)
    }
}
