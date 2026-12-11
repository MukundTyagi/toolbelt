import AppKit
import SwiftUI
import Combine
import Carbon.HIToolbox

@main
struct ToolbeltApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // Toolbelt is a menu-bar agent (LSUIElement); its settings window is
        // an AppKit window managed by SettingsWindowController.
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var host: ModuleHost!
    private var menuBar: MenuBarModule!
    private var fileWheel: FileWheelModule!
    private var launcher: LauncherModule!
    private var finderTools: FinderToolsModule!
    private var keepAwake: KeepAwakeModule!
    private var settings: SettingsWindowController!
    /// Shown only when the menu bar module is off, so Toolbelt is still reachable.
    private var fallbackItem: NSStatusItem?

    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.isRunningTests else { return }
        #if APP_STORE
        _ = FolderAccess.shared          // reopen the folders the user granted
        UbiquityContainer.shared.resolve()
        #endif
        DispatchQueue.global(qos: .utility).async {
            InPlace.purge()
            StagingRegistry.sweep()
        }
        // A menu-bar app can run for weeks: keep clearing old Undo backups.
        Timer.scheduledTimer(withTimeInterval: 3 * 3600, repeats: true) { _ in
            DispatchQueue.global(qos: .utility).async { InPlace.purge() }
        }

        // Menu bar module first: its status items must be created before any
        // other status item so its saved positions stay right of everything.
        menuBar = MenuBarModule(appMenuItems: { [weak self] in self?.appMenuItems() ?? [] })
        fileWheel = FileWheelModule()
        launcher = LauncherModule(hooks: LauncherHooks(
            openSettings: { [weak self] pane in self?.settings.show(pane: pane.flatMap(SettingsPane.init(rawValue:))) },
            openFileWheel: { [weak self] urls in self?.fileWheel.openWheel(for: urls, trigger: .click) },
            openFileWheelForFinderSelection: { [weak self] in
                DispatchQueue.global(qos: .userInitiated).async {
                    let urls = FinderHitTester.finderSelection()
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            if urls.isEmpty { HUD.shared.failure("Nothing selected in Finder") }
                            else { self?.fileWheel.openWheel(for: urls, trigger: .click) }
                        }
                    }
                }
            },
            undoLastFileChange: { ActionRunner.undoLast() }
        ))
        finderTools = FinderToolsModule(openSettings: { [weak self] in self?.settings.show(pane: .findertools) })
        keepAwake = KeepAwakeModule(openSettings: { [weak self] in self?.settings.show(pane: .awake) })
        host = ModuleHost(modules: [menuBar, fileWheel, launcher, finderTools, keepAwake])
        settings = SettingsWindowController(host: host, onShow: { [weak self] in
            self?.menuBar.revealAllForArranging()
        })

        host.startEnabled()
        #if APP_STORE
        TipJar.shared.start()
        #endif
        Shortcuts.shared.bind("general.settings") { [weak self] in self?.settings.show() }
        // Key names follow the keyboard layout; re-register when it changes.
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Shortcuts.shared.reregisterAll() }
        }
        updateFallbackItem()
        host.$revision.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateFallbackItem() }
        }.store(in: &bag)

        let onboardedKey = "app.hasCompletedOnboarding"
        if !UserDefaults.standard.bool(forKey: onboardedKey) {
            UserDefaults.standard.set(true, forKey: onboardedKey)
            settings.show(pane: .permissions)
        }
    }

    private var bag = Set<AnyCancellable>()

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings?.show()
        return false
    }

    // MARK: - URL scheme (toolbelt://wheel, toolbelt://wheel?path=…, toolbelt://settings)

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "toolbelt" {
            switch url.host {
            case "wheel":
                let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                let paths = comps?.queryItems?.filter { $0.name == "path" }.compactMap(\.value) ?? []
                if paths.isEmpty {
                    fileWheel?.openWheelAtCursor(trigger: .click)
                } else {
                    fileWheel?.openWheel(for: paths.map { URL(fileURLWithPath: $0) }, trigger: .click)
                }
            case "finder":
                // toolbelt://finder?action=copy-to&path=…&dir=… — sent by the Finder extension.
                finderTools?.handle(url)
            case "awake":
                // toolbelt://awake (default session), ?for=2h, ?for=until%206pm, ?end, ?toggle, ?status=/path.json
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let engine = AwakeEngine.shared
                guard engine.isRunning else { HUD.shared.failure("Keep Awake is off", detail: "Turn it on in Toolbelt Settings."); break }
                if items.contains(where: { $0.name == "menu" }) { keepAwake?.showMenuAtPointer() }
                else if items.contains(where: { $0.name == "end" }) { engine.endByUser() }
                else if items.contains(where: { $0.name == "toggle" }) { engine.toggle() }
                else if let text = items.first(where: { $0.name == "for" })?.value {
                    if let kind = AwakeParser.parse(text) { engine.start(kind) } else { HUD.shared.failure("Couldn't read “\(text)”") }
                } else if !items.contains(where: { $0.name == "status" || $0.name == "menu" }) {
                    engine.start(engine.settings.defaultKind)
                }
                if let out = items.first(where: { $0.name == "status" })?.value {
                    let info: [String: Any] = ["active": engine.isActive, "summary": engine.session?.summary() ?? "",
                                               "assertions": engine.assertionCount,
                                               "triggers": engine.settings.triggers.map(\.name),
                                               "batteryBlock": engine.batteryBlock() ?? "",
                                               "remaining": engine.session?.remaining() ?? -1]
                    if let data = try? JSONSerialization.data(withJSONObject: info) { try? data.write(to: URL(fileURLWithPath: out)) }
                }
            case "settings":
                let pane = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "pane" }?.value
                settings?.show(pane: pane.flatMap(SettingsPane.init(rawValue:)))
            case "debug-highlight":
                // toolbelt://debug-highlight?top=1&child=2 — freeze the open wheel on a slice (for screenshots).
                let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let top = q.first { $0.name == "top" }?.value.flatMap(Int.init)
                let child = q.first { $0.name == "child" }?.value.flatMap(Int.init)
                fileWheel?.debugHighlight(top: top, child: child)
            case "debug-pick":
                fileWheel?.debugPick()
            case "undo":
                // toolbelt://undo — undo the last in-place file change (also handy from Shortcuts).
                ActionRunner.undoLast()
            case "debug-hitscan":
                // toolbelt://debug-hitscan?x0=&y0=&x1=&y1=&step=&out= — hit-test a grid of
                // screen points (AX coordinates, top-left origin) and write what each resolves to.
                let q = Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                    .compactMap { item in item.value.map { (item.name, $0) } }, uniquingKeysWith: { a, _ in a })
                guard let out = q["out"], let x0 = Double(q["x0"] ?? ""), let y0 = Double(q["y0"] ?? ""),
                      let x1 = Double(q["x1"] ?? ""), let y1 = Double(q["y1"] ?? "") else { break }
                let step = Double(q["step"] ?? "") ?? 20
                DispatchQueue.global(qos: .userInitiated).async {
                    var rows: [[String: Any]] = []
                    var y = y0
                    while y <= y1 {
                        var x = x0
                        while x <= x1 {
                            let t = Date()
                            let hit = FinderHitTester.hit(atAXPoint: CGPoint(x: x, y: y))
                            rows.append(["x": x, "y": y, "path": hit?.url.path ?? "",
                                         "selected": hit?.selected.map { $0 ? "yes" : "no" } ?? "?",
                                         "ms": Int(Date().timeIntervalSince(t) * 1000)])
                            x += step
                        }
                        y += step
                    }
                    if let data = try? JSONSerialization.data(withJSONObject: rows) {
                        try? data.write(to: URL(fileURLWithPath: out))
                    }
                }
            case "debug-ax":
                let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let v = { (n: String) in q.first { $0.name == n }?.value }
                guard let out = v("out"), let x = Double(v("x") ?? ""), let y = Double(v("y") ?? "") else { break }
                DispatchQueue.global().async {
                    let text = FinderHitTester.describeTree(atAXPoint: CGPoint(x: x, y: y)).joined(separator: "\n")
                    try? text.write(toFile: out, atomically: true, encoding: .utf8)
                }
            case "diagnostics":
                // toolbelt://diagnostics?out=/path.json — dump permission / trigger state.
                let out = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "out" }?.value
                if let out, let info = fileWheel?.diagnostics(),
                   let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: URL(fileURLWithPath: out))
                }
            case "launcher":
                // toolbelt://launcher?query=2%2B2&page=manage-widgets|files|calc-history|clipboard|snippets|quicklinks|emoji
                let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let v = { (n: String) in q.first { $0.name == n }?.value }
                guard let c = launcher?.controller else { break }
                c.show()
                c.resetToRoot()
                switch v("page") {
                case "manage-widgets": c.openManageWidgets()
                case "files": c.openFileSearch(query: v("query") ?? "")
                case "calc-history": c.openCalculatorHistory()
                case "clipboard": c.openClipboardHistory(query: v("query") ?? "")
                case "snippets": c.openSnippets(query: v("query") ?? "")
                case "quicklinks": c.openQuicklinks()
                case "emoji": c.openEmojiPicker(query: v("query") ?? "")
                case "screenshots": c.openScreenshotSearch(); if let q = v("query") { c.query = q }
                case "themes": c.openThemes()
                case "translate": c.openTranslator(); if let q = v("query") { c.query = q }
                case "ai-commands": c.openAICommands()
                case "focus": c.openStartFocus()
                case "notes": c.hide(); NotesWindow.shared.open()
                case "ai-chat": c.hide(); AIChatWindow.shared.open()
                default: if let query = v("query") { c.query = query }
                }
            case "launcher-key":
                // toolbelt://launcher-key?name=down — drive the launcher from scripts.
                if let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "name" })?.value {
                    for k in name.split(separator: ",") { launcher?.controller.simulate(key: String(k)) }
                }
            case "launcher-hide":
                launcher?.controller.hide()
            case "launcher-reload":
                // Re-read snippets, quicklinks and scripts after editing the database or folder by hand.
                launcher?.reloadEverything()
            case "launcher-window":
                // toolbelt://launcher-window?cmd=leftHalf — run a window command on the front window.
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                if let name = items.first(where: { $0.name == "cmd" })?.value, let cmd = WindowCommand(rawValue: name), let s = launcher?.settings {
                    let before = WindowManager.shared.focusedWindow().flatMap { WindowManager.frame(of: $0.0) }
                    let error = WindowManager.shared.perform(cmd, gap: CGFloat(s.windowGap), cycle: s.windowCycle)
                    let after = WindowManager.shared.focusedWindow().flatMap { WindowManager.frame(of: $0.0) }
                    if let out = items.first(where: { $0.name == "out" })?.value {
                        let info: [String: Any] = ["app": NSWorkspace.shared.frontmostApplication?.localizedName ?? "", "error": error ?? "",
                                                   "before": before.map { NSStringFromRect($0) } ?? "", "after": after.map { NSStringFromRect($0) } ?? "",
                                                   "screens": WindowManager.screens().map { NSStringFromRect($0.visible) }]
                        if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted]) { try? data.write(to: URL(fileURLWithPath: out)) }
                    }
                }
            case "launcher-debug":
                let out = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "out" }?.value
                if let out, var info = launcher?.controller.diagnostics() {
                    info["hotkeyRegistered"] = launcher?.hotkeyRegistered ?? false
                    info["hotkeyProblem"] = launcher?.hotkeyProblem ?? ""
                    if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                        try? data.write(to: URL(fileURLWithPath: out))
                    }
                }
            case "snapshot":
                // toolbelt://snapshot?dir=/path — write every visible Toolbelt window to PNGs.
                let dir = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "dir" }?.value
                if let dir { DebugSnapshot.writeVisibleWindows(to: URL(fileURLWithPath: dir)) }
            default:
                break
            }
        }
    }

    // MARK: - Status menu

    private func appMenuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let launcher, host.isEnabled(launcher) {
            items.append(contentsOf: launcher.menuItems())
            items.append(.separator())
        }
        if let fileWheel, host.isEnabled(fileWheel) {
            items.append(contentsOf: fileWheel.menuItems())
            items.append(.separator())
        }
        if let finderTools {
            let extra = finderTools.menuItems()
            if !extra.isEmpty {
                items.append(contentsOf: extra)
                items.append(.separator())
            }
        }
        let settingsItem = NSMenuItem(title: "Toolbelt Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        items.append(settingsItem)
        items.append(.separator())
        items.append(NSMenuItem(title: "Quit Toolbelt", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return items
    }

    @objc private func openSettings() { settings.show() }

    private func updateFallbackItem() {
        let needsFallback = !menuBar.isRunning
        if needsFallback, fallbackItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            let image = NSImage(systemSymbolName: "wrench.and.screwdriver", accessibilityDescription: "Toolbelt")
            image?.isTemplate = true
            item.button?.image = image
            let menu = NSMenu()
            menu.delegate = fallbackMenuDelegate
            item.menu = menu
            fallbackItem = item
        } else if !needsFallback, let item = fallbackItem {
            NSStatusBar.system.removeStatusItem(item)
            fallbackItem = nil
        }
    }

    private lazy var fallbackMenuDelegate = MenuRebuilder { [weak self] menu in
        menu.removeAllItems()
        for item in self?.appMenuItems() ?? [] { menu.addItem(item) }
    }
}

/// Rebuilds a menu's items each time it opens.
final class MenuRebuilder: NSObject, NSMenuDelegate {
    private let build: (NSMenu) -> Void
    init(_ build: @escaping (NSMenu) -> Void) { self.build = build }
    func menuNeedsUpdate(_ menu: NSMenu) { build(menu) }
}
