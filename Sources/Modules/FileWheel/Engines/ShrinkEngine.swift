import AVFoundation
import Foundation

/// "Shrink to a size" on top of Compressaton's engines: a quality binary
/// search for stills, bitrate arithmetic + two-pass ffmpeg for video.
enum ShrinkEngine {
    struct Result {
        let url: URL
        let summary: String
    }

    static func shrinkImage(_ url: URL, target: TargetMode) async throws -> Result {
        guard let info = MediaInspector.inspectImage(url) else { throw ImageEngine.Failure.unreadable(url) }
        let settings = ImageSettings.default
        let format = ImageCompressor.resolvedFormat(for: settings.format, info: info)
        let out = OutputNamer.url(for: url, suffix: "small", ext: format.fileExtension)
        let targetBytes = target.targetBytes(originalBytes: info.fileSize)
        if info.fileSize <= targetBytes {
            throw ActionError.unsupported("\(url.lastPathComponent) is already \(ByteSize.format(info.fileSize)), under \(ByteSize.format(targetBytes)).")
        }
        let outcome = try await ImageCompressor.compress(info: info, targetBytes: targetBytes, settings: settings,
                                                         destination: out, progress: { _ in })
        return Result(url: outcome.outputURL, summary: summary(outcome))
    }

    static var canShrinkVideoToSize: Bool { FFmpegBridge.isAvailable && FFmpegBridge.probeAvailable }

    static func shrinkVideo(_ url: URL, target: TargetMode) async throws -> Result {
        guard canShrinkVideoToSize else { throw ActionError.needsFFmpeg }
        let info = try await MediaInspector.probe(url)
        let targetBytes = target.targetBytes(originalBytes: info.fileSize)
        if info.fileSize <= targetBytes {
            throw ActionError.unsupported("\(url.lastPathComponent) is already \(ByteSize.format(info.fileSize)), under \(ByteSize.format(targetBytes)).")
        }
        let settings = VideoSettings.default
        let out = OutputNamer.url(for: url, suffix: "small", ext: settings.container.rawValue)
        let outcome = try await VideoCompressor.compress(info: info, targetBytes: targetBytes, settings: settings,
                                                         destination: out, progress: { _ in })
        return Result(url: outcome.outputURL, summary: summary(outcome))
    }

    private static func summary(_ o: CompressionOutcome) -> String {
        var s = "\(ByteSize.format(o.originalBytes)) → \(ByteSize.format(o.outputBytes))"
        if !o.detail.isEmpty { s += " · \(o.detail)" }
        if let w = o.warning { s += "\n\(w)" }
        return s
    }
}
