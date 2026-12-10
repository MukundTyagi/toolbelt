import Foundation

/// Subsequence fuzzy matching with bonuses for prefixes, word starts (spaces,
/// punctuation and camelCase humps) and consecutive runs, e.g. "vsc" →
/// "Visual Studio Code", "sysset" → "System Settings".
enum FuzzyMatcher {
    struct Match: Equatable { var score: Int; var positions: [Int] }

    static func match(_ query: String, in candidate: String) -> Match? {
        let q = Array(query.lowercased().filter { !$0.isWhitespace })
        guard !q.isEmpty else { return Match(score: 0, positions: []) }
        let original = Array(candidate)
        let c = Array(candidate.lowercased())
        guard q.count <= c.count, c.count == original.count else {
            return fallbackMatch(q, candidate.lowercased())
        }

        // Exact and prefix matches always win.
        let lowered = String(c)
        let qs = String(q)
        if lowered == qs { return Match(score: 1000, positions: Array(0..<c.count)) }
        if lowered.hasPrefix(qs) { return Match(score: 900 - min(c.count - q.count, 50), positions: Array(0..<q.count)) }

        // Greedy forward pass preferring word starts, then a scoring pass.
        var positions: [Int] = []
        var ci = 0
        for qc in q {
            // Look ahead for this char at a word start first.
            var found: Int?
            var firstPlain: Int?
            var j = ci
            while j < c.count {
                if c[j] == qc {
                    if firstPlain == nil { firstPlain = j }
                    if isWordStart(original, j) { found = j; break }
                }
                j += 1
            }
            // Keep a consecutive run if possible.
            if let last = positions.last, last + 1 < c.count, c[last + 1] == qc, ci == last + 1 { found = last + 1 }
            guard let pos = found ?? firstPlain else { return nil }
            positions.append(pos)
            ci = pos + 1
        }

        var score = 0
        for (n, p) in positions.enumerated() {
            score += 10
            if isWordStart(original, p) { score += 30 }
            if n > 0, positions[n - 1] + 1 == p { score += 18 }
            if n == 0 { score += p == 0 ? 40 : -min(p, 20) }
        }
        // Gaps and unmatched tail cost a little.
        let span = (positions.last ?? 0) - (positions.first ?? 0) + 1
        score -= (span - positions.count) * 2
        score -= (c.count - positions.count) / 3
        // Substring (not at start) is a strong signal.
        if lowered.contains(qs) { score += 60 }
        return Match(score: max(1, min(score, 850)), positions: positions)
    }

    private static func isWordStart(_ chars: [Character], _ i: Int) -> Bool {
        if i == 0 { return true }
        let prev = chars[i - 1]
        let cur = chars[i]
        if prev == " " || prev == "-" || prev == "_" || prev == "." || prev == "/" || prev == "(" { return true }
        if cur.isUppercase && prev.isLowercase { return true }
        if cur.isNumber && !prev.isNumber { return true }
        return false
    }

    /// Lowercasing changed the length (rare Unicode): plain substring test.
    private static func fallbackMatch(_ q: [Character], _ lowered: String) -> Match? {
        lowered.contains(String(q)) ? Match(score: 100, positions: []) : nil
    }
}
