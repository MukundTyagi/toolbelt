import AppKit
import SwiftUI
import Quartz

/// A screen pushed on top of root search (Esc goes back).
struct LauncherPage: Identifiable {
    enum Kind {
        /// A searchable list; the closure is called with the query on every keystroke.
        case list((String) async -> [SearchSection])
        /// The search field is a text input; ↵ submits.
        case input(hint: String, submit: (String) -> String?)
        /// Waits for a key combination.
        case recordHotkey(itemID: String, itemTitle: String)
    }
    let id = UUID()
    var title: String
    var placeholder: String
    var icon: ItemIcon
    var kind: Kind
    var initialQuery = ""
    /// Keep the widget row visible on this page (Manage Widgets).
    var showsWidgets = false
    enum Layout: Equatable { case list, preview, grid(columns: Int), answer }
    var layout: Layout = .list
    /// A dropdown in the search bar (⌘P cycles it); the list closure reads `controller.pageFilter`.
    var filters: [String] = []
    var filterIndex = 0
    var savedQuery = ""
    var savedSelection = 0
}

struct ConfirmRequest: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var button: String
    var run: () -> Void
}

@MainActor
final class LauncherController: NSObject, ObservableObject, NSWindowDelegate {
    enum Focus: Equatable { case list, widgets(Int) }

    let settings: LauncherSettings
    let widgets: WidgetHost
    let store: LauncherStore
    let apps = AppsProvider()
    let files = FileSearch()
    var hooks: LauncherHooks

    @Published var query = "" { didSet { if query != oldValue { queryChanged() } } }
    @Published private(set) var sections: [SearchSection] = []
    @Published var selection = 0
    @Published private(set) var stack: [LauncherPage] = []
    @Published var focus: Focus = .list
    @Published var actionPanelOpen = false
    @Published var actionFilter = ""
    @Published var actionSelection = 0
    @Published var confirmRequest: ConfirmRequest?
    @Published private(set) var isSearchingFiles = false
    @Published private(set) var isVisible = false
    @Published var hotkeyMessage: String?

    private(set) var panel: LauncherPanel!
    weak var searchField: NSTextField?
    private var keyMonitor: Any?
    private var generation = 0
    private var fileWork: DispatchWorkItem?
    private let fileQueue = DispatchQueue(label: "toolbelt.launcher.files", qos: .userInitiated)
    private var hiddenAt = Date.distantPast
    private var resetOnNextShow = false
    private var keepOpenRequested = false
    private var quickLookPath: String?
    private var heightObserver: Any?

    // Cached per-search context (aliases, usage) so typing stays fast.
    private var aliases: [String: String] = [:]
    private var usage: [String: LauncherStore.Usage] = [:]
    private var favoriteIDs: [String] = []
    private var commandItems: [SearchItem] = []
    private var appItems: [SearchItem] = []
    private var quicklinks: [Quicklink] = []
    private var extraItems: [SearchItem] = []   // quicklinks and script commands

    // Diagnostics
    private(set) var lastOpenMs: Double = 0
    private(set) var lastSearchMs: Double = 0
    private(set) var lastFileSearchMs: Double = 0

    init(settings: LauncherSettings, widgets: WidgetHost, store: LauncherStore = .shared, hooks: LauncherHooks) {
        self.settings = settings
        self.widgets = widgets
        self.store = store
        self.hooks = hooks
        super.init()
        apps.refreshIfStale(force: true)
        CurrencyService.shared.refreshIfStale()
    }

    // MARK: - Geometry

    static let width: CGFloat = 750
    static let barHeight: CGFloat = 60
    static let widgetsHeight: CGFloat = 132
    static let listHeight: CGFloat = 414
    /// The footer floats over the bottom of the list; this is the room it takes there.
    static let footerHeight: CGFloat = 48
    /// Shared column guides: every icon starts at `iconColumn`, every title at `textColumn`.
    static let rowInset: CGFloat = 7
    static let iconColumn: CGFloat = 15
    static let iconSize: CGFloat = 22
    static let textColumn: CGFloat = 49
    static let rowHeight: CGFloat = 38

    var currentPage: LauncherPage? { stack.last }

    /// The current page's dropdown choice ("" when it has none).
    var pageFilter: String {
        guard let p = currentPage, !p.filters.isEmpty else { return "" }
        return p.filters[safe: p.filterIndex] ?? p.filters[0]
    }

    func setPageFilter(_ index: Int) {
        guard !stack.isEmpty, !stack[stack.count - 1].filters.isEmpty else { return }
        let n = stack[stack.count - 1].filters.count
        stack[stack.count - 1].filterIndex = (index % n + n) % n
        selection = 0
        lastPageQuery = "\u{1}"
        queryChanged()
    }

    /// Re-runs the current page's search (after an edit or delete).
    func refreshPage(keepSelection: Bool = true) {
        let keep = selection
        stayOpen()
        lastPageQuery = query
        queryChanged()
        if keepSelection {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.selection = min(keep, max(0, self.flatItems.count - 1)) }
        }
    }

    var gridColumns: Int? { if case .grid(let n) = currentPage?.layout { return n }; return nil }

    var showsWidgetRow: Bool {
        guard settings.showWidgets, !widgets.layout.ids.isEmpty else { return false }
        if let page = currentPage { return page.showsWidgets }
        return query.isEmpty
    }

    var showsList: Bool {
        if currentPage != nil { return true }
        return !(settings.compactMode && query.isEmpty)
    }

    var preferredHeight: CGFloat {
        var h = Self.barHeight
        if showsWidgetRow { h += Self.widgetsHeight }
        if showsList { h += listHeight }
        return h
    }

    /// The list grows with its results up to `listHeight`, so a short list doesn't leave
    /// an empty panel. Preview and grid pages always use the full height.
    var listHeight: CGFloat {
        if let page = currentPage, page.layout != .list { return Self.listHeight }
        var h: CGFloat = 0
        for (i, section) in sections.enumerated() where !section.items.isEmpty {
            if !section.title.isEmpty { h += (i == 0 ? 4 : 16) + 14 + 6 }
            for item in section.items { h += item.calculation != nil ? 98 : Self.rowHeight }
            if h > Self.listHeight { return Self.listHeight }
        }
        let content = max(h, Self.rowHeight * 2) + Self.footerHeight + 6
        return min(Self.listHeight, content)
    }

    // MARK: - Show / hide

    func prewarm() {
        guard panel == nil else { return }
        panel = LauncherPanel(controller: self)
        panel.delegate = self
        apps.scanNowIfEmpty()
        reloadContext()
        rootSearch()
        // Wake Spotlight so the first real file search is fast.
        let scopes = settings.searchScopes
        fileQueue.async { [files] in _ = files.search("readme", scopes: scopes, limit: 1, substring: false) }
    }

    func toggle() {
        if isVisible, panel.isKeyWindow { hide() } else { show() }
    }

    /// Text selected in the app that was in front when the launcher opened (for AI commands).
    var selectionAtOpen: String?

    func show(query initial: String? = nil) {
        let start = CACurrentMediaTime()
        if !isVisible { selectionAtOpen = Placeholders.selectedText()?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
        prewarm()
        if resetOnNextShow || Date().timeIntervalSince(hiddenAt) > settings.resetAfter { resetToRoot() }
        resetOnNextShow = false
        reloadContext()
        apps.refreshIfStale { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.appItems = []; if self?.currentPage == nil, self?.isVisible == true { self?.rootSearch() } } }
        }
        CurrencyService.shared.refreshIfStale()
        if let initial { query = initial }
        if currentPage == nil { rootSearch() }
        positionPanel()
        isVisible = true
        panel.alphaValue = 1
        panel.makeKeyAndOrderFront(nil)
        if let field = searchField {
            panel.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
        installKeyMonitor()
        if settings.showWidgets { widgets.startLive() }
        lastOpenMs = (CACurrentMediaTime() - start) * 1000
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        actionPanelOpen = false
        confirmRequest = nil
        hiddenAt = Date()
        removeKeyMonitor()
        widgets.stopLive()
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().orderOut(nil) }
        panel?.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        // Quick Look and our own confirmations keep the launcher open.
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible, !self.panel.isKeyWindow else { return }
            if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isKeyWindow { return }
            self.hide()
        }
    }

    private func positionPanel() {
        panel.appearance = ThemeStore.shared.current.nsAppearance
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let vf = screen.visibleFrame
        let full = Self.barHeight + Self.widgetsHeight + Self.listHeight
        let top = vf.maxY - max(40, (vf.height - full) * 0.28)
        let h = preferredHeight
        panel.setFrame(NSRect(x: vf.midX - Self.width / 2, y: top - h, width: Self.width, height: h), display: true)
    }

    /// Keeps the top edge fixed while the content height changes.
    func updatePanelHeight() {
        guard let panel else { return }
        let h = preferredHeight
        guard abs(panel.frame.height - h) > 0.5 else { return }
        var f = panel.frame
        f.origin.y = f.maxY - h
        f.size.height = h
        panel.setFrame(f, display: true)
    }

    func resetToRoot() {
        stack.removeAll()
        actionPanelOpen = false
        confirmRequest = nil
        focus = .list
        if query.isEmpty { rootSearch() } else { query = "" }
        selection = 0
        updatePanelHeight()
    }

    /// Called by actions that should leave the launcher open (volume, pushes…).
    func stayOpen() { keepOpenRequested = true }

    // MARK: - Context

    func reloadContext() {
        aliases = store.aliases()
        usage = store.allUsage()
        favoriteIDs = store.favorites()
        commandItems = builtInCommands()
        appItems = apps.items()
        quicklinks = store.quicklinks()
        ScriptCommands.shared.rescanIfStale(settings)
        extraItems = (QuicklinksProvider.items(quicklinks, controller: self) + ScriptCommands.shared.items(controller: self)
            + AICommandsProvider.items(controller: self)).filter { FeatureFlags.shared.allows(itemID: $0.id) }
    }

    /// Built-in and window commands, minus the features that are switched off.
    private func builtInCommands() -> [SearchItem] {
        (CommandsProvider.items(controller: self) + WindowCommandsProvider.items())
            .filter { FeatureFlags.shared.allows(itemID: $0.id) }
    }

    func lookup(_ id: String) -> SearchItem? {
        if id.hasPrefix("app:") {
            if appItems.isEmpty { appItems = apps.items() }
            return appItems.first { $0.id == id }
        }
        if id.hasPrefix("cmd:") {
            if commandItems.isEmpty { commandItems = builtInCommands() }
            return commandItems.first { $0.id == id }
        }
        if id.hasPrefix("ql:") || id.hasPrefix("script:") {
            if extraItems.isEmpty { reloadContext() }
            return extraItems.first { $0.id == id }
        }
        if id.hasPrefix("file:") {
            let path = String(id.dropFirst(5))
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return nil }
            return FileSearch.fileItem(path: path, isFolder: isDir.boolValue)
        }
        return nil
    }

    // MARK: - Search

    func queryChanged() {
        if case .widgets = focus { focus = .list }
        actionPanelOpen = false
        if let page = currentPage {
            if case .list(let search) = page.kind { runPageSearch(search) }
            else if case .input(let hint, _) = page.kind { sections = [inputHintSection(hint)] }
        } else {
            rootSearch()
        }
        updatePanelHeight()
    }

    func rootSearch() {
        generation += 1
        let gen = generation
        fileWork?.cancel()
        isSearchingFiles = false
        let start = CACurrentMediaTime()
        let q = query.trimmingCharacters(in: .whitespaces)
        files.respectIgnoreFiles = settings.respectIgnoreFiles
        if appItems.isEmpty { appItems = apps.items() }
        if commandItems.isEmpty { commandItems = builtInCommands() }

        guard !q.isEmpty else {
            sections = emptyStateSections()
            selection = 0
            lastSearchMs = (CACurrentMediaTime() - start) * 1000
            return
        }

        var out: [SearchSection] = []
        if FeatureFlags.shared.isOn(.calculator), let answer = Calculator.evaluate(q) {
            out.append(SearchSection(title: "Calculator", items: [calculatorItem(q, answer)]))
        }
        let inline = FeatureFlags.shared.isOn(.quicklinks) ? QuicklinksProvider.inlineMatches(q, links: quicklinks, aliases: aliases) : []
        let ranked = inline + Ranker.rank(appItems + commandItems + extraItems, query: q, context: Ranker.Context(aliases: aliases, usage: usage))
        if !ranked.isEmpty { out.append(SearchSection(title: "Results", items: Array(ranked.prefix(14)))) }
        out.append(fallbackSection(q, skip: Set(inline.map(\.id))))
        sections = out
        selection = 0
        lastSearchMs = (CACurrentMediaTime() - start) * 1000

        guard settings.filesInRoot, q.count >= 2, Calculator.evaluate(q) == nil || !q.contains(where: \.isNumber) else { return }
        let scopes = settings.searchScopes
        guard !scopes.isEmpty else { return }
        isSearchingFiles = true
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let t = CACurrentMediaTime()
            let hits = self.files.search(q, scopes: scopes, limit: 6, substring: false)
            let ms = (CACurrentMediaTime() - t) * 1000
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard gen == self.generation, self.currentPage == nil else { return }
                    self.isSearchingFiles = false
                    self.lastFileSearchMs = ms
                    guard !hits.isEmpty else { return }
                    let selectedID = self.selectedItem?.id
                    var s = self.sections
                    let fileSection = SearchSection(title: "Files", items: hits.map(FileSearch.item(for:)))
                    if let fb = s.firstIndex(where: { $0.title.hasPrefix("Use") }) { s.insert(fileSection, at: fb) } else { s.append(fileSection) }
                    self.sections = s
                    // Keep what the user picked, but don't leave the highlight on a fallback
                    // ("Search Google") when real file matches just arrived.
                    if let selectedID, !selectedID.hasPrefix("fallback:"), let i = self.flatItems.firstIndex(where: { $0.id == selectedID }) {
                        self.selection = i
                    } else if let i = self.flatItems.firstIndex(where: { $0.id.hasPrefix("file:") }) {
                        self.selection = i
                    }
                }
            }
        }
        fileWork = work
        fileQueue.asyncAfter(deadline: .now() + 0.09, execute: work)
    }

    private func runPageSearch(_ search: @escaping (String) async -> [SearchSection]) {
        generation += 1
        let gen = generation
        let q = query
        Task { @MainActor in
            let result = await search(q)
            guard gen == self.generation else { return }
            self.sections = result
            self.selection = min(self.selection, max(0, self.flatItems.count - 1))
            if q != self.lastPageQuery { self.selection = 0 }
            self.lastPageQuery = q
        }
    }
    var lastPageQuery = ""

    func emptyStateSections() -> [SearchSection] {
        var out: [SearchSection] = []
        let favorites = favoriteIDs.compactMap(lookup)
        if !favorites.isEmpty { out.append(SearchSection(title: "Favorites", items: favorites)) }
        let favSet = Set(favoriteIDs)
        var suggestions = Ranker.suggestions((appItems + commandItems + extraItems).filter { !favSet.contains($0.id) }, usage: usage, limit: 6)
        if suggestions.count < 4 {
            let defaults = ["cmd:search-files", "cmd:manage-widgets", "cmd:calc-history", "cmd:launcher-settings"]
            for id in defaults where !suggestions.contains(where: { $0.id == id }) && !favSet.contains(id) {
                if let item = lookup(id) { suggestions.append(item) }
            }
        }
        out.append(SearchSection(title: "Suggestions", items: suggestions))
        let events = CalendarService.shared.todayItems()
        if !events.isEmpty { out.append(SearchSection(title: "Today", items: events)) }
        return out
    }

    private func calculatorItem(_ q: String, _ a: Calculator.Answer) -> SearchItem {
        SearchItem(id: "calc:" + q, title: a.output, subtitle: a.detail, icon: .symbol("function", .orange), kind: .calculator,
                   actions: [
                    LauncherAction("Copy Answer", symbol: "doc.on.doc") { c in
                        c.store.addCalc(input: q, output: a.output)
                        c.copyToClipboard(a.copyValue, label: a.copyValue)
                    },
                    LauncherAction("Paste Answer", symbol: "doc.on.clipboard", shortcut: .cmdReturn) { c in
                        c.store.addCalc(input: q, output: a.output)
                        c.paste(a.copyValue)
                    },
                    LauncherAction("Copy Question and Answer", symbol: "text.append", shortcut: .cmdShift("c")) { c in
                        c.copyToClipboard("\(q) = \(a.output)", label: "Calculation")
                    },
                   ],
                   calculation: (q, a.output, a.detail))
    }

    private func fallbackSection(_ q: String, skip: Set<String> = []) -> SearchSection {
        let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
        func web(_ id: String, _ title: String, _ icon: ItemIcon, _ url: String) -> SearchItem {
            SearchItem(id: "fallback:" + id, title: title, subtitle: "", icon: icon, kind: .fallback,
                       actions: [LauncherAction("Open", symbol: "safari") { _ in if let u = URL(string: url) { NSWorkspace.shared.open(u) } }])
        }
        return SearchSection(title: "Use “\(q)” with…", items: [
            SearchItem(id: "fallback:ai", title: "Ask AI", subtitle: settings.aiTabToAsk ? "Tab" : "", icon: .symbol("sparkles", .purple), kind: .fallback,
                       actions: [LauncherAction("Ask AI", symbol: "sparkles") { c in c.askAI(q) }]),
            web("google", "Search Google", .site("www.google.com", else: .browser(else: .symbol("magnifyingglass", .blue))), "https://www.google.com/search?q=\(encoded)"),
            SearchItem(id: "fallback:files", title: "Search Files", icon: .app("com.apple.finder", else: .symbol("doc.text.magnifyingglass", .blue)), kind: .fallback,
                       actions: [LauncherAction("Search Files", symbol: "doc.text.magnifyingglass") { c in c.openFileSearch(query: q) }]),
            web("dictionary", "Look Up in Dictionary", .app("com.apple.Dictionary", else: .symbol("character.book.closed", .brown)), "dict://\(encoded)"),
            web("maps", "Search Maps", .app("com.apple.Maps", else: .symbol("map", .green)), "maps://?q=\(encoded)"),
            web("youtube", "Search YouTube", .site("www.youtube.com", else: .symbol("play.rectangle.fill", .red)), "https://www.youtube.com/results?search_query=\(encoded)"),
        ] + quicklinks.filter { $0.arguments.count == 1 && !skip.contains("ql:\($0.id)") }.map { QuicklinksProvider.item(for: $0, argumentText: q) })
            .filtered { FeatureFlags.shared.allows(itemID: $0.id) }
    }

    private func inputHintSection(_ hint: String) -> SearchSection {
        let text = query.trimmingCharacters(in: .whitespaces)
        return SearchSection(title: "", items: [
            SearchItem(id: "input-hint", title: text.isEmpty ? hint : "Press ↵ to save “\(text)”", subtitle: text.isEmpty ? "" : hint,
                       icon: .symbol("return", .gray), kind: .info,
                       actions: [LauncherAction("Save", symbol: "checkmark") { c in c.submitInput() }])
        ])
    }

    // MARK: - Selection

    var flatItems: [SearchItem] { sections.flatMap(\.items) }
    var selectedItem: SearchItem? { flatItems[safe: selection] }

    func moveSelection(_ delta: Int) {
        let count = flatItems.count
        guard count > 0 else { return }
        selection = (selection + delta + count) % count
    }

    // MARK: - Running actions

    /// The selected item's actions plus favorites / alias / hotkey extras.
    /// The ⌘K panel for the selected row; right-clicking a row opens it too.
    func openActionPanel() {
        guard !panelActions.isEmpty else { return }
        actionFilter = ""
        actionSelection = 0
        actionPanelOpen = true
    }

    func actions(for item: SearchItem) -> [LauncherAction] {
        var list = item.actions
        guard item.isPinnable else { return list }
        let isFav = favoriteIDs.contains(item.id)
        list.append(LauncherAction(isFav ? "Remove from Favorites" : "Add to Favorites", symbol: isFav ? "star.slash" : "star",
                                   shortcut: .cmdShift("f")) { c in
            c.store.setFavorite(!isFav, id: item.id)
            c.reloadContext()
            c.stayOpen()
            c.showToast(isFav ? "Removed from Favorites" : "Added to Favorites")
            if c.query.isEmpty { c.rootSearch() }
        })
        if isFav {
            list.append(LauncherAction("Move Up in Favorites", symbol: "arrow.up", shortcut: KeyShortcut(key: .up, modifiers: [.command, .option])) { c in
                c.store.moveFavorite(item.id, by: -1); c.reloadContext(); c.stayOpen(); c.rootSearch(); c.selectItem(id: item.id)
            })
            list.append(LauncherAction("Move Down in Favorites", symbol: "arrow.down", shortcut: KeyShortcut(key: .down, modifiers: [.command, .option])) { c in
                c.store.moveFavorite(item.id, by: 1); c.reloadContext(); c.stayOpen(); c.rootSearch(); c.selectItem(id: item.id)
            })
        }
        let alias = aliases[item.id]
        list.append(LauncherAction(alias == nil ? "Add Alias…" : "Change Alias (\(alias!))…", symbol: "textformat.abc") { c in
            c.push(LauncherPage(title: "Alias for \(item.title)", placeholder: "Type an alias, e.g. \(String(item.title.lowercased().prefix(2)))",
                                icon: item.icon,
                                kind: .input(hint: "Typing the alias in the launcher puts \(item.title) first. Leave empty to remove it.") { text in
                c.store.setAlias(text, for: item.id)
                c.reloadContext()
                return text.isEmpty ? "Alias removed" : "Alias “\(text.lowercased())” saved"
            }, initialQuery: alias ?? ""))
        })
        let hotkey = store.hotkeys().first { $0.id == item.id }
        list.append(LauncherAction(hotkey == nil ? "Record Hotkey…" : "Change Hotkey (\(hotkey!.display))…", symbol: "keyboard") { c in
            c.push(LauncherPage(title: "Hotkey for \(item.title)", placeholder: "Press a key combination…", icon: item.icon,
                                kind: .recordHotkey(itemID: item.id, itemTitle: item.title)))
        })
        if usage[item.id] != nil {
            list.append(LauncherAction("Reset Ranking", symbol: "arrow.counterclockwise") { c in
                c.store.resetUsage(item.id); c.reloadContext(); c.stayOpen(); c.showToast("Ranking reset")
            })
        }
        return list
    }

    func perform(_ action: LauncherAction, on item: SearchItem?) {
        keepOpenRequested = false
        actionPanelOpen = false
        if let item, item.kind != .info, item.kind != .calculator, !item.id.hasPrefix("widget-manage:") {
            store.recordUse(item.id)
            usage = store.allUsage()
        }
        action.run(self)
        if !keepOpenRequested, confirmRequest == nil {
            resetOnNextShow = true
            hide()
        }
    }

    func runPrimary() {
        if case .widgets(let i) = focus, let w = widgets.active[safe: i] {
            keepOpenRequested = false
            w.primary(self)
            if !keepOpenRequested, confirmRequest == nil { resetOnNextShow = true; hide() }
            return
        }
        if let page = currentPage, case .input = page.kind { submitInput(); return }
        guard let item = selectedItem, let action = item.actions.first else { return }
        perform(action, on: item)
    }

    /// Runs an item's primary action without showing the launcher (per-item hotkeys).
    func runItem(id: String) {
        reloadContext()
        guard let item = lookup(id), let action = item.actions.first else { return }
        let wasVisible = isVisible
        keepOpenRequested = false
        store.recordUse(id)
        action.run(self)
        if !wasVisible, keepOpenRequested || confirmRequest != nil { show() }
    }

    func selectItem(id: String) {
        if let i = flatItems.firstIndex(where: { $0.id == id }) { selection = i }
    }

    // MARK: - Pages

    func push(_ page: LauncherPage) {
        stayOpen()
        var p = page
        p.savedQuery = query
        p.savedSelection = selection
        stack.append(p)
        actionPanelOpen = false
        focus = .list
        selection = 0
        lastPageQuery = "\u{1}"
        if query == page.initialQuery { queryChanged() } else { query = page.initialQuery }
        updatePanelHeight()
        DispatchQueue.main.async { self.searchField?.currentEditor()?.selectAll(nil) }
    }

    func pop() {
        guard let page = stack.popLast() else { return }
        actionPanelOpen = false
        focus = .list
        if query == page.savedQuery { queryChanged() } else { query = page.savedQuery }
        selection = min(page.savedSelection, max(0, flatItems.count - 1))
        updatePanelHeight()
    }

    func submitInput() {
        guard let page = currentPage, case .input(_, let submit) = page.kind else { return }
        let message = submit(query.trimmingCharacters(in: .whitespaces))
        pop()
        if let message { showToast(message) }
    }

    func openFileSearch(query initial: String = "") {
        let settings = self.settings
        let files = self.files
        files.respectIgnoreFiles = settings.respectIgnoreFiles
        push(LauncherPage(title: "Search Files", placeholder: "Search files and folders by name or contents…",
                          icon: .symbol("doc.text.magnifyingglass", .blue), kind: .list({ q in
            let trimmed = q.trimmingCharacters(in: .whitespaces)
            let scopes = await MainActor.run { settings.searchScopes }
            guard trimmed.count >= 2 else {
                let recentScopes = Sandbox.isActive ? scopes : [Sandbox.home]
                if recentScopes.isEmpty { return [FolderAccess.promptSection()] }
                let recent = await Task.detached { RecentFiles.recent(limit: 20, scopes: recentScopes) }.value
                return [SearchSection(title: "Recent Files", items: recent.map { FileSearch.fileItem(path: $0.path, isFolder: $0.isFolder) })]
            }
            if scopes.isEmpty { return [FolderAccess.promptSection()] }
            try? await Task.sleep(nanoseconds: 80_000_000)
            let (byName, byContents) = await Task.detached { () -> ([FileSearch.Hit], [FileSearch.Hit]) in
                let names = files.search(trimmed, scopes: scopes, limit: 40)
                let nameSet = Set(names.map(\.path))
                let contents = trimmed.count >= 3 ? files.search(trimmed, scopes: scopes, limit: 30, contents: true).filter { !nameSet.contains($0.path) } : []
                return (names, contents)
            }.value
            var out: [SearchSection] = []
            if !byName.isEmpty { out.append(SearchSection(title: "Names", items: byName.map(FileSearch.item(for:)))) }
            if !byContents.isEmpty { out.append(SearchSection(title: "Contents", items: byContents.map(FileSearch.item(for:)))) }
            if out.isEmpty { out.append(SearchSection(title: "", items: [SearchItem(id: "nofiles", title: "No files found", icon: .symbol("questionmark.folder", .gray), kind: .info, actions: [])])) }
            return out
        }), initialQuery: initial))
    }

    func browseFolder(_ path: String, select: String? = nil) {
        let name = FileManager.default.displayName(atPath: path)
        push(LauncherPage(title: name, placeholder: "Search \(name)…", icon: .file(path), kind: .list({ q in
            let entries = await Task.detached { () -> [(String, Bool, Date)] in
                let url = URL(fileURLWithPath: path)
                let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .isPackageKey]
                let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
                return items.map { u in
                    let v = try? u.resourceValues(forKeys: Set(keys))
                    return (u.path, (v?.isDirectory ?? false) && !(v?.isPackage ?? false), v?.contentModificationDate ?? .distantPast)
                }
            }.value
            var items = entries.sorted { $0.2 > $1.2 }.map { FileSearch.fileItem(path: $0.0, isFolder: $0.1) }
            if !q.isEmpty { items = Ranker.rank(items, query: q, context: Ranker.Context()) }
            if items.isEmpty { return [SearchSection(title: "", items: [SearchItem(id: "empty", title: q.isEmpty ? "Empty folder" : "No matches", icon: .symbol("folder", .gray), kind: .info, actions: [])])] }
            return [SearchSection(title: path.replacingOccurrences(of: Sandbox.home, with: "~"), items: items)]
        })))
        if let select {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.selectItem(id: "file:" + select) }
        }
    }

    func openCalculatorHistory() {
        let store = self.store
        push(LauncherPage(title: "Calculator History", placeholder: "Search past calculations…", icon: .symbol("function", .orange), kind: .list({ q in
            let df = RelativeDateTimeFormatter()
            var items = store.calcHistory().map { h in
                SearchItem(id: "calchist:\(h.input)", title: h.input + " = " + h.output, subtitle: df.localizedString(for: h.date, relativeTo: Date()),
                           icon: .symbol("function", .orange), kind: .info,
                           actions: [
                            LauncherAction("Copy Answer", symbol: "doc.on.doc") { c in c.copyToClipboard(h.output, label: h.output) },
                            LauncherAction("Edit in Launcher", symbol: "pencil", shortcut: .cmdReturn) { c in c.resetToRoot(); c.query = h.input; c.stayOpen() },
                           ])
            }
            if !q.isEmpty { items = Ranker.rank(items, query: q, context: Ranker.Context()) }
            if items.isEmpty { items = [SearchItem(id: "none", title: "No calculations yet", subtitle: "Type a sum in the launcher and press ↵ to copy it", icon: .symbol("function", .gray), kind: .info, actions: [])] }
            else {
                items.append(SearchItem(id: "clear", title: "Clear History", icon: .symbol("trash", .red), kind: .info, actions: [
                    LauncherAction("Clear History", symbol: "trash", style: .destructive) { c in
                        c.confirm(title: "Clear calculator history?", message: "This can't be undone.", button: "Clear") { store.clearCalcHistory(); c.pop() }
                    }]))
            }
            return [SearchSection(title: "", items: items)]
        })))
    }

    func openManageWidgets() {
        push(LauncherPage(title: "Manage Widgets", placeholder: "Search widgets…", icon: .symbol("square.grid.2x2", .purple),
                          kind: .list({ [weak self] q in self?.manageWidgetsSections(q) ?? [] }), showsWidgets: true))
    }

    func manageWidgetsSections(_ q: String) -> [SearchSection] {
        let host = widgets
        func refresh(_ c: LauncherController, select id: String) {
            c.stayOpen()
            c.queryChanged()
            c.updatePanelHeight()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { c.selectItem(id: "widget-manage:" + id) }
        }
        var active = host.active.enumerated().map { (i, w) -> SearchItem in
            let span = host.layout.spans[i]
            return SearchItem(id: "widget-manage:" + w.id, title: w.title, subtitle: "Width \(span) of 12",
                              icon: .symbol(w.symbol, .purple), kind: .widget, accessory: "In Row",
                              actions: [
                                LauncherAction("Remove from Row", symbol: "minus.circle", shortcut: .cmdDelete) { c in host.remove(w.id); refresh(c, select: w.id) },
                                LauncherAction("Make Wider", symbol: "arrow.left.and.right", shortcut: .cmd("=")) { c in
                                    if !host.resize(at: i, grow: true) { c.showToast("Already as wide as it can be") }; refresh(c, select: w.id)
                                },
                                LauncherAction("Make Narrower", symbol: "arrow.right.and.line.vertical.and.arrow.left", shortcut: .cmd("-")) { c in
                                    if !host.resize(at: i, grow: false) { c.showToast("Already as narrow as it can be") }; refresh(c, select: w.id)
                                },
                                LauncherAction("Move Left", symbol: "arrow.left", shortcut: KeyShortcut(key: .left, modifiers: [.command, .option])) { c in host.move(at: i, by: -1); refresh(c, select: w.id) },
                                LauncherAction("Move Right", symbol: "arrow.right", shortcut: KeyShortcut(key: .right, modifiers: [.command, .option])) { c in host.move(at: i, by: 1); refresh(c, select: w.id) },
                              ])
        }
        var available = host.inactive.map { w in
            SearchItem(id: "widget-manage:" + w.id, title: w.title, subtitle: host.layout.isFull ? "The row is full: remove one first" : "",
                       icon: .symbol(w.symbol, .gray), kind: .widget, accessory: "Add",
                       actions: [LauncherAction("Add to Row", symbol: "plus.circle") { c in
                        if !host.add(w.id) { c.showToast("The row holds 4 widgets: remove one first") }
                        refresh(c, select: w.id)
                       }])
        }
        if !q.isEmpty {
            active = Ranker.rank(active, query: q, context: Ranker.Context())
            available = Ranker.rank(available, query: q, context: Ranker.Context())
        }
        var out: [SearchSection] = []
        if !active.isEmpty { out.append(SearchSection(title: "In the Row (\(active.count) of 4)", items: active)) }
        if !available.isEmpty { out.append(SearchSection(title: "Available", items: available)) }
        return out
    }

    // MARK: - Helpers for actions

    func copyToClipboard(_ text: String, label: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        HUD.shared.success("Copied to Clipboard", detail: label.count > 60 ? String(label.prefix(60)) + "…" : label)
    }

    /// Hides the launcher and pastes into the app underneath.
    func paste(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        hide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            let src = CGEventSource(stateID: .combinedSessionState)
            let down = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true)
            let up = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
            down?.flags = .maskCommand
            up?.flags = .maskCommand
            down?.post(tap: .cgAnnotatedSessionEventTap)
            up?.post(tap: .cgAnnotatedSessionEventTap)
        }
    }

    func showToast(_ text: String) {
        HUD.shared.success(text)
    }

    func confirm(title: String, message: String, button: String, run: @escaping () -> Void) {
        stayOpen()
        if !isVisible { show() }
        confirmRequest = ConfirmRequest(title: title, message: message, button: button, run: run)
    }

    func quickLook(_ path: String) {
        stayOpen()
        quickLookPath = path
        let ql = QLPreviewPanel.shared()!
        if ql.isVisible { ql.orderOut(nil); return }
        ql.dataSource = self
        ql.reloadData()
        ql.makeKeyAndOrderFront(nil)
    }

    // MARK: - Keyboard

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, event.window === self.panel else { return event }
            return self.handleKey(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// Returns true when the key was handled (and should not reach the search field).
    func handleKey(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        let code = e.keyCode
        let isReturn = code == 36 || code == 76
        let isEsc = code == 53

        // Confirmation sheet.
        if let req = confirmRequest {
            if isReturn { confirmRequest = nil; req.run(); resetOnNextShow = true; hide() }
            else if isEsc { confirmRequest = nil }
            return true
        }

        // Recording a hotkey.
        if let page = currentPage, case .recordHotkey(let itemID, let itemTitle) = page.kind {
            if isEsc && mods.isEmpty { pop(); return true }
            if code == 51 && mods.isEmpty {
                store.setHotkey(nil, for: itemID)
                NotificationCenter.default.post(name: .launcherHotkeysChanged, object: nil)
                pop(); showToast("Hotkey removed"); return true
            }
            let isFunctionKey = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80].contains(Int(code))
            guard !mods.subtracting(.shift).isEmpty || isFunctionKey else { NSSound.beep(); return true }
            let display = LauncherSettings.display(keyCode: code, characters: e.charactersIgnoringModifiers, modifiers: mods)
            store.setHotkey(LauncherStore.StoredHotkey(id: itemID, keyCode: UInt32(code), modifiers: mods.rawValue, display: display), for: itemID)
            NotificationCenter.default.post(name: .launcherHotkeysChanged, object: nil)
            pop()
            showToast("\(display) opens \(itemTitle)")
            return true
        }

        // Action panel.
        if actionPanelOpen {
            let list = filteredActions
            if isEsc || (code == 40 && mods == .command) { actionPanelOpen = false; return true }
            if code == 126 { actionSelection = max(0, actionSelection - 1); return true }
            if code == 125 { actionSelection = min(list.count - 1, actionSelection + 1); return true }
            if isReturn, let a = list[safe: actionSelection] { runActionFromPanel(a); return true }
            if code == 51 { if !actionFilter.isEmpty { actionFilter.removeLast(); actionSelection = 0 }; return true }
            if let a = list.first(where: { $0.shortcut?.matches(e) == true }) { runActionFromPanel(a); return true }
            if mods.subtracting(.shift).isEmpty, let chars = e.characters, !chars.isEmpty, chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                actionFilter += chars
                actionSelection = 0
                return true
            }
            return true
        }

        // Tab sends the root query to Quick AI.
        if code == 48 && mods.isEmpty && currentPage == nil && settings.aiTabToAsk && FeatureFlags.shared.isOn(.ai),
           !query.trimmingCharacters(in: .whitespaces).isEmpty {
            askAI(query)
            return true
        }

        // ⌘K opens actions for the selected row or card.
        if code == 40 && mods == .command {
            openActionPanel()
            return true
        }

        if isEsc {
            if case .widgets = focus { focus = .list; return true }
            if currentPage != nil { pop() }
            else if !query.isEmpty { query = "" }
            else { hide() }
            return true
        }

        // Widget row focus.
        if case .widgets(let i) = focus {
            let count = widgets.active.count
            switch code {
            case 123 where mods == [.command, .option]: widgets.move(at: i, by: -1); focus = .widgets(max(0, i - 1)); return true
            case 124 where mods == [.command, .option]: widgets.move(at: i, by: 1); focus = .widgets(min(count - 1, i + 1)); return true
            case 123: focus = .widgets(max(0, i - 1)); return true
            case 124: focus = .widgets(min(count - 1, i + 1)); return true
            case 125: focus = .list; return true
            case 126: return true
            case 24 where mods.contains(.command), 69 where mods.contains(.command): // ⌘= / ⌘+
                if !widgets.resize(at: i, grow: true) { NSSound.beep() }; return true
            case 27 where mods.contains(.command), 78 where mods.contains(.command): // ⌘-
                if !widgets.resize(at: i, grow: false) { NSSound.beep() }; return true
            case 49 where mods.isEmpty:
                if let w = widgets.active[safe: i], w.space(self) { return true }
                return true
            case 43 where mods == [.command, .shift]:   // ⇧⌘, — configure
                hooks.openSettings("launcher"); hide(); return true
            default: break
            }
            if isReturn { runPrimary(); return true }
            if mods == .command, let n = Int(e.charactersIgnoringModifiers ?? ""), (1...9).contains(n), let w = widgets.active[safe: i] {
                keepOpenRequested = false
                if w.activateItem(n - 1, self), !keepOpenRequested { resetOnNextShow = true; hide() }
                return true
            }
            if let w = widgets.active[safe: i], let a = w.actions(self).first(where: { $0.shortcut?.matches(e) == true }) {
                runWidgetAction(a)
                return true
            }
            // Typing goes back to the search field.
            focus = .list
            return false
        }

        // ⌘P cycles the page's dropdown.
        if code == 35 && mods == .command, let p = currentPage, !p.filters.isEmpty { setPageFilter(p.filterIndex + 1); return true }
        if code == 35 && mods == [.command, .shift], let p = currentPage, !p.filters.isEmpty { setPageFilter(p.filterIndex - 1); return true }

        // Grid pages: arrows move in two dimensions.
        if let cols = gridColumns, mods.isEmpty {
            let n = flatItems.count
            switch code {
            case 123: if selection > 0 { selection -= 1 }; return true
            case 124: if selection < n - 1 { selection += 1 }; return true
            case 126: if selection - cols >= 0 { selection -= cols }; return true
            case 125: selection = min(n - 1, selection + cols); return true
            default: break
            }
        }

        // List focus.
        switch code {
        case 126 where mods.isEmpty || mods == .control:
            if selection == 0, showsWidgetRow, currentPage == nil {
                focus = .widgets(0)
            } else { moveSelection(-1) }
            return true
        case 125 where mods.isEmpty || mods == .control:
            moveSelection(1); return true
        case 126 where mods == .command: selection = 0; return true
        case 125 where mods == .command: selection = max(0, flatItems.count - 1); return true
        default: break
        }
        if code == 35 && mods == .control { moveSelection(-1); return true }   // ⌃P
        if code == 45 && mods == .control { moveSelection(1); return true }    // ⌃N
        if isReturn && mods.isEmpty { runPrimary(); return true }
        if let item = selectedItem {
            if let a = actions(for: item).dropFirst().first(where: { $0.shortcut?.matches(e) == true }) {
                perform(a, on: item)
                return true
            }
            // ⌘↵ is the second action even when it has no explicit shortcut.
            if isReturn && mods == .command, let second = item.actions[safe: 1] { perform(second, on: item); return true }
        }
        // ⌘, opens settings.
        if code == 43 && mods == .command { hooks.openSettings("launcher"); hide(); return true }
        // Tab on root with nothing to browse: ignore so focus doesn't leave the field.
        if code == 48 { return true }
        return false
    }

    var panelActions: [LauncherAction] {
        if case .widgets(let i) = focus, let w = widgets.active[safe: i] {
            return [LauncherAction(w.primaryTitle, symbol: "return") { c in c.runPrimary() }] + w.actions(self)
        }
        guard let item = selectedItem else { return [] }
        return actions(for: item)
    }

    var filteredActions: [LauncherAction] {
        let all = panelActions
        guard !actionFilter.isEmpty else { return all }
        return all.filter { FuzzyMatcher.match(actionFilter, in: $0.title) != nil }
    }

    var panelTitle: String {
        if case .widgets(let i) = focus, let w = widgets.active[safe: i] { return w.title }
        return selectedItem?.title ?? ""
    }

    func runActionFromPanel(_ a: LauncherAction) {
        actionPanelOpen = false
        if case .widgets = focus { runWidgetAction(a); return }
        perform(a, on: selectedItem)
    }

    private func runWidgetAction(_ a: LauncherAction) {
        keepOpenRequested = false
        a.run(self)
        if !keepOpenRequested, confirmRequest == nil { resetOnNextShow = true; hide() }
    }

    // MARK: - Diagnostics

    func diagnostics() -> [String: Any] {
        [
            "visible": isVisible,
            "query": query,
            "page": currentPage?.title ?? "root",
            "filter": pageFilter,
            "focus": { if case .widgets(let i) = focus { return "widget:\(i)" } else { return "list" } }(),
            "selection": selection,
            "selectedID": selectedItem?.id ?? "",
            "actionPanelOpen": actionPanelOpen,
            "actions": panelActions.map { [$0.title, $0.shortcut?.display ?? ""] },
            "confirm": confirmRequest?.title ?? "",
            "sections": sections.map { s in ["title": s.title, "items": s.items.map { ["id": $0.id, "title": $0.title, "subtitle": $0.subtitle] }] as [String: Any] },
            "widgets": widgets.active.enumerated().map { (i, w) in ["id": w.id, "span": widgets.layout.spans[i], "summary": w.summary] as [String: Any] },
            "height": preferredHeight,
            "lastOpenMs": lastOpenMs,
            "lastSearchMs": lastSearchMs,
            "lastFileSearchMs": lastFileSearchMs,
            "appCount": apps.apps.count,
            "currencyDate": CurrencyService.shared.rates?.date ?? "",
            "hotkey": Shortcuts.shared.display("launcher.open"),
            "hotkeyMessage": hotkeyMessage ?? "",
            "clipboardCount": store.clipCount(),
            "clipboardRunning": ClipboardHistory.shared.isRunning,
            "snippetCount": store.snippets().count,
            "snippetExpansion": SnippetExpander.shared.isActive,
            "keyboardHub": KeyboardHub.shared.isRunning,
            "quicklinkCount": quicklinks.count,
            "scriptCount": ScriptCommands.shared.commands.count,
            "layout": { switch currentPage?.layout ?? .list { case .list: return "list"; case .preview: return "preview"; case .grid(let n): return "grid\(n)"; case .answer: return "answer" } }(),
            "ai": ["question": QuickAI.shared.question, "answer": String(QuickAI.shared.answer.prefix(400)), "running": QuickAI.shared.running,
                   "error": QuickAI.shared.error ?? "", "model": QuickAI.shared.model.key, "hasKey": AIKeychain.apiKey != nil,
                   "selectionAtOpen": selectionAtOpen ?? ""],
            "preview": selectedItem?.preview.map { p -> [String: Any] in
                var body = ""
                switch p.body {
                case .text(let t, _): body = String(t.prefix(200))
                case .image(let path): body = "image:" + path
                case .file(let path): body = "file:" + path
                case .color(_, let l): body = "color:" + l
                case .none: body = ""
                }
                return ["body": body, "meta": p.metadata.map { "\($0.0): \($0.1)" }]
            } ?? [:],
            "itemActions": selectedItem.map { actions(for: $0).map(\.title) } ?? [],
        ]
    }

    /// Simulated keys for automated checks: up, down, left, right, enter, esc, cmdk, tab.
    func simulate(key: String) {
        let map: [String: (UInt16, NSEvent.ModifierFlags, String)] = [
            "up": (126, [], ""), "down": (125, [], ""), "left": (123, [], ""), "right": (124, [], ""),
            "enter": (36, [], "\r"), "esc": (53, [], "\u{1b}"), "cmdk": (40, .command, "k"), "tab": (48, [], "\t"),
            "cmdplus": (24, .command, "="), "cmdminus": (27, .command, "-"), "space": (49, [], " "),
            "cmdp": (35, .command, "p"), "cmdenter": (36, .command, "\r"), "optenter": (36, .option, "\r"),
            "shiftenter": (36, .shift, "\r"), "cmdshiftp": (35, [.command, .shift], "p"),
        ]
        guard let (code, mods, chars) = map[key],
              let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: panel?.windowNumber ?? 0,
                                       context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
        _ = handleKey(e)
    }
}

extension LauncherController: QLPreviewPanelDataSource {
    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated { quickLookPath.map { URL(fileURLWithPath: $0) as NSURL } }
    }
}

extension Notification.Name {
    static let launcherHotkeysChanged = Notification.Name("toolbelt.launcher.hotkeysChanged")
}

/// Recently used files from Spotlight (for the empty Search Files page).
enum RecentFiles {
    static func recent(limit: Int, scopes: [String] = [Sandbox.home]) -> [FileSearch.Hit] {
        let q = "kMDItemLastUsedDate >= $time.today(-14) && kMDItemContentTypeTree != \"com.apple.application-bundle\""
        guard let mdq = MDQueryCreate(kCFAllocatorDefault, q as CFString, [kMDItemPath, kMDItemLastUsedDate] as CFArray, nil) else { return [] }
        MDQuerySetSearchScope(mdq, scopes as CFArray, 0)
        MDQuerySetMaxCount(mdq, 300)
        guard MDQueryExecute(mdq, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        let fs = FileSearch()
        var out: [FileSearch.Hit] = []
        for i in 0..<MDQueryGetResultCount(mdq) {
            guard let raw = MDQueryGetResultAtIndex(mdq, i) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String, !fs.isExcluded(path, home: Sandbox.home) else { continue }
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            out.append(FileSearch.Hit(path: path, name: (path as NSString).lastPathComponent, isFolder: isDir.boolValue,
                                      lastUsed: MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date))
        }
        return Array(out.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }.prefix(limit))
    }
}


extension SearchSection {
    func filtered(_ keep: (SearchItem) -> Bool) -> SearchSection {
        var copy = self
        copy.items = items.filter(keep)
        return copy
    }
}
