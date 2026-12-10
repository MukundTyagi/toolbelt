import Foundation

/// Orders root-search results: exact alias, alias prefix, fuzzy title, keywords,
/// then frecency as the tiebreaker and a modest boost.
enum Ranker {
    struct Context {
        var aliases: [String: String] = [:]
        var usage: [String: LauncherStore.Usage] = [:]
        var now = Date()
    }

    static func rank(_ items: [SearchItem], query: String, context: Context) -> [SearchItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return items }
        var scored: [(SearchItem, Int)] = []
        for var item in items {
            var best = Int.min
            if let alias = context.aliases[item.id] {
                if alias == q { best = 10_000 }
                else if alias.hasPrefix(q) { best = 8_000 + q.count * 10 }
            }
            if let m = FuzzyMatcher.match(q, in: item.title) {
                if m.score + 2_000 > best { best = m.score + 2_000; item.matched = m.positions }
            }
            for keyword in item.keywords {
                if let m = FuzzyMatcher.match(q, in: keyword), m.score >= 100 {
                    best = max(best, 1_000 + m.score / 2)
                }
            }
            guard best > Int.min else { continue }
            best += frecencyBonus(context.usage[item.id], now: context.now)
            scored.append((item, best))
        }
        return scored.sorted {
            $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.title.count < $1.0.title.count
        }.map(\.0)
    }

    /// 0…300: how often and how recently something was used. Halves every week.
    static func frecencyBonus(_ usage: LauncherStore.Usage?, now: Date) -> Int {
        guard let usage else { return 0 }
        let ageDays = max(0, now.timeIntervalSince(usage.last) / 86400)
        let decay = pow(0.5, ageDays / 7)
        let raw = log2(Double(usage.count) + 1) * 60 * decay
        return Int(min(300, raw))
    }

    /// Most-used items for the empty-query "Suggestions" section.
    static func suggestions(_ items: [SearchItem], usage: [String: LauncherStore.Usage], now: Date = Date(), limit: Int = 6) -> [SearchItem] {
        items.compactMap { item -> (SearchItem, Int)? in
            let b = frecencyBonus(usage[item.id], now: now)
            return b > 0 ? (item, b) : nil
        }
        .sorted { $0.1 > $1.1 }
        .prefix(limit).map(\.0)
    }
}
