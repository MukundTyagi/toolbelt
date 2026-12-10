// Adapted from Compressaton, a target-size compressor by the same author.
import Foundation

/// What actually came out of a compression run.
struct CompressionOutcome: Sendable {
    let outputURL: URL
    let outputBytes: Int
    let targetBytes: Int
    let originalBytes: Int

    /// Whether we landed at or under the requested size.
    let hitTarget: Bool

    /// Human-readable detail for the result row — "quality 64% · 2048×1536"
    /// or "1920×1080 · H.264 · 2.4 Mbps".
    let detail: String

    /// Set when we had to compromise, so the UI can say so plainly rather than
    /// silently handing back something worse than asked for.
    let warning: String?

    var savedBytes: Int { max(0, originalBytes - outputBytes) }

    var savedFraction: Double {
        guard originalBytes > 0 else { return 0 }
        return Double(savedBytes) / Double(originalBytes)
    }

    /// How far off the target we landed, as a signed fraction.
    /// +0.03 means we came in 3% over budget.
    var targetError: Double {
        guard targetBytes > 0 else { return 0 }
        return (Double(outputBytes) - Double(targetBytes)) / Double(targetBytes)
    }
}

enum CompressionError: LocalizedError {
    case cannotReadImage(URL)
    case noWritableFormat(String)
    case encodeFailed(String)
    case targetTooSmall(target: Int, floor: Int, advice: String)
    case durationUnknown(URL)
    case outputMissing

    var errorDescription: String? {
        switch self {
        case let .cannotReadImage(url):
            return "Couldn't decode \(url.lastPathComponent) as an image."
        case let .noWritableFormat(name):
            return "This Mac can't write \(name) files."
        case let .encodeFailed(detail):
            return "Encoding failed: \(detail)"
        case let .targetTooSmall(target, floor, advice):
            return """
            \(ByteSize.format(target)) isn't reachable — the smallest usable result \
            is about \(ByteSize.format(floor)). \(advice)
            """
        case let .durationUnknown(url):
            return "Couldn't determine how long \(url.lastPathComponent) is."
        case .outputMissing:
            return "The encoder finished but produced no output file."
        }
    }
}
