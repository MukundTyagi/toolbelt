import AppKit
import SwiftUI

/// Saved links (web, file, deep link) with optional {argument} placeholders.
@MainActor
enum QuicklinksProvider {
    static func items(_ links: [Quicklink], controller c: LauncherController) -> [SearchItem] {
        links.map { item(for: $0, argumentText: nil) }
    }

    static func item(for q: Quicklink, argumentText: String?) -> SearchItem {
        let args = q.arguments
        var title = q.name
        if let argumentText { title = "\(q.name): \(argumentText)" }
        let open = LauncherAction(args.isEmpty || argumentText != nil ? "Open Quicklink" : "Open with Arguments…", symbol: "arrow.up.forward.app") { c in
            c.openQuicklink(q, inlineArgument: argumentText)
        }
        var subtitle = q.link.replacingOccurrences(of: #"\{[^}]*\}"#, with: "…", options: .regularExpression)
        if subtitle.count > 60 { subtitle = String(subtitle.prefix(60)) + "…" }
        return SearchItem(
            id: "ql:\(q.id)", title: title, subtitle: argumentText == nil ? subtitle : "", icon: icon(for: q), kind: .quicklink,
            keywords: q.tags + [host(q) ?? ""].filter { !$0.isEmpty },
            actions: [
                open,
                LauncherAction("Copy Link", symbol: "doc.on.doc", shortcut: .cmdShift("c")) { c in
                    c.copyToClipboard(q.link, label: q.link)
                },
                LauncherAction("Edit Quicklink", symbol: "pencil", shortcut: .cmd("e")) { c in c.editQuicklink(q) },
                LauncherAction("Duplicate Quicklink", symbol: "plus.square.on.square", shortcut: .cmd("d")) { c in
                    var copy = q; copy.id = 0; copy.name += " copy"
                    c.store.saveQuicklink(copy); c.reloadContext(); c.stayOpen(); c.queryChanged()
                },
                LauncherAction("Create Quicklink", symbol: "plus", shortcut: .cmd("n")) { c in c.createQuicklink() },
                LauncherAction("Delete Quicklink", symbol: "trash", shortcut: .ctrlX, style: .destructive) { c in
                    c.confirm(title: "Delete “\(q.name)”?", message: "This can't be undone.", button: "Delete") {
                        c.store.deleteQuicklink(id: q.id); c.reloadContext()
                    }
                },
            ])
    }

    static func host(_ q: Quicklink) -> String? {
        let probe = q.link.replacingOccurrences(of: #"\{[^}]*\}"#, with: "x", options: .regularExpression)
        return URL(string: probe)?.host
    }

    static func icon(for q: Quicklink) -> ItemIcon {
        if q.isFileLink { return .file((q.link as NSString).expandingTildeInPath) }
        if let host = host(q), let img = Favicons.cached(host) { return .image(img) }
        if let host = host(q) { Favicons.fetch(host) }
        if let app = q.app { return .file(app) }
        let probe = q.link.replacingOccurrences(of: #"\{[^}]*\}"#, with: "x", options: .regularExpression)
        if let url = URL(string: probe), !["http", "https"].contains(url.scheme ?? ""),
           let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) {
            return .file(appURL.path)
        }
        return .symbol("link", .blue)
    }

    /// "name rest of words" → the quicklink with arguments whose name or alias starts the query.
    static func inlineMatches(_ query: String, links: [Quicklink], aliases: [String: String]) -> [SearchItem] {
        let lower = query.lowercased()
        var out: [SearchItem] = []
        for q in links where !q.arguments.isEmpty {
            let keys = [q.name.lowercased(), aliases["ql:\(q.id)"]].compactMap { $0 }.filter { !$0.isEmpty }
            for k in keys where lower.hasPrefix(k + " ") {
                let rest = String(query.dropFirst(k.count + 1)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { out.append(item(for: q, argumentText: rest)); break }
            }
        }
        return out
    }
}

extension LauncherController {
    func openQuicklink(_ q: Quicklink, inlineArgument: String?) {
        let specs = q.arguments
        let go: ([String: String]) -> Void = { [weak self] values in
            let r = Placeholders.resolve(q.link, context: SnippetExpander.placeholderContext(arguments: values, encode: !q.isFileLink))
            let target = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let url: URL? = q.isFileLink ? URL(fileURLWithPath: (target as NSString).expandingTildeInPath) : URL(string: target)
            guard let url else { HUD.shared.failure("Couldn't open the link", detail: target); return }
            if let app = q.app {
                NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: app), configuration: NSWorkspace.OpenConfiguration())
            } else {
                NSWorkspace.shared.open(url)
            }
            self?.hide()
        }
        if specs.isEmpty { go([:]); return }
        var pre: [String: String] = [:]
        if let inlineArgument, let first = specs.first { pre[first.name] = inlineArgument }
        if specs.allSatisfy({ pre[$0.name] != nil }) { go(pre); return }
        stayOpen()
        askArguments(specs, title: q.name, icon: QuicklinksProvider.icon(for: q), prefilled: pre, then: go)
    }

    func createQuicklink(link: String = "") {
        hide()
        EditorWindow.shared.editQuicklink(link.isEmpty ? nil : Quicklink(id: 0, name: "", link: link, app: nil, tags: [])) { [weak self] q in
            self?.store.saveQuicklink(q)
            self?.reloadContext()
            HUD.shared.success("Quicklink saved", detail: q.name)
        }
    }

    func editQuicklink(_ q: Quicklink) {
        hide()
        EditorWindow.shared.editQuicklink(q) { [weak self] q in
            self?.store.saveQuicklink(q)
            self?.reloadContext()
            HUD.shared.success("Quicklink saved")
        }
    }

    func openQuicklinks() {
        push(LauncherPage(title: "Quicklinks", placeholder: "Search quicklinks…", icon: .symbol("link", .blue), kind: .list({ [weak self] q in
            guard let self else { return [] }
            var items = QuicklinksProvider.items(self.store.quicklinks(), controller: self)
            if !q.isEmpty { items = Ranker.rank(items, query: q, context: Ranker.Context()) }
            let create = SearchItem(id: "ql-create", title: "Create Quicklink", icon: .symbol("plus", .blue), kind: .info,
                                    actions: [LauncherAction("Create Quicklink", symbol: "plus") { c in c.createQuicklink() }])
            return (items.isEmpty ? [] : [SearchSection(title: "Quicklinks", items: items)]) + [SearchSection(title: "", items: [create])]
        })))
    }
}

/// Site icons fetched straight from the site (no third-party favicon service), cached on disk.
@MainActor
enum Favicons {
    private static var memory: [String: NSImage] = [:]
    private static var inFlight: Set<String> = []
    private static let dir: URL = {
        let d = LauncherStore.defaultURL.deletingLastPathComponent().appendingPathComponent("Favicons", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static func cached(_ host: String) -> NSImage? {
        if let i = memory[host] { return i }
        let file = dir.appendingPathComponent(host + ".img")
        if let i = NSImage(contentsOf: file) { memory[host] = i; return i }
        return nil
    }

    static func fetch(_ host: String) {
        guard !inFlight.contains(host), !FileManager.default.fileExists(atPath: dir.appendingPathComponent(host + ".none").path) else { return }
        inFlight.insert(host)
        Task {
            var data: Data?
            for path in ["/apple-touch-icon.png", "/favicon.ico"] {
                guard let url = URL(string: "https://\(host)\(path)") else { continue }
                var req = URLRequest(url: url, timeoutInterval: 6)
                req.setValue("Toolbelt", forHTTPHeaderField: "User-Agent")
                if let (d, resp) = try? await URLSession.shared.data(for: req), (resp as? HTTPURLResponse)?.statusCode == 200,
                   NSImage(data: d) != nil { data = d; break }
            }
            inFlight.remove(host)
            if let data {
                try? data.write(to: dir.appendingPathComponent(host + ".img"))
                memory[host] = NSImage(data: data)
                NotificationCenter.default.post(name: .launcherSnippetsChanged, object: nil)
            } else {
                try? Data().write(to: dir.appendingPathComponent(host + ".none"))
            }
        }
    }
}
