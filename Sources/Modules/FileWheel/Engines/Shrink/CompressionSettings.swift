// Adapted from Compressaton, a target-size compressor by the same author.
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Target

/// How big the user wants the result to be.
enum TargetMode: Hashable, Codable, Sendable {
    /// An exact byte budget: "get this under 500 KB".
    case absolute(bytes: Int)
    /// A fraction of the original: "make it 25% of what it was".
    case percentage(Double)

    func targetBytes(originalBytes: Int) -> Int {
        switch self {
        case let .absolute(bytes):
            return max(1_000, bytes)
        case let .percentage(fraction):
            return max(1_000, Int(Double(originalBytes) * fraction.clamped(to: 0.01...0.99)))
        }
    }

    var describedForUI: String {
        switch self {
        case let .absolute(bytes):
            return ByteSize.format(bytes)
        case let .percentage(fraction):
            return "\(Int((fraction * 100).rounded()))% of original"
        }
    }
}

// MARK: - Images

enum ImageOutputFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case jpeg
    case heic
    case png
    case webp
    case avif

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .png:  return "PNG"
        case .webp: return "WebP"
        case .avif: return "AVIF"
        }
    }

    var subtitle: String {
        switch self {
        case .auto: return "Keeps the format when sensible, converts when it helps"
        case .jpeg: return "Universally readable, no transparency"
        case .heic: return "About half the size of JPEG at equal quality"
        case .png:  return "Lossless — only shrinks by resizing"
        case .webp: return "Small, wide browser support, keeps transparency"
        case .avif: return "Smallest of the lot, newer software only"
        }
    }

    var uti: String? {
        switch self {
        case .auto: return nil
        case .jpeg: return UTType.jpeg.identifier
        case .heic: return "public.heic"
        case .png:  return UTType.png.identifier
        case .webp: return "org.webmproject.webp"
        case .avif: return "public.avif"
        }
    }

    var fileExtension: String {
        switch self {
        case .auto: return "jpg"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .png:  return "png"
        case .webp: return "webp"
        case .avif: return "avif"
        }
    }

    /// PNG has no quality dial — the only way to shrink it is fewer pixels.
    var supportsLossyQuality: Bool {
        switch self {
        case .png: return false
        default:   return true
        }
    }

    var supportsAlpha: Bool {
        switch self {
        case .jpeg: return false
        default:    return true
        }
    }

    /// Whether this Mac's ImageIO can actually *write* the format. WebP and
    /// AVIF encoding arrived relatively recently, so this is worth checking
    /// rather than assuming.
    var isWritableOnThisSystem: Bool {
        guard let uti else { return true }
        let supported = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return supported.contains(uti)
    }

    static var writableCases: [ImageOutputFormat] {
        allCases.filter { $0 == .auto || $0.isWritableOnThisSystem }
    }
}

struct ImageSettings: Hashable, Codable, Sendable {
    var format: ImageOutputFormat = .auto
    /// Cap on the longest edge, in pixels. Nil means "only resize if forced to".
    var maxDimension: Int?
    /// Whether we may shrink the image when quality alone can't reach the target.
    var allowDownscale: Bool = true
    /// Never push quality below this — better to admit we missed the target
    /// than to hand back mush.
    var minQuality: Double = 0.25
    var stripMetadata: Bool = false

    static let `default` = ImageSettings()
}

// MARK: - Video

enum VideoCodec: String, CaseIterable, Identifiable, Codable, Sendable {
    case h264
    case hevc
    case av1

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .h264: return "H.264"
        case .hevc: return "HEVC (H.265)"
        case .av1:  return "AV1"
        }
    }

    var subtitle: String {
        switch self {
        case .h264: return "Plays everywhere. Largest files."
        case .hevc: return "~30% smaller than H.264. Apple/modern devices."
        case .av1:  return "Smallest, but slow to encode and newest support."
        }
    }

    /// Software encoder — slower, but supports real two-pass rate control,
    /// which is what makes an exact size target achievable.
    var softwareEncoder: String {
        switch self {
        case .h264: return "libx264"
        case .hevc: return "libx265"
        case .av1:  return "libsvtav1"
        }
    }

    /// Hardware encoder via VideoToolbox — many times faster, single pass only.
    var hardwareEncoder: String? {
        switch self {
        case .h264: return "h264_videotoolbox"
        case .hevc: return "hevc_videotoolbox"
        case .av1:  return nil   // no VT AV1 encoder on current Apple silicon
        }
    }

    /// Bits per pixel per frame that still looks decent. Used to decide how far
    /// to drop resolution when the byte budget is tight.
    var goodBitsPerPixel: Double {
        switch self {
        case .h264: return 0.100
        case .hevc: return 0.065
        case .av1:  return 0.050
        }
    }

    var acceptableBitsPerPixel: Double {
        switch self {
        case .h264: return 0.065
        case .hevc: return 0.042
        case .av1:  return 0.032
        }
    }
}

enum VideoContainer: String, CaseIterable, Identifiable, Codable, Sendable {
    case mp4
    case mov
    case mkv
    case webm

    var id: String { rawValue }
    var fileExtension: String { rawValue }

    var displayName: String {
        switch self {
        case .mp4:  return "MP4"
        case .mov:  return "MOV"
        case .mkv:  return "MKV"
        case .webm: return "WebM"
        }
    }

    func supports(_ codec: VideoCodec) -> Bool {
        switch self {
        // MP4, MOV and MKV all carry H.264, HEVC and AV1.
        case .mp4, .mov, .mkv: return true
        // WebM is defined around VP8/VP9/AV1; H.264 has no place in it.
        case .webm:            return codec == .av1
        }
    }

    /// AAC everywhere except WebM, which needs Opus.
    var audioEncoder: String {
        switch self {
        case .webm: return "libopus"
        default:    return "aac"
        }
    }
}

enum ResolutionCap: String, CaseIterable, Identifiable, Codable, Sendable {
    case original
    case auto
    case p2160
    case p1440
    case p1080
    case p720
    case p480
    case p360

    var id: String { rawValue }

    /// The target for the *short* edge. 1080p portrait video is 1080×1920,
    /// so the number always refers to the smaller dimension.
    var shortEdge: Int? {
        switch self {
        case .original, .auto: return nil
        case .p2160: return 2160
        case .p1440: return 1440
        case .p1080: return 1080
        case .p720:  return 720
        case .p480:  return 480
        case .p360:  return 360
        }
    }

    var displayName: String {
        switch self {
        case .original: return "Original"
        case .auto:     return "Auto"
        case .p2160:    return "4K · 2160p"
        case .p1440:    return "1440p"
        case .p1080:    return "1080p"
        case .p720:     return "720p"
        case .p480:     return "480p"
        case .p360:     return "360p"
        }
    }

    /// Ladder used by `.auto`, biggest first.
    static let ladder: [ResolutionCap] = [.p2160, .p1440, .p1080, .p720, .p480, .p360]
}

enum FrameRateCap: String, CaseIterable, Identifiable, Codable, Sendable {
    case original
    case auto
    case fps60
    case fps30
    case fps24

    var id: String { rawValue }

    var fps: Double? {
        switch self {
        case .original, .auto: return nil
        case .fps60: return 60
        case .fps30: return 30
        case .fps24: return 24
        }
    }

    var displayName: String {
        switch self {
        case .original: return "Original"
        case .auto:     return "Auto"
        case .fps60:    return "60 fps"
        case .fps30:    return "30 fps"
        case .fps24:    return "24 fps"
        }
    }
}

enum EncodeMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Two-pass software encoding: best quality per byte and the most accurate
    /// size targeting, at the cost of time.
    case quality
    /// Single-pass VideoToolbox: several times faster, slightly looser on size
    /// and noticeably softer at low bitrates.
    case fast

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .quality: return "Best quality"
        case .fast:    return "Fast (hardware)"
        }
    }

    var subtitle: String {
        switch self {
        case .quality: return "Two-pass encode. Hits the target size closely."
        case .fast:    return "Uses the media engine. Much faster, less precise."
        }
    }
}

enum AudioMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case high
    case medium
    case low
    case removed

    var id: String { rawValue }

    /// Nil for `.auto` (decided from the byte budget) and `.removed`.
    var bitrate: Int? {
        switch self {
        case .auto, .removed: return nil
        case .high:   return 192_000
        case .medium: return 128_000
        case .low:    return 64_000
        }
    }

    var displayName: String {
        switch self {
        case .auto:    return "Auto"
        case .high:    return "High · 192k"
        case .medium:  return "Medium · 128k"
        case .low:     return "Low · 64k"
        case .removed: return "No audio"
        }
    }
}

struct VideoSettings: Hashable, Codable, Sendable {
    var codec: VideoCodec = .h264
    var container: VideoContainer = .mp4
    var resolution: ResolutionCap = .auto
    var frameRate: FrameRateCap = .auto
    var encodeMode: EncodeMode = .quality
    var audio: AudioMode = .auto

    static let `default` = VideoSettings()

    /// Keeps codec and container from contradicting each other after the user
    /// changes one of them.
    ///
    /// Only WebM is actually restrictive, so the rule is simple: asking for
    /// WebM means you get AV1, and any other impossible pairing falls back to
    /// MP4, which carries everything.
    func reconciled() -> VideoSettings {
        guard !container.supports(codec) else { return self }

        var copy = self
        if container == .webm {
            copy.codec = .av1
        } else {
            copy.container = .mp4
        }
        return copy
    }
}

// MARK: - Output destination

enum OutputLocation: Hashable, Codable, Sendable {
    /// Next to the original, with a suffix appended to the name.
    case alongsideOriginal(suffix: String)
    /// A folder the user picked.
    case folder(URL)

    static let `default` = OutputLocation.alongsideOriginal(suffix: "-compressed")
}

// MARK: - Helpers

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
