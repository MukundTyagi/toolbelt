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
    private var hotKey: HotKey?
    private var itemHotKeys: [HotKey] = []
    private var bag = Set<AnyCancellable>()
    private(set) var isRunning = false
    @Published private(set) var hotkeyRegistered = false

    init(hooks: LauncherHooks) {
        Self.sharedSettings = settings
        widgetHost = WidgetHost(all: [
            WeatherWidget(settings: settings), NextEventWidget(), ScheduleWidget(),
            NowPlayingWidget(), SystemWidget(), ClipboardWidget(),
            NotesWidget(), FocusWidget(), AIUsageWidget(), AIChatsWidget(),
        ] + Self.scriptWidgets(settings), defaultIDs: ["weather", "next-event", "system"])
        controller = LauncherController(settings: settings, widgets: widgetHost, hooks: hooks)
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
        registerHotkey()
        registerItemHotkeys()
        NotificationCenter.default.publisher(for: .launcherHotkeysChanged)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.registerItemHotkeys() } }
            .store(in: &bag)
        // Re-register when the hotkey setting changes.
        settings.$hotkeyKeyCode.combineLatest(settings.$hotkeyModifiers).dropFirst()
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _, _ in MainActor.assumeIsolated { self?.registerHotkey() } }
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
            .sink { _ in MainActor.assumeIsolated { Self.removeHyperMapping() } }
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
        let config = "\(settings.hyperKey)\(settings.hyperIncludesShift)\(settings.hyperQuickPress)\(codes.sorted())\(expanding)\(settings.dictationHoldKey)"
        guard config != lastKeyboardConfig else { return }
        lastKeyboardConfig = config
        let holdKey = settings.dictationHoldKey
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
        hotKey = nil
        itemHotKeys = []
        bag.removeAll()
        hotkeyRegistered = false
    }

    func registerHotkey() {
        hotKey = nil
        hotKey = HotKey(keyCode: settings.hotkeyKeyCode, modifiers: settings.hotkeyFlags) { [weak self] in
            MainActor.assumeIsolated { self?.controller.toggle() }
        }
        hotkeyRegistered = hotKey != nil
        controller.hotkeyMessage = hotkeyProblem
    }

    /// Why the hotkey might not open the launcher, in words, or nil when all's well.
    var hotkeyProblem: String? {
        let isCmdSpace = settings.hotkeyKeyCode == 49 && settings.hotkeyFlags == .command
        if !hotkeyRegistered {
            let others = LauncherSettings.otherLaunchersRunning
            if !others.isEmpty {
                return "\(settings.hotkeyDisplay) is taken, probably by \(others.joined(separator: " or ")). Change or turn off its hotkey there, or pick another one here."
            }
            return "\(settings.hotkeyDisplay) is taken by another app. Pick another shortcut."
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
        if hotkeyRegistered { item.title = "Open Launcher   \(settings.hotkeyDisplay)" }
        var items = [item]
        if let problem = hotkeyProblem {
            let warn = NSMenuItem(title: "⚠︎ Launcher hotkey: " + (hotkeyRegistered ? "check Settings" : "\(settings.hotkeyDisplay) is taken"), action: nil, keyEquivalent: "")
            warn.toolTip = problem
            warn.isEnabled = false
            items.append(warn)
        }
        return items
    }

    private lazy var menuTarget = MenuTarget { [weak self] in self?.controller.show() }

    func settingsView() -> AnyView {
        AnyView(LauncherSettingsView(module: self, settings: settings, widgets: widgetHost))
    }
}

final class MenuTarget: NSObject {
    let action: @MainActor () -> Void
    init(_ action: @escaping @MainActor () -> Void) { self.action = action }
    @objc func fire() { MainActor.assumeIsolated { action() } }
}

// MARK: - Settings

struct LauncherSettingsView: View {
    let module: LauncherModule
    @ObservedObject var settings: LauncherSettings
    @ObservedObject var widgets: WidgetHost
    @ObservedObject private var calendar = CalendarService.shared
    @State private var problem: String?
    @State private var cleared = ""

    var body: some View {
        Form {
            Section("Hotkey") {
                HStack {
                    Text("Open the launcher")
                    Spacer()
                    ShortcutRecorder(display: settings.hotkeyDisplay) { code, mods, display in
                        settings.hotkeyKeyCode = UInt32(code)
                        settings.hotkeyModifiers = mods.rawValue
                        settings.hotkeyDisplay = display
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { problem = module.hotkeyProblem }
                    }
                }
                if let problem {
                    HStack(alignment: .top) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(problem).font(.callout)
                        Spacer()
                        Button("Keyboard Shortcuts…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                        }
                    }
                } else {
                    Label("Ready: \(settings.hotkeyDisplay) opens the launcher.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
                if Sandbox.isActive {
                    Text("To use ⌘Space, first turn off Spotlight's shortcut in Keyboard → Keyboard Shortcuts → Spotlight.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Try It Now") { module.controller.show() }
            }
            Section("Search") {
                Toggle("Show files in root search", isOn: $settings.filesInRoot)
                if Sandbox.isActive {
                    FolderAccessList(caption: "File search looks in the folders you've allowed Toolbelt to use.")
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Search files in")
                        ForEach(settings.fileScopes, id: \.self) { scope in
                            HStack {
                                Image(systemName: "folder")
                                Text(scope.replacingOccurrences(of: Sandbox.home, with: "~"))
                                Spacer()
                                if settings.fileScopes.count > 1 {
                                    Button { settings.fileScopes.removeAll { $0 == scope } } label: { Image(systemName: "minus.circle") }
                                        .buttonStyle(.borderless)
                                }
                            }
                        }
                        Button("Add Folder…") { addScope() }
                        Text("Hidden folders, Library, caches, node_modules, build and dist folders are always skipped.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Also skip what .gitignore files exclude", isOn: $settings.respectIgnoreFiles)
                    Text("Reads .gitignore files in your folders; macOS may ask once for access to Documents or Downloads.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Compact mode (only the search bar until you type)", isOn: $settings.compactMode)
                Picker("Clear the search after closing", selection: $settings.resetAfter) {
                    Text("Immediately").tag(0.0)
                    Text("After 30 seconds").tag(30.0)
                    Text("After 1 minute").tag(60.0)
                    Text("After 5 minutes").tag(300.0)
                    Text("Never").tag(1e9)
                }
            }
            Section("Widgets") {
                Toggle("Show widgets above the results", isOn: $settings.showWidgets)
                HStack {
                    Text(widgets.active.map(\.title).joined(separator: " · ").isEmpty ? "No widgets" : widgets.active.map(\.title).joined(separator: " · "))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Manage Widgets…") { module.controller.show(); module.controller.openManageWidgets() }
                }
                TextField("Weather city", text: $settings.weatherCity, prompt: Text("Your time zone's city (\(WeatherWidget.timeZoneCity))"))
                    .onSubmit { module.widgetHost.widget("weather")?.refreshIfNeeded(force: true) }
                Toggle("Use my Mac's location for weather", isOn: Binding(get: { settings.weatherUseLocation }, set: { on in
                    settings.weatherUseLocation = on
                    if on { LocationProvider.shared.requestAuthorization { _ in module.widgetHost.widget("weather")?.refreshIfNeeded(force: true) } }
                }))
                Picker("Temperature", selection: $settings.temperatureUnit) {
                    Text("Automatic").tag("auto"); Text("Celsius").tag("c"); Text("Fahrenheit").tag("f")
                }
                HStack {
                    Text("Calendar")
                    Spacer()
                    if calendar.isAuthorized {
                        Text("Allowed").foregroundStyle(.secondary)
                    } else {
                        Button("Allow Calendar Access…") { calendar.requestAccess { _ in } }
                    }
                }
            }
            Section("Clipboard History") {
                Toggle("Keep a history of what you copy", isOn: $settings.clipboardEnabled)
                Picker("Keep entries for", selection: $settings.clipboardRetentionDays) {
                    Text("1 day").tag(1); Text("7 days").tag(7); Text("1 month").tag(30); Text("3 months").tag(90)
                    Text("6 months").tag(180); Text("1 year").tag(365); Text("Forever").tag(0)
                }
                Toggle("Find text and QR codes in copied images", isOn: $settings.clipboardOCR)
                AppListEditor(title: "Never record copies from", apps: $settings.clipboardIgnoredApps)
                Text("Password managers and anything marked as secret or temporary are never recorded. Pinned entries are kept forever.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Open Clipboard History") { module.controller.show(); module.controller.openClipboardHistory() }
                    Button("Clear History…") {
                        let a = NSAlert()
                        a.messageText = "Delete all clipboard history?"
                        a.informativeText = "Pinned entries are kept. This can't be undone."
                        a.addButton(withTitle: "Delete"); a.addButton(withTitle: "Cancel")
                        if a.runModal() == .alertFirstButtonReturn { ClipboardHistory.shared.deleteAll(keepPinned: true) }
                    }
                }
            }
            Section("Snippets") {
                Toggle("Expand snippet keywords as you type", isOn: $settings.snippetsExpand)
                Picker("Expand", selection: $settings.snippetMode) {
                    ForEach(SnippetMatcher.Mode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Expand inside words too", isOn: $settings.snippetWithinWords)
                AppListEditor(title: "Don't expand in", apps: $settings.snippetExcludedApps)
                HStack {
                    Button("Open Snippets") { module.controller.show(); module.controller.openSnippets() }
                    Button("Create Snippet…") { module.controller.createSnippet(text: "") }
                    Button("Import…") { module.controller.importSnippetsFromFile() }
                    Button("Import Text Replacements") { module.controller.importMacTextReplacements() }
                }
                Text("Expansion needs Input Monitoring (already used by the File Wheel). It doesn't run in password fields.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Window Management") {
                HStack {
                    Text("Gap between windows")
                    Slider(value: $settings.windowGap, in: 0...40, step: 2)
                    Text("\(Int(settings.windowGap)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                Toggle("Repeat a half to cycle ½ → ⅔ → ⅓", isOn: $settings.windowCycle)
                Text("Search “left half”, “maximize”, “next display” and so on in the launcher. Give any of them a hotkey with ⌘K → Record Hotkey.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Script Commands") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(ScriptCommands.shared.folders(settings), id: \.self) { folder in
                        HStack {
                            Image(systemName: "folder")
                            Text(folder.replacingOccurrences(of: Sandbox.home, with: "~")).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Show") { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) }.buttonStyle(.borderless)
                            if settings.scriptFolders.contains(folder), !Sandbox.isActive {
                                Button { settings.scriptFolders.removeAll { $0 == folder } } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                    HStack {
                        if !Sandbox.isActive { Button("Add Folder…") { addScriptFolder() } }
                        Button("Reload") { module.reloadEverything() }
                        Spacer()
                        Text("\(ScriptCommands.shared.commands.count) found").foregroundStyle(.secondary)
                    }
                }
                Text("Scripts with Raycast-style “@raycast.title” comments become launcher commands (modes: fullOutput, compact, silent, inline; up to 3 arguments).")
                    .font(.caption).foregroundStyle(.secondary)
                if Sandbox.isActive {
                    Text("The Mac App Store version runs scripts only from this folder, and they must be executable (chmod +x).")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            AISettingsSection(settings: settings)
            DictationSettingsSection(settings: settings)
            SyncSettingsSection()
            Section("Keyboard") {
                Picker("Double-tap to open the launcher", selection: $settings.doubleTapModifier) {
                    Text("Off").tag("none"); Text("⌘ Command").tag("command"); Text("⌥ Option").tag("option")
                    Text("⌃ Control").tag("control"); Text("⇧ Shift").tag("shift")
                }
                #if !APP_STORE
                Toggle("Hyper Key: Caps Lock becomes ⌃⌥⌘", isOn: $settings.hyperKey)
                if settings.hyperKey {
                    Toggle("Include ⇧ Shift (⌃⌥⇧⌘)", isOn: $settings.hyperIncludesShift)
                    Picker("Pressing Caps Lock on its own", selection: $settings.hyperQuickPress) {
                        Text("Does nothing").tag("none"); Text("Sends Escape").tag("escape"); Text("Opens the launcher").tag("launcher")
                    }
                }
                Text("The Hyper Key remaps Caps Lock with macOS's hidutil until Toolbelt quits or you turn it off; your other key remaps are kept. It needs Accessibility. Then record shortcuts like Hyper+T for anything.")
                    .font(.caption).foregroundStyle(.secondary)
                #endif
            }
            Section("Data") {
                HStack {
                    Button("Reset Search Ranking") { LauncherStore.shared.resetUsage(); cleared = "Ranking reset" }
                    Button("Clear Calculator History") { LauncherStore.shared.clearCalcHistory(); cleared = "History cleared" }
                    Spacer()
                    Text(cleared).foregroundStyle(.secondary)
                }
                Text("Ranking, aliases, favorites and hotkeys are stored on this Mac in ~/Library/Application Support/Toolbelt/launcher.sqlite.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { problem = module.hotkeyProblem }
    }

    private func addScriptFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add"
        if panel.runModal() == .OK, let url = panel.url, !settings.scriptFolders.contains(url.path) {
            settings.scriptFolders.append(url.path)
            module.reloadEverything()
        }
    }

    private func addScope() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        if panel.runModal() == .OK {
            for url in panel.urls where !settings.fileScopes.contains(url.path) { settings.fileScopes.append(url.path) }
        }
    }
}

/// Click, then press the new shortcut. Esc cancels.
struct ShortcutRecorder: View {
    let display: String
    let onRecord: (UInt16, NSEvent.ModifierFlags, String) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            Text(recording ? "Press a shortcut…" : display)
                .frame(minWidth: 120)
                .monospaced()
        }
        .buttonStyle(.bordered)
        .tint(recording ? .accentColor : nil)
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
            if e.keyCode == 53 && mods.isEmpty { stop(); return nil }
            let isF = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80].contains(Int(e.keyCode))
            guard !mods.subtracting(.shift).isEmpty || isF else { NSSound.beep(); return nil }
            onRecord(e.keyCode, mods, LauncherSettings.display(keyCode: e.keyCode, characters: e.charactersIgnoringModifiers, modifiers: mods))
            stop()
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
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
