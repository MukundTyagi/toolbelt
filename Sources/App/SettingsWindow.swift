import AppKit
import ServiceManagement
import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general, menubar, filewheel, launcher, findertools, permissions
    var id: String { rawValue }
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let host: ModuleHost
    private let onShow: () -> Void
    private let selection = SettingsSelection()

    init(host: ModuleHost, onShow: @escaping () -> Void) {
        self.host = host
        self.onShow = onShow
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Toolbelt"
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 680, height: 460)
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("unused") }

    func show(pane: SettingsPane? = nil) {
        if let pane { selection.pane = pane }
        if window?.contentViewController == nil {
            window?.contentViewController = NSHostingController(rootView: SettingsRoot(host: host, selection: selection))
            window?.setContentSize(NSSize(width: 760, height: 560))
            window?.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        onShow()
    }
}

final class SettingsSelection: ObservableObject {
    @Published var pane: SettingsPane = .general
}

private struct SettingsRoot: View {
    @ObservedObject var host: ModuleHost
    @ObservedObject var selection: SettingsSelection

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { selection.pane }, set: { if let v = $0 { selection.pane = v } })) {
                Label("General", systemImage: "gearshape").tag(SettingsPane.general)
                Section("Modules") {
                    ForEach(host.modules, id: \.id) { module in
                        Label(module.title, systemImage: module.symbol)
                            .tag(SettingsPane(rawValue: module.id) ?? .general)
                    }
                }
                Label("Permissions", systemImage: "lock.shield").tag(SettingsPane.permissions)
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var detail: some View {
        switch selection.pane {
        case .general:
            GeneralSettingsView(host: host)
        case .permissions:
            PermissionsView(permissions: .shared)
        default:
            if let module = host.modules.first(where: { $0.id == selection.pane.rawValue }) {
                ModulePane(host: host, module: module)
            }
        }
    }
}

private struct ModulePane: View {
    @ObservedObject var host: ModuleHost
    let module: ToolModule

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: module.symbol)
                    .font(.title2)
                    .frame(width: 36, height: 36)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(module.title).font(.title3.weight(.semibold))
                    Text(module.summary).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Enabled", isOn: Binding(get: { host.isEnabled(module) },
                                                set: { host.setEnabled($0, for: module) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            Divider()
            if host.isEnabled(module) {
                module.settingsView()
            } else {
                ContentUnavailableView("\(module.title) is off", systemImage: module.symbol,
                                       description: Text("Turn it on with the switch above."))
            }
        }
        .id(host.revision)
    }
}

private struct GeneralSettingsView: View {
    @ObservedObject var host: ModuleHost
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Toolbelt") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in setLaunchAtLogin(newValue) }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }
            Section("Modules") {
                ForEach(host.modules, id: \.id) { module in
                    Toggle(isOn: Binding(get: { host.isEnabled(module) }, set: { host.setEnabled($0, for: module) })) {
                        Label {
                            VStack(alignment: .leading) {
                                Text(module.title)
                                Text(module.summary).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: module.symbol)
                        }
                    }
                }
            }
            #if APP_STORE
            // App Store rule 3.1.1: no links to outside payments (tips included) in the app.
            Section("About") {
                HStack {
                    Text("Toolbelt is open source")
                    Spacer()
                    Button("View on GitHub") { NSWorkspace.shared.open(Links.repository) }
                }
            }
            #else
            Section("Support Toolbelt") {
                HStack {
                    VStack(alignment: .leading) {
                        Text("Toolbelt is free and open source")
                        Text("Buy me a coffee if it saves you time.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("View on GitHub") { NSWorkspace.shared.open(Links.repository) }
                    Button { NSWorkspace.shared.open(Links.support) } label: {
                        Label("Buy Me a Coffee", systemImage: "cup.and.saucer.fill")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            #endif
            Section {
                HStack {
                    Text("Toolbelt \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                        .foregroundStyle(.secondary)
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
            loginError = "Couldn't update login item: \(error.localizedDescription). Move Toolbelt to Applications and try again."
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

struct PermissionsView: View {
    @ObservedObject var permissions: Permissions

    var body: some View {
        Form {
            Section {
                Text("The file wheel reads the Finder item under your pointer and listens for the fn key. macOS asks you to allow both once.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Required for the file wheel") {
                row(title: "Accessibility",
                    detail: "Find the file under the pointer in Finder and on the Desktop.",
                    granted: permissions.accessibility,
                    action: permissions.requestAccessibility)
                row(title: "Input Monitoring",
                    detail: "Notice when you hold or tap the fn key.",
                    granted: permissions.inputMonitoring,
                    action: permissions.requestInputMonitoring)
            }
            Section("Optional, for launcher widgets") {
                row(title: "Calendar",
                    detail: "Show your next events in the launcher's Schedule and Next Event widgets.",
                    granted: permissions.calendar,
                    action: permissions.requestCalendar)
                row(title: "Location",
                    detail: "Local weather (otherwise your city setting or time zone is used).",
                    granted: permissions.location,
                    action: permissions.requestLocation)
            }
            if Sandbox.isActive {
                Section("Files") {
                    FolderAccessList(caption: "The File Wheel and file search work inside these folders. Your home folder covers everything in it.")
                }
            }
            Section("Tip") {
                HStack(alignment: .top) {
                    Text("If tapping fn opens the emoji picker or dictation, set **Keyboard → Press 🌐 key to → Do Nothing**, or use the hold-fn trigger (default), which leaves a quick tap alone.")
                        .font(.callout)
                    Spacer()
                    Button("Keyboard Settings…") { permissions.openKeyboardSettings() }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { permissions.refresh() }
    }

    private func row(title: String, detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(granted ? .green : .red)
                .font(.title3)
            VStack(alignment: .leading) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button("Allow…", action: action)
            } else {
                Text("Allowed").foregroundStyle(.secondary)
            }
        }
    }
}
