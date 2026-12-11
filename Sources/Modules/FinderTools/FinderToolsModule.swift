import AppKit
import Combine
import FinderSync
import SwiftUI

/// Finder's right-click menu and toolbar, extended: New File, Copy To…,
/// Move To…, Copy Path, Open in Terminal and Compress, with copies that can
/// be paused, checked against the original, and resumed after a drive is
/// unplugged. The Finder Sync extension (ToolbeltFinder) only builds a
/// `toolbelt://finder?...` URL; the work happens here.
@MainActor
final class FinderToolsModule: ToolModule {
    let id = "findertools"
    let title = "Finder Tools"
    let symbol = "folder.badge.gearshape"
    let summary = "New File, Copy To, Move To, Copy Path, Terminal and Compress in Finder's menu, with copies you can pause and check."

    let settings = FinderToolsSettings.shared
    private(set) var isRunning = false
    private let openSettings: () -> Void

    init(openSettings: @escaping () -> Void) {
        self.openSettings = openSettings
        let queue = TransferQueue.shared
        queue.onLongRunning = { TransfersWindow.shared.show() }
        queue.onFinish = { job in FinderToolsModule.announce(job) }
    }

    func start() {
        isRunning = true
        let s = Shortcuts.shared
        s.bind("findertools.transfers") { TransfersWindow.shared.show(activate: true) }
        s.bind("findertools.copy-to") { Self.withFinderSelection { Self.copyOrMove($0, kind: .copy) } }
        s.bind("findertools.move-to") { Self.withFinderSelection { Self.copyOrMove($0, kind: .move) } }
        s.bind("findertools.copy-path") { Self.withFinderSelection { Self.copyPaths($0) } }
        s.bind("findertools.compress") { Self.withFinderSelection { Self.compress($0) } }
    }

    // Transfers already under way keep going; only new requests are refused.
    func stop() {
        isRunning = false
        for id in Self.shortcutIDs { Shortcuts.shared.unbind(id) }
    }

    static let shortcutIDs = ["findertools.transfers", "findertools.copy-to", "findertools.move-to",
                              "findertools.copy-path", "findertools.compress"]

    /// Reads Finder's selection off the main thread, then acts on it.
    private static func withFinderSelection(_ body: @escaping @MainActor ([URL]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let urls = FinderHitTester.finderSelection()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if urls.isEmpty { HUD.shared.failure("Nothing selected in Finder") } else { body(urls) }
                }
            }
        }
    }

    static let accessReason = "Finder Tools copies, moves and creates files where you ask, so Toolbelt needs access to that folder. Choose your home folder to use them anywhere inside it."

    // MARK: - Requests from the Finder extension

    /// `toolbelt://finder?action=copy-to&path=/a&path=/b&dir=/folder`
    func handle(_ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let action = items.first { $0.name == "action" }?.value ?? ""
        let paths = items.filter { $0.name == "path" }.compactMap(\.value).map { URL(fileURLWithPath: $0) }
        let dir = items.first { $0.name == "dir" }?.value.map { URL(fileURLWithPath: $0, isDirectory: true) }
        switch action {
        case "transfers":
            TransfersWindow.shared.show(activate: true)
            return
        case "settings":
            openSettings()
            return
        default:
            break
        }
        guard isRunning else {
            HUD.shared.failure("Finder Tools is off", detail: "Turn it on in Toolbelt Settings → Finder Tools.")
            return
        }
        switch action {
        case "copy-to": Self.copyOrMove(paths, kind: .copy)
        case "move-to": Self.copyOrMove(paths, kind: .move)
        case "compress": Self.compress(paths)
        case "copy-path": Self.copyPaths(paths.isEmpty ? dir.map { [$0] } ?? [] : paths)
        case "new-file": Self.create(in: folder(paths, dir), directory: false)
        case "new-folder": Self.create(in: folder(paths, dir), directory: true)
        case "terminal": Self.openTerminal(at: folder(paths, dir, preferSelectedFolder: true))
        default: Log.app.error("unknown finder action \(action, privacy: .public)")
        }
    }

    /// The folder an action applies to: a lone selected folder when asked, else the window's folder.
    private func folder(_ paths: [URL], _ dir: URL?, preferSelectedFolder: Bool = false) -> URL? {
        if preferSelectedFolder, paths.count == 1,
           (try? paths[0].resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map({ $0.isDirectory == true && $0.isPackage != true }) == true {
            return paths[0]
        }
        return dir ?? paths.first?.deletingLastPathComponent()
    }

    // MARK: - Copy / Move

    static func copyOrMove(_ sources: [URL], kind: TransferJob.Kind) {
        guard !sources.isEmpty else { return }
        guard FolderAccess.shared.ensureAccess(to: sources, reason: Self.accessReason) else { return deniedAccess() }
        let verb = kind == .move ? "Move" : "Copy"
        let what = sources.count == 1 ? "“\(sources[0].lastPathComponent)”" : "\(sources.count) items"

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "\(verb) Here"
        panel.message = "Choose where to \(verb.lowercased()) \(what)."
        panel.directoryURL = FinderToolsSettings.shared.lastDestination.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            ?? sources[0].deletingLastPathComponent()
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        FinderToolsSettings.shared.lastDestination = destination

        guard let conflicts = resolveConflicts(sources, in: destination, kind: kind) else { return }
        let job = TransferJob(kind: kind, sources: sources, destination: destination,
                              verify: FinderToolsSettings.shared.verifyCopies, conflicts: conflicts)
        TransferQueue.shared.enqueue(job)
    }

    /// Asks, Finder-style, about items whose names are already taken in the
    /// destination. Returns nil if the user stops.
    private static func resolveConflicts(_ sources: [URL], in destination: URL, kind: TransferJob.Kind) -> [String: ConflictChoice]? {
        let fm = FileManager.default
        let clashes = sources.filter { src in
            // Copying into the item's own folder makes "Name copy", as Duplicate does.
            src.deletingLastPathComponent().standardizedFileURL.path != destination.standardizedFileURL.path
                && fm.fileExists(atPath: destination.appendingPathComponent(src.lastPathComponent).path)
        }
        var choices: [String: ConflictChoice] = [:]
        var forAll: ConflictChoice?
        for (i, src) in clashes.enumerated() {
            if let forAll { choices[src.standardizedFileURL.path] = forAll; continue }
            let alert = NSAlert()
            alert.messageText = "An item named “\(src.lastPathComponent)” already exists in “\(destination.lastPathComponent)”."
            alert.informativeText = "Replacing it moves the existing item to the Trash."
            alert.addButton(withTitle: "Keep Both")
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Skip")
            alert.addButton(withTitle: "Stop")
            if clashes.count - i > 1 {
                alert.showsSuppressionButton = true
                alert.suppressionButton?.title = "Apply to all \(clashes.count - i) clashes"
            }
            NSApp.activate(ignoringOtherApps: true)
            let choice: ConflictChoice
            switch alert.runModal() {
            case .alertFirstButtonReturn: choice = .keepBoth
            case .alertSecondButtonReturn: choice = .replace
            case .alertThirdButtonReturn: choice = .skip
            default: return nil
            }
            choices[src.standardizedFileURL.path] = choice
            if alert.suppressionButton?.state == .on { forAll = choice }
        }
        return choices
    }

    // MARK: - Compress

    static func compress(_ sources: [URL]) {
        guard !sources.isEmpty else { return }
        guard FolderAccess.shared.ensureAccess(to: sources, reason: Self.accessReason) else { return deniedAccess() }
        let output = CompressOperation.outputURL(for: sources)
        TransferQueue.shared.enqueue(TransferJob(kind: .compress, sources: sources, destination: output, verify: false))
    }

    // MARK: - Small actions

    static func copyPaths(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        MiscEngine.copy(urls.map(\.path).joined(separator: "\n"))
        HUD.shared.success(urls.count == 1 ? "Copied path" : "Copied \(urls.count) paths",
                           detail: urls.count == 1 ? Sandbox.abbreviate(urls[0].path) : "")
    }

    static func create(in folder: URL?, directory: Bool) {
        guard let folder else { return }
        guard FolderAccess.shared.ensureAccess(to: [folder], reason: Self.accessReason) else { return deniedAccess() }
        let fm = FileManager.default
        let target: URL
        do {
            if directory {
                target = OutputNamer.uniqueItem(in: folder, named: "untitled folder")
                try fm.createDirectory(at: target, withIntermediateDirectories: false)
            } else {
                let name = FinderToolsSettings.shared.newFileName.trimmingCharacters(in: .whitespaces)
                target = OutputNamer.uniqueItem(in: folder, named: name.isEmpty ? "untitled.txt" : name)
                guard fm.createFile(atPath: target.path, contents: Data()) else {
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
        } catch {
            HUD.shared.failure(directory ? "Couldn't make a folder" : "Couldn't make a file", detail: error.localizedDescription)
            return
        }
        // Select it in Finder and start renaming, like Finder's own New Folder.
        NSWorkspace.shared.activateFileViewerSelecting([target])
        guard AXIsProcessTrusted() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else { return }
            let src = CGEventSource(stateID: .hidSystemState)
            for down in [true, false] {
                CGEvent(keyboardEventSource: src, virtualKey: 0x24, keyDown: down)?.post(tap: .cghidEventTap)
            }
        }
    }

    static func openTerminal(at folder: URL?) {
        guard let folder else { return }
        let id = FinderToolsSettings.shared.terminalBundleID
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                DispatchQueue.main.async {
                    HUD.shared.failure("Couldn't open the terminal", detail: error.localizedDescription)
                }
            }
        }
    }

    private static func deniedAccess() {
        HUD.shared.failure("Toolbelt can't use that folder yet",
                           detail: "Allow access to it (or your home folder) to use Finder Tools there.")
    }

    // MARK: - Finishing

    private static func announce(_ job: TransferJob) {
        switch job.state {
        case .done:
            if !job.warnings.isEmpty {
                HUD.shared.partial(job.doneTitle, detail: job.warnings.joined(separator: "\n"), reveal: job.results)
            } else if !TransfersWindow.shared.isVisible {
                HUD.shared.success(job.doneTitle, reveal: job.results)
            }
        case .failed(let why):
            TransfersWindow.shared.show()
            HUD.shared.failure("Couldn't finish: \(job.title.prefix(1).lowercased() + job.title.dropFirst())", detail: why)
        default:
            break
        }
    }

    // MARK: - Menu & settings

    func menuItems() -> [NSMenuItem] {
        guard !TransferQueue.shared.jobs.isEmpty else { return [] }
        let active = TransferQueue.shared.activeJobs.count
        let item = NSMenuItem(title: active > 0 ? "Show Transfers (\(active))" : "Show Transfers",
                              action: #selector(MenuTarget.transfers), keyEquivalent: "")
        item.target = menuTarget
        return [item]
    }

    private let menuTarget = MenuTarget()

    final class MenuTarget: NSObject {
        @MainActor @objc func transfers() { TransfersWindow.shared.show(activate: true) }
    }

    func settingsView() -> AnyView {
        AnyView(FinderToolsSettingsView(settings: settings))
    }
}

// MARK: - Settings

@MainActor
final class FinderToolsSettings: ObservableObject {
    static let shared = FinderToolsSettings()
    private let defaults = UserDefaults.standard

    @Published var verifyCopies: Bool { didSet { defaults.set(verifyCopies, forKey: "findertools.verify") } }
    @Published var terminalBundleID: String { didSet { defaults.set(terminalBundleID, forKey: "findertools.terminal") } }
    @Published var newFileName: String { didSet { defaults.set(newFileName, forKey: "findertools.newFileName") } }
    var lastDestination: URL? {
        get { defaults.string(forKey: "findertools.lastDestination").map { URL(fileURLWithPath: $0, isDirectory: true) } }
        set { defaults.set(newValue?.path, forKey: "findertools.lastDestination") }
    }

    private init() {
        defaults.register(defaults: ["findertools.verify": true, "findertools.terminal": "com.apple.Terminal",
                                     "findertools.newFileName": "untitled.txt"])
        verifyCopies = defaults.bool(forKey: "findertools.verify")
        terminalBundleID = defaults.string(forKey: "findertools.terminal") ?? "com.apple.Terminal"
        newFileName = defaults.string(forKey: "findertools.newFileName") ?? "untitled.txt"
    }

    /// Terminal apps that can open a folder, among those installed.
    static let terminals: [(id: String, name: String)] = [
        ("com.apple.Terminal", "Terminal"), ("com.googlecode.iterm2", "iTerm"), ("com.mitchellh.ghostty", "Ghostty"),
        ("dev.warp.Warp-Stable", "Warp"), ("net.kovidgoyal.kitty", "kitty"), ("org.alacritty", "Alacritty"),
        ("com.github.wez.wezterm", "WezTerm"),
    ]

    static var installedTerminals: [(id: String, name: String)] {
        terminals.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil }
    }
}

private struct FinderToolsSettingsView: View {
    @ObservedObject var settings: FinderToolsSettings
    @ObservedObject private var queue = TransferQueue.shared
    @State private var extensionOn = FIFinderSyncController.isExtensionEnabled
    private let poll = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("Finder extension") {
                HStack {
                    Image(systemName: extensionOn ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(extensionOn ? .green : .red)
                        .font(.title3)
                    VStack(alignment: .leading) {
                        Text(extensionOn ? "On" : "Off")
                        Text("Adds a Toolbelt submenu to Finder's right-click menu and a Toolbelt button for Finder's toolbar.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(extensionOn ? "Extension Settings…" : "Turn On…") {
                        FIFinderSyncController.showExtensionManagementInterface()
                    }
                }
                Text("To add the toolbar button, right-click Finder's toolbar, choose **Customize Toolbar…** and drag Toolbelt in.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Copying and moving") {
                Toggle(isOn: $settings.verifyCopies) {
                    VStack(alignment: .leading) {
                        Text("Check copies against the original")
                        Text("Reads every copied file back from the drive and compares checksums. Catches bad drives and cables; takes a little longer.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Copies on the same drive are instant clones and moves are renames. If a drive is unplugged mid-copy, the transfer waits and carries on when it's back.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(queue.activeJobs.isEmpty ? "No transfers running" : "\(queue.activeJobs.count) running")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Show Transfers") { TransfersWindow.shared.show(activate: true) }
                }
            }
            Section("Open in Terminal") {
                Picker("Terminal app", selection: $settings.terminalBundleID) {
                    ForEach(FinderToolsSettings.installedTerminals, id: \.id) { Text($0.name).tag($0.id) }
                }
            }
            Section("New File") {
                TextField("Name", text: $settings.newFileName)
                Text("New files are empty. Give the name an extension (like .md or .swift) to pick the kind.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onReceive(poll) { _ in extensionOn = FIFinderSyncController.isExtensionEnabled }
    }
}
