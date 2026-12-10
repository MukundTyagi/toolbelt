import Foundation

/// Watches typed characters and spots snippet keywords. Pure logic (tested).
struct SnippetMatcher {
    enum Mode: String, CaseIterable, Identifiable {
        case immediately, delimiterKeep, delimiterDiscard
        var id: String { rawValue }
        var title: String {
            switch self {
            case .immediately: return "Immediately"
            case .delimiterKeep: return "After a delimiter (keep it)"
            case .delimiterDiscard: return "After a delimiter (remove it)"
            }
        }
    }

    struct Match: Equatable {
        var keyword: String
        /// Characters to delete before inserting (the keyword, plus the delimiter if any).
        var deleteCount: Int
        /// A delimiter to type again after the expansion ("keep" mode).
        var trailing: String
    }

    static let delimiters: Set<Character> = [" ", "\t", "\n", ".", ",", ";", ":", "!", "?", ")", "(", "]", "[", "\"", "'", "/"]

    var keywords: [String] = []
    var mode: Mode = .delimiterKeep
    var expandWithinWords = false
    private(set) var buffer = ""

    mutating func reset() { buffer = "" }

    mutating func backspace() { if !buffer.isEmpty { buffer.removeLast() } }

    mutating func feed(_ text: String) -> Match? {
        var found: Match?
        for ch in text {
            buffer.append(ch)
            if buffer.count > 64 { buffer.removeFirst(buffer.count - 64) }
            if let m = check(after: ch) { found = m; buffer = "" }
        }
        return found
    }

    private func check(after ch: Character) -> Match? {
        switch mode {
        case .immediately:
            for k in keywords.sorted(by: { $0.count > $1.count }) where buffer.hasSuffix(k) && boundaryOK(before: buffer.count - k.count) {
                return Match(keyword: k, deleteCount: k.count, trailing: "")
            }
        case .delimiterKeep, .delimiterDiscard:
            guard Self.delimiters.contains(ch) else { return nil }
            let body = String(buffer.dropLast())
            for k in keywords.sorted(by: { $0.count > $1.count }) where body.hasSuffix(k) && boundaryOK(before: body.count - k.count, in: body) {
                return Match(keyword: k, deleteCount: k.count + 1, trailing: mode == .delimiterKeep ? String(ch) : "")
            }
        }
        return nil
    }

    private func boundaryOK(before index: Int, in text: String? = nil) -> Bool {
        if expandWithinWords || index <= 0 { return true }
        let s = text ?? buffer
        let prev = s[s.index(s.startIndex, offsetBy: index - 1)]
        return !(prev.isLetter || prev.isNumber)
    }
}
