import AppKit
import SwiftUI
import Combine

/// Module 3: a keyboard launcher with root search, calculator, file search,
/// system commands and a row of live widgets.
@MainActor
final class LauncherModule: ToolModule {
    let id = "launcher"
    let title = "Launcher"
    let symbol = "command.square"
    let summary = "Press a hotkey to search apps, files and commands, calculate, and see live widgets."

    let settings = LauncherSettings()
    /// For code that runs outside the module (snippet expansion, hotkeys).
    static private(set) var sharedSettings: LauncherSettings?
    private(set) var controller: LauncherController!
    private(set) var widgetHost: WidgetHost!
    private var itemHotKeys: [HotKey] = []
    private var bag = Set<AnyCancellable>()
    private(set) var isRunning = false
    var hotkeyRegistered: Bool { Shortcuts.shared.status("launcher.open") == .ready }
    private var hotkeyDisplay: String { Shortcuts.shared.display("launcher.open") }

    init(hooks: LauncherHooks) {
        Self.sharedSettings = settings
        widgetHost = WidgetHost(all: [
            WeatherWidget(settings: settings), NextEventWidget(), ScheduleWidget(),
            NowPlayingWidget(), SystemWidget(), ClipboardWidget(),
            NotesWidget(), FocusWidget(), AIUsageWidget(), AIChatsWidget(),
        ] + Self.scriptWidgets(settings), defaultIDs: ["weather", "next-event", "system"])
        controller = LauncherController(settings: settings, widgets: widgetHost, hooks: hooks)
        Self.itemTitles = { [weak controller] id in controller?.lookup(id)?.title ?? id }
    }

    /// Script widgets found in the script folders.
    static func scriptWidgets(_ settings: LauncherSettings) -> [LauncherWidget] {
        ScriptCommands.shared.rescan(settings)
        return ScriptCommands.shared.commands.filter(\.isWidget).map(ScriptWidget.init)
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        controller.prewarm()
        bindShortcuts()
        registerItemHotkeys()
        NotificationCenter.default.publisher(for: .launcherHotkeysChanged)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.registerItemHotkeys() } }
            .store(in: &bag)
        // Switching a feature off takes its commands out of search right away.
        FeatureFlags.shared.$off.dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated {
                self?.controller.reloadContext()
                self?.configureKeyboard()
            } }
            .store(in: &bag)
        // Refresh widgets in the background now and then, so they're fresh on open.
        Timer.publish(every: 300, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.widgetHost.active.forEach { $0.refreshIfNeeded() } } }
            .store(in: &bag)
        widgetHost.active.forEach { $0.refreshIfNeeded() }

        // Milestone 2: clipboard history, snippets, scripts, keyboard features.
        if settings.clipboardEnabled { ClipboardHistory.shared.start(settings: settings) }
        ScriptCommands.shared.rescan(settings)
        controller.reloadSnippets()
        configureKeyboard()
        // Milestone 3.
        FocusManager.shared.restore()
        settings.objectWillChange
            .sink { _ in MainActor.assumeIsolated { CloudSync.markSettingsChanged() } }
            .store(in: &bag)
        if CloudSync.enabled { DispatchQueue.main.asyncAfter(deadline: .now() + 10) { CloudSync.syncNow(quiet: true) } }
        Timer.publish(every: 900, on: .main, in: .common).autoconnect()
            .sink { _ in MainActor.assumeIsolated { if CloudSync.enabled { CloudSync.syncNow(quiet: true) } } }
            .store(in: &bag)
        settings.objectWillChange
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.settingsChanged() } }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: .launcherSnippetsChanged)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.configureKeyboard() } }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { _ in MainActor.assumeIsolated { if !Self.handingOver { Self.removeHyperMapping() } } }
            .store(in: &bag)
    }

    private var lastSnippetConfig = ""

    private func settingsChanged() {
        if settings.clipboardEnabled != ClipboardHistory.shared.isRunning {
            if settings.clipboardEnabled { ClipboardHistory.shared.start(settings: settings) } else { ClipboardHistory.shared.stop() }
        }
        let snippetConfig = "\(settings.snippetsExpand)\(settings.snippetMode)\(settings.snippetWithinWords)"
        if snippetConfig != lastSnippetConfig {
            lastSnippetConfig = snippetConfig
            controller.reloadSnippets()   // posts launcherSnippetsChanged → configureKeyboard
        } else {
            configureKeyboard()
        }
    }

    private var lastKeyboardConfig = ""

    /// Starts or stops the keyboard tap for snippet expansion, double-tap and Hyper key.
    func configureKeyboard() {
        let codes: Set<Int64> = ["command": [55, 54], "option": [58, 61], "control": [59, 62], "shift": [56, 60]][settings.doubleTapModifier] ?? []
        let expanding = SnippetExpander.shared.isActive
        let holdKey = FeatureFlags.shared.isOn(.dictation) ? settings.dictationHoldKey : 0
        let config = "\(settings.hyperKey)\(settings.hyperIncludesShift)\(settings.hyperQuickPress)\(codes.sorted())\(expanding)\(holdKey)"
        guard config != lastKeyboardConfig else { return }
        lastKeyboardConfig = config
        if holdKey == 0 {
            KeyboardHub.shared.configureHold(code: nil, onHold: nil)
        } else {
            let onHold: @Sendable (KeyboardHub.HoldEvent) -> Void = { e in
                DispatchQueue.main.async { MainActor.assumeIsolated { Dictation.shared.handleHold(e) } }
            }
            KeyboardHub.shared.configureHold(code: Int64(holdKey), onHold: onHold)
        }

        if settings.hyperKey {
            HyperKeyMapping.apply(enable: true)
            UserDefaults.standard.set(true, forKey: "launcher.hyper.applied")
        } else {
            Self.removeHyperMapping()
        }
        let quick = settings.hyperQuickPress
        weak var weakController = controller
        let toggle: @Sendable () -> Void = {
            DispatchQueue.main.async { MainActor.assumeIsolated { weakController?.toggle() } }
        }
        let escape: @Sendable () -> Void = { KeyboardHub.post(keyCode: 53) }
        var quickAction: (@Sendable () -> Void)? = nil
        if quick == "launcher" { quickAction = toggle } else if quick == "escape" { quickAction = escape }
        var typed: (@Sendable (KeyboardHub.TypedKey) -> Void)? = nil
        if expanding {
            typed = { (key: KeyboardHub.TypedKey) -> Void in SnippetExpander.shared.handle(key) }
        }
        KeyboardHub.shared.configure(
            hyper: settings.hyperKey, hyperShift: settings.hyperIncludesShift,
            onQuickHyper: quickAction,
            doubleTapCodes: codes, onDoubleTap: codes.isEmpty ? nil : toggle,
            onTyped: typed)
    }

    /// Set when Toolbelt restarts itself: the new copy keeps the Caps Lock remap.
    static var handingOver = false

    /// Takes our Caps Lock remap away again (only if Toolbelt put it there).
    static func removeHyperMapping() {
        guard UserDefaults.standard.bool(forKey: "launcher.hyper.applied") else { return }
        HyperKeyMapping.apply(enable: false)
        UserDefaults.standard.set(false, forKey: "launcher.hyper.applied")
    }

    /// After editing snippets, quicklinks or scripts outside the app.
    func reloadEverything() {
        widgetHost.setScriptWidgets(Self.scriptWidgets(settings))
        controller.reloadSnippets()
        controller.reloadContext()
    }

    func stop() {
        isRunning = false
        controller.hide()
        ClipboardHistory.shared.stop()
        KeyboardHub.shared.configureHold(code: nil, onHold: nil)
        KeyboardHub.shared.configure(hyper: false, hyperShift: false, onQuickHyper: nil, doubleTapCodes: [], onDoubleTap: nil, onTyped: nil)
        Self.removeHyperMapping()
        lastKeyboardConfig = ""
        for id in Self.shortcutIDs { Shortcuts.shared.unbind(id) }
        itemHotKeys = []
        bag.removeAll()
    }

    static let shortcutIDs = ["launcher.open", "launcher.clipboard", "launcher.files", "launcher.snippets",
                              "launcher.emoji", "launcher.ai-chat", "launcher.dictation"]

    private func bindShortcuts() {
        let s = Shortcuts.shared
        s.bind("launcher.open") { [weak self] in self?.controller.toggle() }
        s.bind("launcher.clipboard") { [weak self] in self?.controller.show(); self?.controller.openClipboardHistory() }
        s.bind("launcher.files") { [weak self] in self?.controller.show(); self?.controller.openFileSearch() }
        s.bind("launcher.snippets") { [weak self] in self?.controller.show(); self?.controller.openSnippets() }
        s.bind("launcher.emoji") { [weak self] in
            guard FeatureFlags.shared.isOn(.emoji) else { return HUD.shared.failure("Emoji & Symbols is turned off") }
            self?.controller.show(); self?.controller.openEmojiPicker()
        }
        s.bind("launcher.ai-chat") {
            guard FeatureFlags.shared.isOn(.ai) else { return HUD.shared.failure("AI is turned off") }
            AIChatWindow.shared.open()
        }
        s.bind("launcher.dictation") {
            guard FeatureFlags.shared.isOn(.dictation) else { return HUD.shared.failure("Dictation is turned off") }
            Dictation.shared.toggle()
        }
        s.externalUses = {
            let titles = LauncherModule.itemTitles
            return LauncherStore.shared.hotkeys().map {
                (title: titles($0.id), combo: KeyCombo(keyCode: $0.keyCode, modifiers: NSEvent.ModifierFlags(rawValue: $0.modifiers)))
            }
        }
        controller.hotkeyMessage = hotkeyProblem
        Shortcuts.shared.$revision.dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.controller.hotkeyMessage = self?.hotkeyProblem } }
            .store(in: &bag)
    }

    /// What a launcher item hotkey opens, in words.
    static var itemTitles: @MainActor (String) -> String = { $0 }

    /// Why the hotkey might not open the launcher, in words, or nil when all's well.
    var hotkeyProblem: String? {
        guard let combo = Shortcuts.shared.combo("launcher.open") else {
            return "The launcher has no shortcut. Set one in Settings → Shortcuts."
        }
        let isCmdSpace = combo == KeyCombo(keyCode: 49, modifiers: .command)
        if Shortcuts.shared.status("launcher.open") == .taken {
            let others = LauncherSettings.otherLaunchersRunning
            if !others.isEmpty {
                return "\(hotkeyDisplay) is taken, probably by \(others.joined(separator: " or ")). Change or turn off its hotkey there, or pick another one here."
            }
            return "\(hotkeyDisplay) is taken by another app. Pick another shortcut."
        }
        if isCmdSpace, LauncherSettings.spotlightOwnsCommandSpace {
            return "Spotlight still uses ⌘Space. Turn off Keyboard → Keyboard Shortcuts → Spotlight → Show Spotlight search."
        }
        if isCmdSpace, !LauncherSettings.otherLaunchersRunning.isEmpty {
            return "\(LauncherSettings.otherLaunchersRunning.joined(separator: " and ")) is running and may also answer ⌘Space. Change its hotkey to avoid a clash."
        }
        return nil
    }

    func registerItemHotkeys() {
        itemHotKeys = LauncherStore.shared.hotkeys().compactMap { hk in
            HotKey(keyCode: hk.keyCode, modifiers: NSEvent.ModifierFlags(rawValue: hk.modifiers)) { [weak self] in
                MainActor.assumeIsolated { self?.controller.runItem(id: hk.id) }
            }
        }
    }

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(title: "Open Launcher", action: #selector(MenuTarget.fire), keyEquivalent: "")
        item.target = menuTarget
        if hotkeyRegistered { item.title = "Open Launcher   \(hotkeyDisplay)" }
        var items = [item]
        if let problem = hotkeyProblem {
            let warn = NSMenuItem(title: "⚠︎ Launcher hotkey: " + (hotkeyRegistered ? "check Settings" : "\(hotkeyDisplay) is taken"), action: nil, keyEquivalent: "")
            warn.toolTip = problem
            warn.isEnabled = false
            items.append(warn)
        }
        return items
    }

    private lazy var menuTarget = MenuTarget { [weak self] in self?.controller.show() }

    func settingsView() -> AnyView {
        AnyView(LauncherSettingsView(module: self, settings: settings, widgets: widgetHost, tab: SettingsNavigation.shared))
    }
}

final class MenuTarget: NSObject {
    let action: @MainActor () -> Void
    init(_ action: @escaping @MainActor () -> Void) { self.action = action }
    @objc func fire() { MainActor.assumeIsolated { action() } }
}

/// A list of apps (by bundle id) with Add/Remove.
struct AppListEditor: View {
    let title: String
    @Binding var apps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Button("Add App…") { add() }
            }
            ForEach(apps, id: \.self) { id in
                HStack {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 16, height: 16)
                        Text(FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
                    } else {
                        Text(id)
                    }
                    Spacer()
                    Button { apps.removeAll { $0 == id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                }
                .font(.callout)
            }
        }
    }

    private func add() {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        p.allowsMultipleSelection = true
        guard p.runModal() == .OK else { return }
        for url in p.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !apps.contains(id) { apps.append(id) }
        }
    }
}
