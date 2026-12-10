import AppKit

/// Watches typing (through KeyboardHub) and replaces snippet keywords with their text.
final class SnippetExpander: @unchecked Sendable {
    static let shared = SnippetExpander()

    private let lock = NSLock()
    private var matcher = SnippetMatcher()
    private var byKeyword: [String: Snippet] = [:]
    private var enabled = false

    /// Called on the main thread when snippets or settings change.
    func reload(snippets: [Snippet], enabled: Bool, mode: SnippetMatcher.Mode, withinWords: Bool) {
        var map: [String: Snippet] = [:]
        for s in snippets { if let k = s.keyword, !k.isEmpty { map[k] = s } }
        lock.lock()
        byKeyword = map
        matcher.keywords = Array(map.keys)
        matcher.mode = mode
        matcher.expandWithinWords = withinWords
        matcher.reset()
        self.enabled = enabled && !map.isEmpty
        lock.unlock()
    }

    var isActive: Bool { lock.lock(); defer { lock.unlock() }; return enabled }

    /// Runs on the keyboard tap thread: must stay cheap.
    func handle(_ key: KeyboardHub.TypedKey) {
        lock.lock()
        guard enabled else { lock.unlock(); return }
        var found: (SnippetMatcher.Match, Snippet)?
        switch key {
        case .reset: matcher.reset()
        case .backspace: matcher.backspace()
        case .text(let t):
            if let m = matcher.feed(t), let s = byKeyword[m.keyword] { found = (m, s) }
        }
        lock.unlock()
        if let (match, snippet) = found {
            DispatchQueue.main.async { MainActor.assumeIsolated { SnippetExpander.expand(snippet, match: match) } }
        }
    }

    @MainActor
    static func expand(_ snippet: Snippet, match: SnippetMatcher.Match) {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let settings = LauncherModule.sharedSettings
        if front == Bundle.main.bundleIdentifier || settings?.snippetExcludedApps.contains(front) == true { return }
        let resolved = Placeholders.resolve(snippet.text, context: placeholderContext(arguments: [:]))
        let text = resolved.text + match.trailing
        let offset = resolved.cursorOffsetFromEnd > 0 ? resolved.cursorOffsetFromEnd + match.trailing.count : 0
        TextInserter.insert(text, cursorOffsetFromEnd: offset, deleteBefore: match.deleteCount)
        LauncherStore.shared.recordSnippetUse(id: snippet.id)
    }

    /// The standard placeholder context: clipboard history, selection, snippets, browser tab.
    @MainActor
    static func placeholderContext(arguments: [String: String], encode: Bool = false) -> Placeholders.Context {
        var ctx = Placeholders.Context()
        ctx.arguments = arguments
        ctx.encodeArguments = encode
        ctx.clipboard = { offset in
            if offset == 0 { return NSPasteboard.general.string(forType: .string) }
            let recent = LauncherStore.shared.recentClips(limit: offset + 1).filter { $0.kind != .image }
            return recent[safe: offset]?.text
        }
        ctx.selection = { Placeholders.selectedText() }
        ctx.snippet = { name in LauncherStore.shared.snippets().first { $0.name.lowercased() == name.lowercased() || $0.keyword == name }?.text }
        ctx.browserTab = { Placeholders.frontBrowserURL() }
        return ctx
    }
}

// MARK: - Importers

enum SnippetImporter {
    struct Item: Equatable { var name: String; var keyword: String?; var text: String }

    /// Raycast-style JSON: [{"name","text","keyword"}], also {"snippets":[…]}.
    static func parseJSON(_ data: Data) -> [Item] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let arr = (obj as? [[String: Any]]) ?? ((obj as? [String: Any])?["snippets"] as? [[String: Any]]) ?? []
        return arr.compactMap { d in
            guard let text = (d["text"] ?? d["snippet"] ?? d["content"]) as? String else { return nil }
            let keyword = (d["keyword"] ?? d["trigger"]) as? String
            let name = (d["name"] as? String) ?? keyword ?? String(text.prefix(30))
            return Item(name: name, keyword: keyword?.isEmpty == true ? nil : keyword, text: text)
        }
    }

    /// Espanso match files: `- trigger: ":x"` / `replace: "…"` (quoted, plain or `|` block).
    static func parseEspanso(_ yaml: String) -> [Item] {
        var out: [Item] = []
        var trigger: String?
        var replace: String?
        var blockIndent: Int?
        var block: [String] = []
        func flush() {
            if blockIndent != nil { replace = block.joined(separator: "\n"); blockIndent = nil; block = [] }
            if let t = trigger, let r = replace { out.append(Item(name: t, keyword: t, text: convertEspanso(r))) }
            trigger = nil; replace = nil
        }
        func unquote(_ s: String) -> String {
            var v = s.trimmingCharacters(in: .whitespaces)
            if v.count >= 2, (v.hasPrefix("\"") && v.hasSuffix("\"")) {
                v = String(v.dropFirst().dropLast())
                v = v.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\t", with: "\t")
                    .replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
            } else if v.count >= 2, v.hasPrefix("'") && v.hasSuffix("'") {
                v = String(v.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
            }
            return v
        }
        for raw in yaml.components(separatedBy: .newlines) {
            let indent = raw.prefix { $0 == " " }.count
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let bi = blockIndent {
                if line.isEmpty || indent >= bi { block.append(String(raw.dropFirst(min(bi, indent)))); continue }
                replace = block.joined(separator: "\n").trimmingCharacters(in: .newlines)
                blockIndent = nil; block = []
            }
            if line.hasPrefix("- trigger:") || line.hasPrefix("-  trigger:") {
                flush()
                trigger = unquote(String(line[line.index(after: line.firstIndex(of: ":")!)...]))
            } else if line.hasPrefix("trigger:") {
                if trigger != nil && replace != nil { flush() }
                trigger = unquote(String(line.dropFirst(8)))
            } else if line.hasPrefix("replace:") {
                let v = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
                if v.hasPrefix("|") || v.hasPrefix(">") { blockIndent = indent + 2 } else { replace = unquote(v) }
            } else if line.hasPrefix("- ") {
                flush()
            }
        }
        flush()
        return out
    }

    static func convertEspanso(_ s: String) -> String {
        s.replacingOccurrences(of: "$|$", with: "{cursor}")
            .replacingOccurrences(of: "{{clipboard}}", with: "{clipboard}")
            .replacingOccurrences(of: "{{date}}", with: "{date}")
            .replacingOccurrences(of: "{{time}}", with: "{time}")
    }

    /// An Alfred `.alfredsnippets` file (a zip of JSON files).
    static func parseAlfred(zip: URL) -> [Item] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", zip.path, tmp.path]
        try? p.run()
        p.waitUntilExit()
        let files = (FileManager.default.enumerator(at: tmp, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "json" }
        return files.compactMap { url in
            guard let d = try? Data(contentsOf: url), let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let s = obj["alfredsnippet"] as? [String: Any], let text = s["snippet"] as? String else { return nil }
            let kw = (s["keyword"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return Item(name: (s["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? kw ?? String(text.prefix(30)), keyword: kw, text: text)
        }
    }

    /// macOS Text Replacements (System Settings → Keyboard → Text Replacements).
    static func macTextReplacements() -> [Item] {
        let path = NSHomeDirectory() + "/Library/KeyboardServices/TextReplacements.db"
        guard FileManager.default.fileExists(atPath: path) else { return [] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT ZSHORTCUT, ZPHRASE FROM ZTEXTREPLACEMENTENTRY WHERE ZWASDELETED = 0", -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [Item] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let a = sqlite3_column_text(stmt, 0), let b = sqlite3_column_text(stmt, 1) else { continue }
            let kw = String(cString: a), phrase = String(cString: b)
            out.append(Item(name: kw, keyword: kw, text: phrase))
        }
        return out
    }

    /// Adds items, skipping ones whose keyword (or name+text) already exists. Returns how many were added.
    static func add(_ items: [Item], to store: LauncherStore) -> Int {
        let existing = store.snippets()
        var keywords = Set(existing.compactMap(\.keyword))
        var pairs = Set(existing.map { $0.name + "\u{0}" + $0.text })
        var n = 0
        for it in items {
            if let k = it.keyword, keywords.contains(k) { continue }
            if pairs.contains(it.name + "\u{0}" + it.text) { continue }
            store.saveSnippet(Snippet(id: 0, name: it.name, keyword: it.keyword, text: it.text, created: Date(), uses: 0))
            if let k = it.keyword { keywords.insert(k) }
            pairs.insert(it.name + "\u{0}" + it.text)
            n += 1
        }
        return n
    }

    static func exportJSON(_ snippets: [Snippet]) -> Data {
        let arr = snippets.map { s -> [String: String] in
            var d = ["name": s.name, "text": s.text]
            if let k = s.keyword { d["keyword"] = k }
            return d
        }
        return (try? JSONSerialization.data(withJSONObject: arr, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }
}

import SQLite3
