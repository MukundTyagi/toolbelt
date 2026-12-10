import Foundation
import UniformTypeIdentifiers

/// The broad category of a file, which decides what the wheel offers.
enum FileKind: String, CaseIterable {
    case image, pdf, video, audio, document, archive, folder, other

    static func of(_ url: URL) -> FileKind {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
           url.pathExtension.isEmpty || !(UTType(filenameExtension: url.pathExtension)?.conforms(to: .package) ?? false) {
            return .folder
        }
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" { return .pdf }
        if ArchiveEngine.isArchive(url) { return .archive }
        if FFmpegOnlyFormats.videoExtensions.contains(ext) { return .video }
        if FFmpegOnlyFormats.audioExtensions.contains(ext) { return .audio }
        guard let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if type.conforms(to: .audio) { return .audio }
        if Self.documentExtensions.contains(ext) || type.conforms(to: .text) || type.conforms(to: .rtf)
            || type.conforms(to: .html) || type.conforms(to: .presentation) || type.conforms(to: .spreadsheet) {
            return .document
        }
        return .other
    }

    /// Documents NSAttributedString can read (and so can turn into a PDF).
    static let convertibleDocumentExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "rtf", "rtfd", "doc", "docx", "odt", "html", "htm", "webarchive", "wordml",
    ]

    static let documentExtensions: Set<String> = convertibleDocumentExtensions.union(["pages", "key", "numbers", "xlsx", "pptx", "csv", "json"])

    var symbol: String {
        switch self {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .video: return "film"
        case .audio: return "waveform"
        case .document: return "doc.text"
        case .archive: return "archivebox"
        case .folder: return "folder"
        case .other: return "doc"
        }
    }
}

/// Containers AVFoundation can't open but ffmpeg can.
enum FFmpegOnlyFormats {
    static let videoExtensions: Set<String> = ["mkv", "webm", "avi", "wmv", "flv", "f4v", "ogv", "mpg", "mpeg", "ts", "mts", "m2ts", "3gp", "vob"]
    static let audioExtensions: Set<String> = ["ogg", "opus", "wma", "ape", "mka"]

    static func needsFFmpeg(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return videoExtensions.contains(ext) || audioExtensions.contains(ext)
    }
}
