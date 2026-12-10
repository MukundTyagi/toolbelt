import AppKit
import SwiftUI

extension LauncherController {
    // MARK: - Arguments

    /// Asks for each argument in turn (a text field, or a list when it has options),
    /// then calls `then` with name → value. Defaults are pre-filled.
    func askArguments(_ specs: [Placeholders.ArgumentSpec], title: String, icon: ItemIcon,
                      prefilled: [String: String] = [:], then: @escaping ([String: String]) -> Void) {
        var values = prefilled
        func step(_ i: Int) {
            guard i < specs.count else { then(values); return }
            let spec = specs[i]
            if values[spec.name] != nil { step(i + 1); return }
            let label = spec.name.prefix(1).uppercased() + spec.name.dropFirst()
            if !spec.options.isEmpty {
                push(LauncherPage(title: "\(title): \(label)", placeholder: "Choose \(spec.name)…", icon: icon, kind: .list({ q in
                    var items = spec.options.map { o in
                        SearchItem(id: "opt:" + o, title: o, icon: .symbol("list.bullet", .gray), kind: .info, actions: [
                            LauncherAction("Choose", symbol: "checkmark") { c in
                                c.stayOpen()
                                values[spec.name] = o
                                c.pop()
                                DispatchQueue.main.async { step(i + 1) }
                            }])
                    }
                    if !q.isEmpty { items = Ranker.rank(items, query: q, context: Ranker.Context()) }
                    return [SearchSection(title: "", items: items)]
                })))
            } else {
                push(LauncherPage(title: "\(title): \(label)", placeholder: label + (spec.defaultValue.map { " (default: \($0))" } ?? ""),
                                  icon: icon, kind: .input(hint: "Press ↵ to continue") { text in
                    values[spec.name] = text.isEmpty ? (spec.defaultValue ?? "") : text
                    DispatchQueue.main.async { step(i + 1) }
                    return nil
                }))
            }
        }
        step(0)
    }

    // MARK: - Snippets

    func openSnippets(query initial: String = "") {
        push(LauncherPage(title: "Snippets", placeholder: "Search snippets by name, keyword or text…",
                          icon: .symbol("text.quote", .pink), kind: .list({ [weak self] q in
            self?.snippetSections(q) ?? []
        }), initialQuery: initial, layout: .preview))
    }

    func snippetSections(_ q: String) -> [SearchSection] {
        let all = store.snippets()
        var items = all.map(snippetItem)
        if !q.isEmpty {
            let lower = q.lowercased()
            let ranked = Ranker.rank(items, query: q, context: Ranker.Context())
            let rankedIDs = Set(ranked.map(\.id))
            let byText = items.filter { item in
                !rankedIDs.contains(item.id) && all.first { "snippet:\($0.id)" == item.id }?.text.lowercased().contains(lower) == true
            }
            items = ranked + byText
        }
        let create = SearchItem(id: "snippet-create", title: "Create Snippet", icon: .symbol("plus", .pink), kind: .info,
                                actions: [LauncherAction("Create Snippet", symbol: "plus") { c in c.createSnippet(text: q.isEmpty ? "" : q) }],
                                preview: ItemPreview(body: .text("Save text you type often and paste it with a keyword or from here.\n\nPlaceholders such as {clipboard}, {date}, {cursor} and {argument name=\"name\"} are filled in when it's used.", monospaced: false)))
        if all.isEmpty {
            return [SearchSection(title: "", items: [create] + importItems())]
        }
        var out: [SearchSection] = []
        if !items.isEmpty { out.append(SearchSection(title: "Snippets (\(all.count))", items: items)) }
        out.append(SearchSection(title: "", items: [create]))
        return out
    }

    private func importItems() -> [SearchItem] {
        [SearchItem(id: "snippet-import", title: "Import Snippets…", subtitle: "JSON, Espanso or Alfred", icon: .symbol("square.and.arrow.down", .gray), kind: .info,
                    actions: [LauncherAction("Import", symbol: "square.and.arrow.down") { c in c.importSnippetsFromFile() }],
                    preview: ItemPreview(body: .text("Import a JSON export (name, text, keyword), Espanso match files (.yml) or an Alfred .alfredsnippets file.", monospaced: false))),
         SearchItem(id: "snippet-import-mac", title: "Import macOS Text Replacements", icon: .symbol("character.cursor.ibeam", .gray), kind: .info,
                    actions: [LauncherAction("Import", symbol: "square.and.arrow.down") { c in c.importMacTextReplacements() }],
                    preview: ItemPreview(body: .text("Copies your Text Replacements from System Settings → Keyboard as snippets with the same keywords.", monospaced: false)))]
    }

    private func snippetItem(_ s: Snippet) -> SearchItem {
        let front = NSWorkspace.shared.frontmostApplication?.localizedName
        let args = Placeholders.arguments(in: s.text)
        var meta: [(String, String)] = [("Name", s.name)]
        if let k = s.keyword { meta.append(("Keyword", k)) }
        if !args.isEmpty { meta.append(("Asks for", args.map(\.name).joined(separator: ", "))) }
        meta.append(("Used", s.uses == 1 ? "once" : "\(s.uses) times"))
        return SearchItem(
            id: "snippet:\(s.id)", title: s.name, icon: .symbol("text.quote", .pink), kind: .snippet, accessory: s.keyword,
            keywords: [s.keyword ?? ""].filter { !$0.isEmpty },
            actions: [
                LauncherAction(front.map { "Paste to \($0)" } ?? "Paste", symbol: "doc.on.clipboard") { c in c.useSnippet(s, paste: true) },
                LauncherAction("Copy to Clipboard", symbol: "doc.on.doc", shortcut: .cmdReturn) { c in c.useSnippet(s, paste: false) },
                LauncherAction("Edit Snippet", symbol: "pencil", shortcut: .cmd("e")) { c in c.editSnippet(s) },
                LauncherAction("Duplicate Snippet", symbol: "plus.square.on.square", shortcut: .cmd("d")) { c in
                    var copy = s; copy.id = 0; copy.name += " copy"; copy.keyword = nil
                    c.store.saveSnippet(copy); c.reloadSnippets(); c.refreshPage()
                },
                LauncherAction("Create Snippet", symbol: "plus", shortcut: .cmd("n")) { c in c.createSnippet(text: "") },
                LauncherAction("Export All Snippets…", symbol: "square.and.arrow.up") { c in c.exportSnippets() },
                LauncherAction("Import Snippets…", symbol: "square.and.arrow.down") { c in c.importSnippetsFromFile() },
                LauncherAction("Import macOS Text Replacements", symbol: "character.cursor.ibeam") { c in c.importMacTextReplacements() },
                LauncherAction("Delete Snippet", symbol: "trash", shortcut: .ctrlX, style: .destructive) { c in
                    c.confirm(title: "Delete “\(s.name)”?", message: "This can't be undone.", button: "Delete") {
                        c.store.deleteSnippet(id: s.id); c.reloadSnippets()
                    }
                },
            ],
            preview: ItemPreview(body: .text(s.text, monospaced: false), metadata: meta))
    }

    func useSnippet(_ s: Snippet, paste: Bool) {
        let finish: ([String: String]) -> Void = { [weak self] args in
            guard let self else { return }
            let r = Placeholders.resolve(s.text, context: SnippetExpander.placeholderContext(arguments: args))
            self.store.recordSnippetUse(id: s.id)
            if paste {
                self.hide()
                TextInserter.insert(r.text, cursorOffsetFromEnd: r.cursorOffsetFromEnd, restoreClipboard: false)
            } else {
                self.copyToClipboard(r.text, label: s.name)
                self.hide()
            }
        }
        let args = Placeholders.arguments(in: s.text)
        if args.isEmpty { finish([:]) } else {
            stayOpen()
            askArguments(args, title: s.name, icon: .symbol("text.quote", .pink), then: finish)
        }
    }

    func createSnippet(text: String) {
        hide()
        EditorWindow.shared.editSnippet(text.isEmpty ? nil : Snippet(id: 0, name: "", keyword: nil, text: text, created: Date(), uses: 0)) { [weak self] s in
            self?.store.saveSnippet(s)
            self?.reloadSnippets()
            HUD.shared.success("Snippet saved", detail: s.keyword.map { "Type \($0) to insert it" } ?? s.name)
        }
    }

    func editSnippet(_ s: Snippet) {
        hide()
        EditorWindow.shared.editSnippet(s) { [weak self] s in
            self?.store.saveSnippet(s)
            self?.reloadSnippets()
            HUD.shared.success("Snippet saved")
        }
    }

    /// Tells the expander about new or changed snippets.
    func reloadSnippets() {
        SnippetExpander.shared.reload(snippets: store.snippets(), enabled: settings.snippetsExpand,
                                      mode: SnippetMatcher.Mode(rawValue: settings.snippetMode) ?? .delimiterKeep,
                                      withinWords: settings.snippetWithinWords)
        NotificationCenter.default.post(name: .launcherSnippetsChanged, object: nil)
    }

    func importSnippetsFromFile() {
        hide()
        NSApp.activate(ignoringOtherApps: true)
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.message = "Choose a JSON export, Espanso .yml files or an Alfred .alfredsnippets file"
        guard p.runModal() == .OK else { return }
        var items: [SnippetImporter.Item] = []
        for url in p.urls {
            switch url.pathExtension.lowercased() {
            case "yml", "yaml": items += SnippetImporter.parseEspanso((try? String(contentsOf: url, encoding: .utf8)) ?? "")
            case "alfredsnippets", "zip": items += SnippetImporter.parseAlfred(zip: url)
            default: items += SnippetImporter.parseJSON((try? Data(contentsOf: url)) ?? Data())
            }
        }
        let n = SnippetImporter.add(items, to: store)
        reloadSnippets()
        HUD.shared.success(n == 0 ? "No new snippets found" : "Imported \(n) snippet\(n == 1 ? "" : "s")")
    }

    func importMacTextReplacements() {
        let items = SnippetImporter.macTextReplacements()
        let n = SnippetImporter.add(items, to: store)
        reloadSnippets()
        hide()
        HUD.shared.success(items.isEmpty ? "No Text Replacements found" : (n == 0 ? "Already imported" : "Imported \(n) Text Replacement\(n == 1 ? "" : "s")"))
    }

    func exportSnippets() {
        hide()
        NSApp.activate(ignoringOtherApps: true)
        let p = NSSavePanel()
        p.nameFieldStringValue = "Snippets.json"
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let url = p.url else { return }
        do {
            try SnippetImporter.exportJSON(store.snippets()).write(to: url)
            HUD.shared.success("Exported snippets", detail: url.lastPathComponent)
        } catch {
            HUD.shared.failure("Couldn't export", detail: error.localizedDescription)
        }
    }
}

extension Notification.Name {
    static let launcherSnippetsChanged = Notification.Name("toolbelt.launcher.snippetsChanged")
}
