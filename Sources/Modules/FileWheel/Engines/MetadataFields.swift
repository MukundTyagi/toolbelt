import Foundation

/// The custom metadata a user can write from the metadata editor. Each engine
/// maps these onto the format's own fields (EXIF/IPTC/XMP, PDF info, QuickTime).
struct MetadataFields: Equatable {
    enum Location: Equatable {
        case keep
        case clear
        case set(latitude: Double, longitude: Double)
    }

    var title = ""
    var author = ""
    var copyright = ""
    var description = ""
    var keywords: [String] = []
    var date: Date?
    var location: Location = .keep

    var isEmpty: Bool {
        title.isEmpty && author.isEmpty && copyright.isEmpty && description.isEmpty && keywords.isEmpty && date == nil
    }

    static func keywordList(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
