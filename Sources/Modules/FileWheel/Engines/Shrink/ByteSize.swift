// Adapted from Compressaton, a target-size compressor by the same author.
import Foundation

/// Byte sizes in the decimal units Finder uses (1 KB = 1000 bytes).
///
/// This matters more than it looks: if the user asks for "500 KB" because
/// that's what Get Info showed them, and we quietly target 512,000 bytes,
/// every result is 2.4% off in a way they can see.
enum ByteSize {
    static let kb = 1_000
    static let mb = 1_000_000
    static let gb = 1_000_000_000

    // MARK: - Formatting

    /// "8.6 MB", "504 KB", "1.2 GB"
    static func format(_ bytes: Int) -> String {
        let b = Double(max(0, bytes))
        switch bytes {
        case ..<1_000:
            return "\(max(0, bytes)) bytes"
        case ..<1_000_000:
            return String(format: "%.0f KB", b / 1_000)
        case ..<10_000_000:
            return String(format: "%.1f MB", b / 1_000_000)
        case ..<1_000_000_000:
            return String(format: "%.0f MB", b / 1_000_000)
        default:
            return String(format: "%.2f GB", b / 1_000_000_000)
        }
    }

    /// Compact form for tight columns: "8.6M", "504K".
    static func formatCompact(_ bytes: Int) -> String {
        let b = Double(max(0, bytes))
        switch bytes {
        case ..<1_000:          return "\(max(0, bytes))B"
        case ..<1_000_000:      return String(format: "%.0fK", b / 1_000)
        case ..<1_000_000_000:  return String(format: b < 10_000_000 ? "%.1fM" : "%.0fM", b / 1_000_000)
        default:                return String(format: "%.2fG", b / 1_000_000_000)
        }
    }

    // MARK: - Parsing

    /// Parses free-form size text: "500kb", "1.5 MB", "200m", "2 gb", "750".
    ///
    /// A bare number uses `defaultUnit`, so the field can behave sensibly
    /// while the user is still typing.
    static func parse(_ text: String, defaultUnit: Unit = .megabytes) -> Int? {
        let cleaned = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: ",", with: "")
        guard !cleaned.isEmpty else { return nil }

        // Split leading numeric part from the trailing unit.
        let numberChars = cleaned.prefix { $0.isNumber || $0 == "." }
        guard !numberChars.isEmpty, let value = Double(numberChars), value > 0 else { return nil }

        let suffix = cleaned
            .dropFirst(numberChars.count)
            .trimmingCharacters(in: .whitespaces)

        let multiplier: Int
        switch suffix {
        case "":                        multiplier = defaultUnit.multiplier
        case "b", "byte", "bytes":      multiplier = 1
        case "k", "kb", "kib":          multiplier = kb
        case "m", "mb", "mib":          multiplier = mb
        case "g", "gb", "gib":          multiplier = gb
        default:                        return nil
        }

        let bytes = value * Double(multiplier)
        guard bytes.isFinite, bytes >= 1, bytes < 1e15 else { return nil }
        return Int(bytes.rounded())
    }

    enum Unit: String, CaseIterable, Identifiable, Codable {
        case kilobytes = "KB"
        case megabytes = "MB"
        case gigabytes = "GB"

        var id: String { rawValue }

        var multiplier: Int {
            switch self {
            case .kilobytes: return ByteSize.kb
            case .megabytes: return ByteSize.mb
            case .gigabytes: return ByteSize.gb
            }
        }

        /// Picks the unit that shows `bytes` as a comfortable number.
        static func natural(for bytes: Int) -> Unit {
            switch bytes {
            case ..<1_000_000:      return .kilobytes
            case ..<1_000_000_000:  return .megabytes
            default:                return .gigabytes
            }
        }
    }
}
