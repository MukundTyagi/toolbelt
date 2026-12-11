import AppKit
import SwiftUI

/// The tabs of the launcher's settings pane.
enum LauncherSettingsTab: String, CaseIterable, Identifiable {
    case general, clipboard, snippets, widgets, ai, windows, scripts, sync
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "General"
        case .clipboard: return "Clipboard"
        case .snippets: return "Snippets"
        case .widgets: return "Widgets"
        case .ai: return "AI & Voice"
        case .windows: return "Windows"
        case .scripts: return "Scripts"
        case .sync: return "Sync & Data"
        }
    }
}

struct LauncherSettingsView: View {
    let module: LauncherModule
    @ObservedObject var settings: LauncherSettings
    @ObservedObject var widgets: WidgetHost
    @ObservedObject var tab: SettingsNavigation
    @ObservedObject private var shortcuts = Shortcuts.shared
    @ObservedObject private var calendar = CalendarService.shared
    @State private var cleared = ""

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab.launcherTab) {
                ForEach(LauncherSettingsTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 4)
            Form { content }
                .formStyle(.grouped)
                .id(tab.launcherTab)
        }
    }

    @ViewBuilder private var content: some View {
        switch tab.launcherTab {
        case .general: generalTab
        case .clipboard: clipboardTab
        case .snippets: snippetsTab
        case .widgets: widgetsTab
        case .ai:
            AISettingsSection(settings: settings)
            DictationSettingsSection(settings: settings)
        case .windows: windowsTab
        case .scripts: scriptsTab
        case .sync: syncTab
        }
    }

    // MARK: General

    @ViewBuilder private var generalTab: some View {
        Section("Shortcut") {
            LabeledContent("Open the launcher") { ShortcutField(id: "launcher.open") }
            let _ = shortcuts.revision
            if let problem = module.hotkeyProblem {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(problem).font(.callout)
                    Spacer()
                    Button("Keyboard Shortcuts…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                    }
                }
            }
            if Sandbox.isActive {
                Text("To use ⌘Space, first turn off Spotlight's shortcut in Keyboard → Keyboard Shortcuts → Spotlight.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Double-tap to open", selection: $settings.doubleTapModifier) {
                Text("Off").tag("none"); Text("⌘ Command").tag("command"); Text("⌥ Option").tag("option")
                Text("⌃ Control").tag("control"); Text("⇧ Shift").tag("shift")
            }
            Button("Open the Launcher") { module.controller.show() }
        }
        Section("Search") {
            Toggle("Show files in the main search", isOn: $settings.filesInRoot)
            if Sandbox.isActive {
                FolderAccessList(caption: "File search looks in the folders you've allowed Toolbelt to use.")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Search files in")
                    ForEach(settings.fileScopes, id: \.self) { scope in
                        HStack {
                            Image(systemName: "folder").foregroundStyle(.secondary)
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
            Toggle(isOn: $settings.respectIgnoreFiles) {
                Text("Also skip what .gitignore files exclude")
                Text("macOS may ask once for access to Documents or Downloads.")
            }
        }
        Section("Window") {
            Toggle(isOn: $settings.compactMode) {
                Text("Compact mode")
                Text("Only the search bar until you type.")
            }
            Picker("Clear the search after closing", selection: $settings.resetAfter) {
                Text("Immediately").tag(0.0)
                Text("After 30 seconds").tag(30.0)
                Text("After 1 minute").tag(60.0)
                Text("After 5 minutes").tag(300.0)
                Text("Never").tag(1e9)
            }
        }
        #if !APP_STORE
        Section {
            Toggle("Caps Lock becomes a Hyper key (⌃⌥⌘)", isOn: $settings.hyperKey)
            if settings.hyperKey {
                Toggle("Include ⇧ Shift (⌃⌥⇧⌘)", isOn: $settings.hyperIncludesShift)
                Picker("Pressing Caps Lock on its own", selection: $settings.hyperQuickPress) {
                    Text("Does nothing").tag("none"); Text("Sends Escape").tag("escape"); Text("Opens the launcher").tag("launcher")
                }
            }
        } header: {
            Text("Hyper Key")
        } footer: {
            Text("Remaps Caps Lock with macOS's hidutil until Toolbelt quits or you turn it off; your other key remaps are kept. Needs Accessibility. Then record shortcuts like Hyper+T for anything.")
                .font(.caption).foregroundStyle(.secondary)
        }
        #endif
    }

    // MARK: Clipboard

    @ViewBuilder private var clipboardTab: some View {
        Section {
            Toggle("Keep a history of what you copy", isOn: $settings.clipboardEnabled)
            Picker("Keep entries for", selection: $settings.clipboardRetentionDays) {
                Text("1 day").tag(1); Text("7 days").tag(7); Text("1 month").tag(30); Text("3 months").tag(90)
                Text("6 months").tag(180); Text("1 year").tag(365); Text("Forever").tag(0)
            }
            .disabled(!settings.clipboardEnabled)
            Toggle("Find text and QR codes in copied images", isOn: $settings.clipboardOCR)
                .disabled(!settings.clipboardEnabled)
            LabeledContent("Shortcut") { ShortcutField(id: "launcher.clipboard") }
        } header: {
            Text("Clipboard History")
        } footer: {
            Text("Password managers and anything marked as secret or temporary are never recorded. Pinned entries are kept forever.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Privacy") {
            AppListEditor(title: "Never record copies from", apps: $settings.clipboardIgnoredApps)
        }
        Section {
            HStack {
                Button("Open Clipboard History") { module.controller.show(); module.controller.openClipboardHistory() }
                Spacer()
                Button("Clear History…", role: .destructive) {
                    let a = NSAlert()
                    a.messageText = "Delete all clipboard history?"
                    a.informativeText = "Pinned entries are kept. This can't be undone."
                    a.addButton(withTitle: "Delete"); a.addButton(withTitle: "Cancel")
                    a.buttons.first?.hasDestructiveAction = true
                    if a.runModal() == .alertFirstButtonReturn { ClipboardHistory.shared.deleteAll(keepPinned: true) }
                }
            }
        }
    }

    // MARK: Snippets

    @ViewBuilder private var snippetsTab: some View {
        Section {
            Toggle("Expand snippet keywords as you type", isOn: $settings.snippetsExpand)
            Picker("Expand", selection: $settings.snippetMode) {
                ForEach(SnippetMatcher.Mode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .disabled(!settings.snippetsExpand)
            Toggle("Expand inside words too", isOn: $settings.snippetWithinWords)
                .disabled(!settings.snippetsExpand)
            LabeledContent("Search snippets") { ShortcutField(id: "launcher.snippets") }
        } header: {
            Text("Expansion")
        } footer: {
            Text("Expansion needs Input Monitoring (also used by the File Wheel). It never runs in password fields.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Apps") {
            AppListEditor(title: "Don't expand in", apps: $settings.snippetExcludedApps)
        }
        Section("Library") {
            HStack {
                Button("Open Snippets") { module.controller.show(); module.controller.openSnippets() }
                Button("New Snippet…") { module.controller.createSnippet(text: "") }
                Spacer()
                Menu("Import") {
                    Button("From a File…") { module.controller.importSnippetsFromFile() }
                    Button("macOS Text Replacements") { module.controller.importMacTextReplacements() }
                }
                .fixedSize()
            }
        }
    }

    // MARK: Widgets

    @ViewBuilder private var widgetsTab: some View {
        Section("Widgets") {
            Toggle("Show widgets above the results", isOn: $settings.showWidgets)
            HStack {
                Text(widgets.active.isEmpty ? "No widgets" : widgets.active.map(\.title).joined(separator: " · "))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Manage Widgets…") { module.controller.show(); module.controller.openManageWidgets() }
            }
        }
        Section("Weather") {
            TextField("City", text: $settings.weatherCity, prompt: Text(WeatherWidget.timeZoneCity))
                .onSubmit { module.widgetHost.widget("weather")?.refreshIfNeeded(force: true) }
            Toggle("Use my Mac's location", isOn: Binding(get: { settings.weatherUseLocation }, set: { on in
                settings.weatherUseLocation = on
                if on { LocationProvider.shared.requestAuthorization { _ in module.widgetHost.widget("weather")?.refreshIfNeeded(force: true) } }
            }))
            Picker("Temperature", selection: $settings.temperatureUnit) {
                Text("Automatic").tag("auto"); Text("Celsius").tag("c"); Text("Fahrenheit").tag("f")
            }
        }
        Section("Calendar") {
            LabeledContent("Calendar access") {
                if calendar.isAuthorized {
                    Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button("Allow…") { calendar.requestAccess { _ in } }
                }
            }
        }
    }

    // MARK: Windows

    @ViewBuilder private var windowsTab: some View {
        Section {
            LabeledContent("Gap between windows") {
                HStack {
                    Slider(value: $settings.windowGap, in: 0...40, step: 2).frame(width: 180)
                    Text("\(Int(settings.windowGap)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
                }
            }
            Toggle("Repeat a half to cycle ½ → ⅔ → ⅓", isOn: $settings.windowCycle)
        } header: {
            Text("Window Management")
        } footer: {
            Text("Search “left half”, “maximize”, “next display” and so on in the launcher. Give any of them a shortcut with ⌘K → Record Hotkey; they're listed under Settings → Shortcuts.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Scripts

    @ViewBuilder private var scriptsTab: some View {
        Section {
            ForEach(ScriptCommands.shared.folders(settings), id: \.self) { folder in
                HStack {
                    Image(systemName: "folder").foregroundStyle(.secondary)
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
        } header: {
            Text("Script Folders")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Scripts with Raycast-style “@raycast.title” comments become launcher commands (modes: fullOutput, compact, silent, inline; up to 3 arguments).")
                if Sandbox.isActive {
                    Text("The Mac App Store version runs scripts only from this folder, and they must be executable (chmod +x).")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Sync & Data

    @ViewBuilder private var syncTab: some View {
        SyncSettingsSection()
        Section {
            HStack {
                Button("Reset Search Ranking") { LauncherStore.shared.resetUsage(); cleared = "Ranking reset" }
                Button("Clear Calculator History") { LauncherStore.shared.clearCalcHistory(); cleared = "History cleared" }
                Spacer()
                Text(cleared).foregroundStyle(.secondary)
            }
        } header: {
            Text("Data")
        } footer: {
            Text("Ranking, aliases, favorites and hotkeys are stored on this Mac in ~/Library/Application Support/Toolbelt/launcher.sqlite.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: -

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
