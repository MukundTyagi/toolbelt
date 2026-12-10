import AppKit
import CoreServices

/// File and folder search over the Spotlight index, scoped to chosen folders,
/// skipping hidden, cache, Library and build folders plus anything a
/// `.gitignore` or `.toolbeltignore` excludes.
final class FileSearch: @unchecked Sendable {
    struct Hit: Equatable { let path: String; let name: String; let isFolder: Bool; let lastUsed: Date? }

    static let skippedComponents: Set<String> = ["Library", "node_modules", "DerivedData", "Caches", "Pods", "build",
                                                  ".build", "__pycache__", "venv", ".venv", "target", "dist", "coverage",
                                                  "bower_components", "site-packages", "Carthage", "vendor", "xcuserdata"]

    /// Reading .gitignore files means opening folders such as Documents and Downloads,
    /// which makes macOS ask for access, so it's opt-in.
    var respectIgnoreFiles = false

    private let ignoreCache = NSCache<NSString, IgnoreRules>()

    func search(_ query: String, scopes: [String], limit: Int, contents: Bool = false, substring: Bool = true) -> [Hit] {
        let words = query.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        let escaped = words.map { $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "*", with: "\\*") }
        let queryString: String
        if contents {
            queryString = escaped.map { "(kMDItemTextContent == \"\($0)*\"cdw || kMDItemFSName == \"*\($0)*\"cd)" }.joined(separator: " && ")
        } else {
            // Word-prefix matching ("sys" → "System Report.pdf", "my-system.txt") uses the index's
            // tokens and is 2–3× faster than a substring scan, so root search uses it.
            queryString = escaped.map { substring ? "kMDItemFSName == \"*\($0)*\"cd" : "kMDItemFSName == \"\($0)*\"cdw" }.joined(separator: " && ")
        }
        guard let mdq = MDQueryCreate(kCFAllocatorDefault, queryString as CFString,
                                      [kMDItemPath, kMDItemLastUsedDate, kMDItemContentTypeTree] as CFArray, nil) else { return [] }
        MDQuerySetSearchScope(mdq, scopes as CFArray, 0)
        MDQuerySetMaxCount(mdq, contents ? 300 : 2500)
        guard MDQueryExecute(mdq, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        let count = MDQueryGetResultCount(mdq)
        var hits: [(Hit, Int)] = []
        let home = NSHomeDirectory()
        let joined = words.joined(separator: " ")
        for i in 0..<count {
            guard let raw = MDQueryGetResultAtIndex(mdq, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String, !isExcludedByName(path) else { continue }
            let name = (path as NSString).lastPathComponent
            let types = MDItemCopyAttribute(item, kMDItemContentTypeTree) as? [String] ?? []
            let isFolder = types.contains("public.folder") && !name.hasSuffix(".app")
            if name.hasSuffix(".app") { continue }   // apps come from the app list
            let lastUsed = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
            var score = FuzzyMatcher.match(joined, in: name)?.score ?? 50
            if let lastUsed {
                let days = Date().timeIntervalSince(lastUsed) / 86400
                score += days < 2 ? 150 : days < 14 ? 90 : days < 90 ? 40 : 0
            }
            score -= path.split(separator: "/").count * 4
            if isFolder { score += 10 }
            hits.append((Hit(path: path, name: name, isFolder: isFolder, lastUsed: lastUsed), score))
        }
        // Ignore-file checks read from disk, so only run them until we have enough.
        var out: [Hit] = []
        for (hit, _) in hits.sorted(by: { $0.1 > $1.1 }) {
            if !isExcluded(hit.path, home: home) { out.append(hit) }
            if out.count >= limit { break }
        }
        return out
    }

    /// The cheap part of `isExcluded`: path components only, no disk reads.
    func isExcludedByName(_ path: String) -> Bool {
        let comps = path.split(separator: "/").map(String.init)
        for (i, c) in comps.enumerated() {
            if c.hasPrefix(".") || Self.skippedComponents.contains(c) { return true }
            let inner = i < comps.count - 1
            if inner && (c.hasSuffix(".app") || c.hasSuffix(".xcodeproj") || c.hasSuffix(".photoslibrary") || c.hasSuffix(".xcassets")
                         || c.hasSuffix(".bundle") || c.hasSuffix(".framework")) { return true }
        }
        return false
    }

    func isExcluded(_ path: String, home: String) -> Bool {
        if isExcludedByName(path) { return true }
        // .gitignore / .toolbeltignore rules from the folders above it (inside home only).
        guard respectIgnoreFiles, path.hasPrefix(home) else { return false }
        var dir = (path as NSString).deletingLastPathComponent
        var depth = 0
        while dir.count >= home.count, depth < 12 {
            let rules = rules(for: dir)
            if !rules.patterns.isEmpty {
                let relative = String(path.dropFirst(dir.count + 1))
                if rules.matches(relative) { return true }
            }
            if dir == home { break }
            dir = (dir as NSString).deletingLastPathComponent
            depth += 1
        }
        return false
    }

    private func rules(for dir: String) -> IgnoreRules {
        if let cached = ignoreCache.object(forKey: dir as NSString) { return cached }
        var patterns: [String] = []
        for file in [".gitignore", ".toolbeltignore", ".rayignore"] {
            if let text = try? String(contentsOfFile: (dir as NSString).appendingPathComponent(file), encoding: .utf8) {
                patterns += text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("!") }
            }
        }
        let r = IgnoreRules(patterns: patterns)
        ignoreCache.setObject(r, forKey: dir as NSString)
        return r
    }

    final class IgnoreRules {
        let patterns: [String]
        init(patterns: [String]) { self.patterns = patterns }

        /// Simplified gitignore: a pattern matches any path component (or, with a
        /// slash, the relative path prefix).
        func matches(_ relative: String) -> Bool {
            let comps = relative.split(separator: "/").map(String.init)
            for raw in patterns {
                var p = raw
                if p.hasSuffix("/") { p.removeLast() }
                if p.hasPrefix("/") { p.removeFirst() }
                if p.contains("/") {
                    if fnmatch(p, relative, 0) == 0 || relative.hasPrefix(p + "/") { return true }
                } else {
                    for c in comps where fnmatch(p, c, 0) == 0 { return true }
                }
            }
            return false
        }
    }

    @MainActor
    static func item(for hit: Hit) -> SearchItem {
        fileItem(path: hit.path, isFolder: hit.isFolder)
    }

    @MainActor
    static func fileItem(path: String, isFolder: Bool) -> SearchItem {
        let url = URL(fileURLWithPath: path)
        let parent = (path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        var actions: [LauncherAction] = [
            LauncherAction(isFolder ? "Open Folder" : "Open File", symbol: "arrow.up.forward.square") { _ in NSWorkspace.shared.open(url) },
            LauncherAction("Show in Finder", symbol: "folder", shortcut: .cmdReturn) { _ in NSWorkspace.shared.activateFileViewerSelecting([url]) },
        ]
        if isFolder {
            actions.append(LauncherAction("Browse Folder", symbol: "list.bullet.indent", shortcut: KeyShortcut(key: .tab, modifiers: [])) { c in
                c.browseFolder(path)
            })
        }
        actions += [
            LauncherAction("Enclosing Folder", symbol: "arrow.turn.left.up", shortcut: KeyShortcut(key: .tab, modifiers: .shift)) { c in
                c.browseFolder((path as NSString).deletingLastPathComponent, select: path)
            },
            LauncherAction("Quick Look", symbol: "eye", shortcut: .cmd("y")) { c in c.quickLook(path) },
            LauncherAction("Open in File Wheel", symbol: "circle.dashed", shortcut: .cmdShift("w")) { c in c.hooks.openFileWheel([url]) },
            LauncherAction("Copy Path", symbol: "doc.on.doc", shortcut: .cmdShift("c")) { c in c.copyToClipboard(path, label: "Path") },
            LauncherAction("Copy File", symbol: "doc.on.clipboard", shortcut: KeyShortcut(key: .char("c"), modifiers: [.command, .option])) { c in
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.writeObjects([url as NSURL])
                c.showToast("Copied \(url.lastPathComponent)")
            },
            LauncherAction("Move to Trash", symbol: "trash", shortcut: .ctrlX, style: .destructive) { c in
                c.confirm(title: "Move “\(url.lastPathComponent)” to the Trash?", message: "You can put it back from the Trash.", button: "Move to Trash") {
                    NSWorkspace.shared.recycle([url]) { _, error in
                        if error == nil { DispatchQueue.main.async { HUD.shared.success("Moved to Trash") } }
                    }
                }
            },
        ]
        return SearchItem(id: "file:" + path, title: (path as NSString).lastPathComponent, subtitle: parent,
                          icon: .file(path), kind: isFolder ? .folder : .file, actions: actions)
    }
}
