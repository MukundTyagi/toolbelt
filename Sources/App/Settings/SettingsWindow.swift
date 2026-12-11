import AppKit
import ServiceManagement
import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general, shortcuts, features, menubar, filewheel, launcher, findertools, awake, permissions, about
    var id: String { rawValue }

    static let modules: [SettingsPane] = [.launcher, .filewheel, .findertools, .menubar, .awake]

    var title: String {
        switch self {
        case .general: return "General"
        case .shortcuts: return "Shortcuts"
        case .features: return "Features"
        case .menubar: return "Menu Bar"
        case .filewheel: return "File Wheel"
        case .launcher: return "Launcher"
        case .findertools: return "Finder Tools"
        case .awake: return "Keep Awake"
        case .permissions: return "Permissions"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .shortcuts: return "keyboard"
        case .features: return "slider.horizontal.3"
        case .menubar: return "menubar.rectangle"
        case .filewheel: return "circle.dashed"
        case .launcher: return "command"
        case .findertools: return "folder"
        case .awake: return "cup.and.saucer"
        case .permissions: return "hand.raised"
        case .about: return "info.circle"
        }
    }
}

/// Where the settings window is: which pane, and which launcher tab.
final class SettingsNavigation: ObservableObject {
    static let shared = SettingsNavigation()
    @Published var pane: SettingsPane = .general
    @Published var launcherTab: LauncherSettingsTab = .general

    func go(_ pane: SettingsPane, tab: LauncherSettingsTab? = nil) {
        self.pane = pane
        if let tab { launcherTab = tab }
    }
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let host: ModuleHost
    private let onShow: () -> Void
    private let navigation = SettingsNavigation.shared
    private static let autosaveName = "ToolbeltSettings"

    init(host: ModuleHost, onShow: @escaping () -> Void) {
        self.host = host
        self.onShow = onShow
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Toolbelt Settings"
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 740, height: 480)
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("unused") }

    func show(pane: SettingsPane? = nil) {
        if let pane { navigation.pane = pane }
        if let window, window.contentViewController == nil {
            let hosting = NSHostingController(rootView: SettingsRoot(host: host, navigation: navigation))
            hosting.sizingOptions = []   // the window keeps its own size, not the content's minimum
            hosting.sceneBridgingOptions = [.toolbars, .title]
            window.contentViewController = hosting
            if !window.setFrameUsingName(Self.autosaveName) || window.frame.width < 800 {
                window.setContentSize(NSSize(width: 880, height: 640))
                window.center()
            }
            window.setFrameAutosaveName(Self.autosaveName)
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        onShow()
    }

    func windowWillClose(_ notification: Notification) {
        Shortcuts.shared.resume()
    }
}

private struct SettingsRoot: View {
    @ObservedObject var host: ModuleHost
    @ObservedObject var navigation: SettingsNavigation
    @ObservedObject private var permissions = Permissions.shared
    @State private var query = ""

    var body: some View {
        NavigationSplitView {
            sidebar
                .searchable(text: $query, placement: .sidebar, prompt: "Search")
                .navigationSplitViewColumnWidth(min: 220, ideal: 230, max: 300)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(navigation.pane.title)
        }
        .onAppear { permissions.refresh() }
    }

    @ViewBuilder private var sidebar: some View {
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            List(selection: Binding(get: { navigation.pane }, set: { if let v = $0 { navigation.pane = v } })) {
                Section {
                    row(.general)
                    row(.shortcuts)
                    row(.features)
                }
                Section("Modules") {
                    ForEach(SettingsPane.modules) { pane in
                        let module = host.modules.first { $0.id == pane.rawValue }
                        row(pane, off: module.map { !host.isEnabled($0) } ?? false)
                    }
                }
                Section {
                    row(.permissions, badge: permissions.missingRequired)
                    row(.about)
                }
            }
            .listStyle(.sidebar)
        } else {
            SettingsSearchResults(query: query) { hit in
                navigation.go(hit.pane, tab: hit.tab)
                query = ""
            }
        }
    }

    @ViewBuilder
    private func row(_ pane: SettingsPane, off: Bool = false, badge: Int = 0) -> some View {
        let label = Label {
            Text(pane.title).lineLimit(1)
        } icon: {
            IconTile(symbol: pane.symbol)
        }
        .tag(pane)
        if off {
            label.badge(Text("Off"))
        } else if badge > 0 {
            label.badge(badge)
        } else {
            label
        }
    }

    @ViewBuilder private var detail: some View {
        switch navigation.pane {
        case .general: GeneralPane(host: host)
        case .shortcuts: ShortcutsPane(host: host)
        case .features: FeaturesPane(host: host)
        case .permissions: PermissionsView(permissions: .shared)
        case .about: AboutPane()
        default:
            if let module = host.modules.first(where: { $0.id == navigation.pane.rawValue }) {
                ModulePane(host: host, module: module, pane: navigation.pane)
            }
        }
    }
}

private struct ModulePane: View {
    @ObservedObject var host: ModuleHost
    let module: ToolModule
    let pane: SettingsPane

    var body: some View {
        Group {
            if host.isEnabled(module) {
                module.settingsView()
            } else {
                ContentUnavailableView {
                    Label("\(module.title) is off", systemImage: module.symbol)
                } description: {
                    Text(module.summary)
                } actions: {
                    Button("Turn On") { host.setEnabled(true, for: module) }
                }
            }
        }
        .id(host.revision)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: Binding(get: { host.isEnabled(module) }, set: { host.setEnabled($0, for: module) })) {
                    Text("Enabled")
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help(host.isEnabled(module) ? "Turn \(module.title) off" : "Turn \(module.title) on")
            }
        }
    }
}

// MARK: - General

private struct GeneralPane: View {
    @ObservedObject var host: ModuleHost
    @ObservedObject private var permissions = Permissions.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Startup") {
                Toggle(isOn: $launchAtLogin) {
                    Text("Open Toolbelt at login")
                    Text("Toolbelt lives in the menu bar and starts with your Mac.")
                }
                .onChange(of: launchAtLogin) { _, newValue in setLaunchAtLogin(newValue) }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }

            Section("Modules") {
                ForEach(SettingsPane.modules) { pane in
                    if let module = host.modules.first(where: { $0.id == pane.rawValue }) {
                        SettingRow(title: module.title, detail: module.summary) {
                            Button("Settings…") { SettingsNavigation.shared.go(pane) }
                                .buttonStyle(.borderless)
                            Toggle("", isOn: Binding(get: { host.isEnabled(module) }, set: { host.setEnabled($0, for: module) }))
                                .toggleStyle(.switch).labelsHidden()
                        }
                    }
                }
            }

            Section("Status") {
                LabeledContent("Permissions") {
                    if permissions.missingRequired == 0 {
                        Label("All set", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    } else {
                        HStack {
                            Label("\(permissions.missingRequired) needed", systemImage: "exclamationmark.circle.fill")
                                .foregroundStyle(.orange)
                            Button("Review…") { SettingsNavigation.shared.go(.permissions) }
                        }
                    }
                }
                LabeledContent("Shortcuts") {
                    let taken = Shortcuts.actions.filter { Shortcuts.shared.status($0.id) == .taken }
                    if taken.isEmpty {
                        Label("No conflicts", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                    } else {
                        HStack {
                            Label("\(taken.count) in use by other apps", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Button("Review…") { SettingsNavigation.shared.go(.shortcuts) }
                        }
                    }
                }
            }

            Section {
                HStack {
                    Button("Export Settings…") { SettingsData.export() }
                    Button("Import Settings…") { SettingsData.importFromFile() }
                    Spacer()
                    Button("Reset All Settings…", role: .destructive) { SettingsData.resetAll() }
                }
            } header: {
                Text("Your Settings")
            } footer: {
                Text("Export saves every Toolbelt setting and shortcut to a file you can import on another Mac. Snippets, notes, clipboard history and quicklinks aren't included; use Sync for those.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Text("Toolbelt \(AppVersion.display)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Quit Toolbelt") { NSApp.terminate(nil) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Couldn't update the login item: \(error.localizedDescription). Move Toolbelt to Applications and try again."
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

enum AppVersion {
    static var short: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }
    static var display: String { build.isEmpty ? short : "\(short) (\(build))" }
}
