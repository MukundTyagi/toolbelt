import AppKit
import SwiftUI

/// Emoji and symbols built from the system's Unicode data (names come from
/// Unicode.Scalar.Properties), plus flags for every region.
struct EmojiEntry: Identifiable, Equatable {
    var id: String { char }
    let char: String
    let name: String
    let category: String
    let keywords: [String]
    /// Takes a skin tone modifier.
    let toneable: Bool

    func with(tone: Int) -> String {
        guard toneable, (1...5).contains(tone), let first = char.unicodeScalars.first,
              let mod = Unicode.Scalar(0x1F3FA + tone) else { return char }
        var s = String(first) + String(mod)
        s += String(String.UnicodeScalarView(char.unicodeScalars.dropFirst().filter { $0.value != 0xFE0F }))
        return s
    }
}

enum EmojiCatalog {
    static let categories = ["Smileys & People", "Animals & Nature", "Food & Drink", "Activities", "Travel & Places",
                             "Objects", "Symbols", "Flags", "Keyboard & Math"]

    static let all: [EmojiEntry] = build()

    private static func category(_ v: UInt32) -> String {
        switch v {
        case 0x1F600...0x1F64F, 0x1F910...0x1F92F, 0x1F970...0x1F97F, 0x1F9B0...0x1F9B9, 0x1F9CD...0x1F9DF, 0x1F440...0x1F4AA,
             0x1F574...0x1F57A, 0x1F590...0x1F596, 0x1F645...0x1F64F, 0x1F930...0x1F93E, 0x1FAE0...0x1FAFF, 0x1F476...0x1F487,
             0x1F466...0x1F475, 0x261D, 0x270A...0x270D, 0x2639, 0x263A, 0x1F48B...0x1F49F:
            return "Smileys & People"
        case 0x1F400...0x1F43F, 0x1F980...0x1F9AE, 0x1F330...0x1F344, 0x1F490...0x1F490, 0x1FAB0...0x1FABF, 0x1F577...0x1F578,
             0x1F98A...0x1F9AF, 0x1F335, 0x1F337...0x1F33F, 0x2618:
            return "Animals & Nature"
        case 0x1F345...0x1F37F, 0x1F950...0x1F96F, 0x1F9C0...0x1F9CB, 0x1FAD0...0x1FADF, 0x2615:
            return "Food & Drink"
        case 0x1F380...0x1F3F0, 0x1F93F...0x1F94F, 0x1F9E9...0x1F9FF, 0x1FA70...0x1FA7F, 0x26BD, 0x26BE, 0x26F3, 0x26F8, 0x2660...0x2667:
            return "Activities"
        case 0x1F680...0x1F6FF, 0x1F300...0x1F32F, 0x1F5FA...0x1F5FF, 0x26EA...0x26FA, 0x2708, 0x2600...0x2604, 0x26C4...0x26C8, 0x2614, 0x26A1, 0x2744, 0x2B50:
            return "Travel & Places"
        case 0x1F4A0...0x1F53D, 0x1F549...0x1F573, 0x1F57B...0x1F5F9, 0x1FA80...0x1FAAF, 0x231A, 0x231B, 0x2328, 0x23F0...0x23F3, 0x260E, 0x2702, 0x2709, 0x270F, 0x2712:
            return "Objects"
        default:
            return "Symbols"
        }
    }

    private static func build() -> [EmojiEntry] {
        var out: [EmojiEntry] = []
        var seen = Set<String>()
        func add(_ char: String, _ name: String, _ cat: String, toneable: Bool = false, extra: [String] = []) {
            guard !seen.contains(char) else { return }
            seen.insert(char)
            let words = name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            out.append(EmojiEntry(char: char, name: displayName(name), category: cat, keywords: words + extra, toneable: toneable))
        }
        // Faces first, then the rest of the emoji blocks, then older symbol blocks.
        let ranges: [ClosedRange<UInt32>] = [0x1F600...0x1F64F, 0x1F400...0x1F4FF, 0x1F300...0x1F3FF, 0x1F900...0x1F9FF, 0x1F500...0x1F5FF,
                                              0x1F680...0x1F6FF, 0x1FA70...0x1FAFF, 0x1F000...0x1F2FF, 0x2190...0x21FF, 0x2300...0x23FF,
                                              0x2460...0x24FF, 0x25A0...0x27BF, 0x2900...0x297F, 0x2B00...0x2BFF]
        for range in ranges {
            for v in range {
                guard let s = Unicode.Scalar(v) else { continue }
                let p = s.properties
                guard p.isEmoji, let name = p.name else { continue }
                if p.isEmojiModifier || (0x1F1E6...0x1F1FF).contains(v) { continue }
                if p.isEmojiPresentation {
                    add(String(s), name, category(v), toneable: p.isEmojiModifierBase)
                } else if v >= 0x2000 {
                    // Text-default emoji (☀, ✈, ❤): ask for emoji presentation.
                    add(String(s) + "\u{FE0F}", name, category(v), toneable: p.isEmojiModifierBase)
                }
            }
        }
        // Flags.
        for region in Locale.Region.isoRegions where region.identifier.count == 2 {
            let code = region.identifier.uppercased()
            guard code.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) }) else { continue }
            let flag = String(String.UnicodeScalarView(code.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }))
            let name = Locale.current.localizedString(forRegionCode: code) ?? code
            add(flag, "Flag: " + name, "Flags", extra: [code.lowercased(), "flag", "country"])
        }
        // Keyboard and maths symbols people look for.
        let symbols: [(String, String)] = [
            ("⌘", "command"), ("⌥", "option alt"), ("⇧", "shift"), ("⌃", "control"), ("⇪", "caps lock"), ("⎋", "escape"),
            ("↵", "return enter"), ("⌫", "delete backspace"), ("⌦", "forward delete"), ("⇥", "tab"), ("␣", "space"), ("🌐", "globe fn"),
            ("←", "left arrow"), ("→", "right arrow"), ("↑", "up arrow"), ("↓", "down arrow"), ("↔", "left right arrow"), ("⇒", "implies"),
            ("±", "plus minus"), ("×", "multiply times"), ("÷", "divide"), ("≈", "approximately"), ("≠", "not equal"), ("≤", "less or equal"),
            ("≥", "greater or equal"), ("∞", "infinity"), ("√", "square root"), ("π", "pi"), ("°", "degree"), ("µ", "micro"),
            ("∑", "sum sigma"), ("∆", "delta"), ("‰", "per mille"), ("€", "euro"), ("£", "pound"), ("¥", "yen"), ("₹", "rupee"),
            ("¢", "cent"), ("©", "copyright"), ("®", "registered"), ("™", "trademark"), ("§", "section"), ("¶", "pilcrow paragraph"),
            ("•", "bullet"), ("…", "ellipsis"), ("—", "em dash"), ("–", "en dash"), ("“", "left quote"), ("”", "right quote"),
            ("‘", "left single quote"), ("’", "right single quote apostrophe"), ("«", "left guillemet"), ("»", "right guillemet"),
            ("✓", "check tick"), ("✗", "cross"), ("★", "star"), ("☆", "star outline"), ("½", "half"), ("¼", "quarter"), ("¾", "three quarters"),
        ]
        for (c, n) in symbols where !seen.contains(c) {
            seen.insert(c)
            out.append(EmojiEntry(char: c, name: n.split(separator: " ").first.map { String($0).capitalized } ?? n,
                                  category: "Keyboard & Math", keywords: n.split(separator: " ").map(String.init), toneable: false))
        }
        return out
    }

    /// "WHITE SMILING FACE" → "Smiling Face", "THUMBS UP SIGN" → "Thumbs Up".
    static func displayName(_ unicodeName: String) -> String {
        var n = unicodeName.capitalized
        for prefix in ["Black ", "White "] where n.hasPrefix(prefix) && n.count > prefix.count + 4 { n = String(n.dropFirst(prefix.count)) }
        for suffix in [" Sign", " Symbol"] where n.hasSuffix(suffix) && n.count > suffix.count + 3 { n = String(n.dropLast(suffix.count)) }
        return n.replacingOccurrences(of: "Flag: ", with: "Flag: ")
    }

    static func search(_ q: String) -> [EmojiEntry] {
        let words = q.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return all }
        let scored = all.compactMap { e -> (EmojiEntry, Int)? in
            var score = 0
            for w in words {
                if e.keywords.contains(w) { score += 3 }
                else if e.keywords.contains(where: { $0.hasPrefix(w) }) { score += 2 }
                else if e.char == w { score += 5 }
                else { return nil }
            }
            return (e, score)
        }
        return scored.sorted { $0.1 > $1.1 || ($0.1 == $1.1 && $0.0.name.count < $1.0.name.count) }.map(\.0)
    }
}

extension LauncherController {
    func openEmojiPicker(query initial: String = "") {
        push(LauncherPage(title: "Emoji & Symbols", placeholder: "Search emoji and symbols…", icon: .symbol("face.smiling.inverse", .yellow), kind: .list({ [weak self] q in
            guard let self else { return [] }
            return self.emojiSections(q)
        }), initialQuery: initial, layout: .grid(columns: 9), filters: ["All Categories"] + EmojiCatalog.categories))
    }

    func emojiSections(_ q: String) -> [SearchSection] {
        let tone = settings.emojiSkinTone
        let pins = UserDefaults.standard.stringArray(forKey: "launcher.emoji.pins") ?? []
        let filter = pageFilter
        func item(_ e: EmojiEntry) -> SearchItem { emojiItem(e, tone: tone, pinned: pins.contains(e.char)) }
        var list = EmojiCatalog.search(q)
        if filter != "All Categories", !filter.isEmpty { list = list.filter { $0.category == filter } }
        guard q.isEmpty else {
            return [SearchSection(title: list.isEmpty ? "No matches" : "", items: list.prefix(600).map(item))]
        }
        var out: [SearchSection] = []
        let byChar = Dictionary(EmojiCatalog.all.map { ($0.char, $0) }, uniquingKeysWith: { a, _ in a })
        if filter == "All Categories" || filter.isEmpty {
            let pinned = pins.compactMap { byChar[$0] }
            if !pinned.isEmpty { out.append(SearchSection(title: "Pinned", items: pinned.map(item))) }
            let usage = store.allUsage().filter { $0.key.hasPrefix("emoji:") }.sorted { $0.value.last > $1.value.last }
            let recent = usage.prefix(18).compactMap { byChar[String($0.key.dropFirst(6))] }.filter { !pins.contains($0.char) }
            if !recent.isEmpty { out.append(SearchSection(title: "Recently Used", items: recent.map(item))) }
        }
        for cat in EmojiCatalog.categories where filter == "All Categories" || filter.isEmpty || filter == cat {
            let items = list.filter { $0.category == cat }
            if !items.isEmpty { out.append(SearchSection(title: cat, items: items.map(item))) }
        }
        return out
    }

    private func emojiItem(_ e: EmojiEntry, tone: Int, pinned: Bool) -> SearchItem {
        let char = e.with(tone: tone)
        var actions: [LauncherAction] = [
            LauncherAction("Paste \(char)", symbol: "doc.on.clipboard") { c in
                c.hide()
                TextInserter.insert(char)
            },
            LauncherAction("Copy to Clipboard", symbol: "doc.on.doc", shortcut: .cmdReturn) { c in
                c.copyToClipboard(char, label: "\(char) \(e.name)")
            },
            LauncherAction("Copy Name", symbol: "textformat", shortcut: .cmdShift("c")) { c in c.copyToClipboard(e.name, label: e.name) },
            LauncherAction(pinned ? "Unpin" : "Pin", symbol: pinned ? "pin.slash" : "pin", shortcut: .cmdShift("p")) { c in
                var pins = UserDefaults.standard.stringArray(forKey: "launcher.emoji.pins") ?? []
                if pinned { pins.removeAll { $0 == e.char } } else { pins.insert(e.char, at: 0) }
                UserDefaults.standard.set(pins, forKey: "launcher.emoji.pins")
                c.refreshPage()
            },
        ]
        if e.toneable {
            let tones = ["Default", "Light", "Medium-Light", "Medium", "Medium-Dark", "Dark"]
            for (i, t) in tones.enumerated() where i != tone {
                actions.append(LauncherAction("Skin Tone: \(t) \(e.with(tone: i))", symbol: "hand.raised") { c in
                    c.settings.emojiSkinTone = i
                    c.refreshPage()
                })
            }
        }
        return SearchItem(id: "emoji:" + e.char, title: e.name, icon: .text(char), kind: .emoji, actions: actions)
    }
}
