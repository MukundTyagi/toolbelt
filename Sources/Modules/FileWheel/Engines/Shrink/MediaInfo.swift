// Adapted from Compressaton, a target-size compressor by the same author.
import Foundation
import UniformTypeIdentifiers

enum MediaKind: String, Sendable, Codable {
    case image
    case video
}

struct VideoStreamInfo: Sendable, Equatable {
    var codec: String
    var codecLongName: String?
    var width: Int
    var height: Int
    /// Display rotation from the container's matrix, normalised to 0/90/180/270.
    var rotation: Int
    var frameRate: Double
    var bitrate: Int?
    var pixelFormat: String?
    var frameCount: Int?
    /// Transfer characteristics — how we tell HDR (PQ/HLG) from SDR footage.
    var colorTransfer: String?
    var colorPrimaries: String?
    var colorSpace: String?

    /// Dimensions as the viewer sees them. A portrait iPhone clip is stored as
    /// 1920×1080 with a 90° matrix; every size decision has to use 1080×1920.
    var displayWidth: Int { (rotation == 90 || rotation == 270) ? height : width }
    var displayHeight: Int { (rotation == 90 || rotation == 270) ? width : height }

    var displayResolutionLabel: String { "\(displayWidth)×\(displayHeight)" }

    /// The "p" number people use — the short edge, which is what both
    /// landscape and portrait naming conventions actually track.
    var shortEdge: Int { min(displayWidth, displayHeight) }

    var pixelCount: Int { max(1, displayWidth * displayHeight) }

    var hasAlpha: Bool {
        guard let pixelFormat else { return false }
        return pixelFormat.contains("a") && (
            pixelFormat.hasPrefix("yuva") ||
            pixelFormat.hasPrefix("rgba") ||
            pixelFormat.hasPrefix("bgra") ||
            pixelFormat.hasPrefix("argb") ||
            pixelFormat.hasPrefix("abgr") ||
            pixelFormat.contains("pal8")
        )
    }
}

struct AudioStreamInfo: Sendable, Equatable {
    var codec: String
    var channels: Int
    var sampleRate: Int?
    var bitrate: Int?
}

struct MediaInfo: Sendable, Equatable {
    var url: URL
    var kind: MediaKind
    var fileSize: Int
    var formatName: String
    /// Seconds. Nil for still images.
    var duration: Double?
    var overallBitrate: Int?
    var video: VideoStreamInfo?
    var audio: AudioStreamInfo?
    /// Set when the source is an image, from ImageIO rather than ffprobe.
    var imagePixelSize: (width: Int, height: Int)?
    var imageHasAlpha: Bool = false

    var hasAudio: Bool { audio != nil }

    static func == (lhs: MediaInfo, rhs: MediaInfo) -> Bool {
        lhs.url == rhs.url
            && lhs.kind == rhs.kind
            && lhs.fileSize == rhs.fileSize
            && lhs.duration == rhs.duration
            && lhs.video == rhs.video
            && lhs.audio == rhs.audio
            && lhs.imagePixelSize?.width == rhs.imagePixelSize?.width
            && lhs.imagePixelSize?.height == rhs.imagePixelSize?.height
    }

    /// A one-line summary for the item row: "3840×2160 · H.264 · 2:31".
    var summary: String {
        var parts: [String] = []

        switch kind {
        case .video:
            if let v = video {
                parts.append(v.displayResolutionLabel)
                parts.append(Self.prettyCodec(v.codec))
                if v.frameRate > 0 {
                    parts.append(String(format: "%.0f fps", v.frameRate))
                }
            }
            if let d = duration {
                parts.append(Self.formatDuration(d))
            }
        case .image:
            if let size = imagePixelSize {
                parts.append("\(size.width)×\(size.height)")
            }
            parts.append(formatName.uppercased())
        }

        return parts.joined(separator: " · ")
    }

    static func prettyCodec(_ raw: String) -> String {
        switch raw.lowercased() {
        case "h264", "avc1":    return "H.264"
        case "hevc", "h265":    return "HEVC"
        case "av1":             return "AV1"
        case "vp9":             return "VP9"
        case "vp8":             return "VP8"
        case "mpeg4":           return "MPEG-4"
        case "mpeg2video":      return "MPEG-2"
        case "prores":          return "ProRes"
        case "dnxhd":           return "DNxHD"
        case "wmv3", "vc1":     return "VC-1"
        case "theora":          return "Theora"
        case "mjpeg":           return "MJPEG"
        default:                return raw.uppercased()
        }
    }

    static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }
}

// MARK: - Kind detection

enum MediaKindDetector {
    /// Extensions ffmpeg reads that macOS may not have a UTType for, or types
    /// where the system UTType is too vague to route on.
    private static let videoExtensions: Set<String> = [
        "mp4", "m4v", "mov", "qt", "mkv", "webm", "avi", "wmv", "flv", "f4v",
        "mpg", "mpeg", "mpe", "m1v", "m2v", "mts", "m2ts", "ts", "vob", "ogv",
        "ogm", "3gp", "3g2", "asf", "rm", "rmvb", "divx", "xvid", "mxf", "dv",
        "y4m", "nut", "amv", "roq", "gxf", "swf", "wtv", "dav", "insv", "braw",
    ]

    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "jpe", "jfif", "png", "heic", "heif", "heics", "avif",
        "webp", "tif", "tiff", "gif", "bmp", "dib", "ico", "icns", "psd", "tga",
        "pbm", "pgm", "ppm", "pnm", "exr", "hdr", "jp2", "j2k", "jpf", "jpx",
        "jxl", "svg", "pdf", "qoi", "pcx", "sgi", "xbm", "xpm",
        // Camera raw
        "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "raf",
        "orf", "rw2", "rwl", "pef", "ptx", "srw", "erf", "mef", "mos", "3fr",
        "fff", "iiq", "x3f", "dcr", "kdc", "mrw", "raw",
    ]

    static func kind(for url: URL) -> MediaKind? {
        let ext = url.pathExtension.lowercased()

        if videoExtensions.contains(ext) { return .video }
        if imageExtensions.contains(ext) { return .image }

        // Fall back to the system's opinion for anything unlisted.
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .movie) || type.conforms(to: .audiovisualContent) { return .video }
            if type.conforms(to: .image) { return .image }
        }
        return nil
    }

    /// All extensions we advertise as droppable.
    static var allSupportedExtensions: [String] {
        (videoExtensions.union(imageExtensions)).sorted()
    }
}
