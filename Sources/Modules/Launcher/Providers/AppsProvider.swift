import AppKit

/// Installed applications, found by scanning the standard folders (works even
/// when Spotlight indexing is off). Rescanned in the background when stale.
final class AppsProvider: @unchecked Sendable {
    struct App: Hashable { let name: String; let path: String; let bundleID: String?; let extraKeywords: [String] }

    private let lock = NSLock()
    private var _apps: [App] = []
    private var lastScan = Date.distantPast
    private var scanning = false

    var apps: [App] { lock.lock(); defer { lock.unlock() }; return _apps }

    static let folders: [String] = [
        "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
        Sandbox.home + "/Applications", "/System/Library/CoreServices/Applications",
    ]
    static let extraApps = ["/System/Library/CoreServices/Finder.app"]
    /// Where an app keeps other apps it ships with (Xcode: Instruments, Simulator, …).
    static let bundledAppFolders = ["Contents/Applications", "Contents/Developer/Applications"]

    func refreshIfStale(force: Bool = false, completion: (@Sendable () -> Void)? = nil) {
        lock.lock()
        if scanning || (!force && Date().timeIntervalSince(lastScan) < 120) { lock.unlock(); return }
        scanning = true
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let found = Self.scan()
            lock.lock()
            _apps = found
            lastScan = Date()
            scanning = false
            lock.unlock()
            completion?()
        }
    }

    /// Synchronous first scan so the very first search has apps.
    func scanNowIfEmpty() {
        if apps.isEmpty {
            let found = Self.scan()
            lock.lock(); _apps = found; lastScan = Date(); lock.unlock()
        }
    }

    static func scan() -> [App] {
        let fm = FileManager.default
        var seen = Set<String>()
        var out: [App] = []
        var parentApp: String?
        func add(_ path: String) {
            guard path.hasSuffix(".app"), !seen.contains(path) else { return }
            seen.insert(path)
            let bundle = Bundle(path: path)
            let display = fm.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
            var keywords: [String] = []
            let fileName = (path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
            if fileName != display { keywords.append(fileName) }
            if let n = bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String, n != display { keywords.append(n) }
            if display == "System Settings" { keywords += ["preferences", "system preferences"] }
            if display == "Activity Monitor" { keywords += ["task manager"] }
            if display == "Terminal" { keywords += ["shell", "console"] }
            if display == "Simulator" { keywords += ["ios simulator", "iphone", "ipad"] }
            if let parent = parentApp { keywords.append(parent) }
            out.append(App(name: display, path: path, bundleID: bundle?.bundleIdentifier, extraKeywords: keywords))
            // Apps that ship inside this one, like Xcode's Simulator and Instruments.
            if parentApp == nil {
                for sub in bundledAppFolders {
                    let folder = (path as NSString).appendingPathComponent(sub)
                    guard let inner = try? fm.contentsOfDirectory(atPath: folder) else { continue }
                    parentApp = display
                    for i in inner where i.hasSuffix(".app") { add((folder as NSString).appendingPathComponent(i)) }
                    parentApp = nil
                }
            }
        }
        for folder in folders {
            guard let names = try? fm.contentsOfDirectory(atPath: folder) else { continue }
            for name in names {
                let path = (folder as NSString).appendingPathComponent(name)
                if name.hasSuffix(".app") { add(path) }
                else if !name.hasPrefix("."), folder.hasPrefix("/Applications") || folder.hasPrefix(Sandbox.home),
                        let inner = try? fm.contentsOfDirectory(atPath: path) {
                    // One level of subfolders ("/Applications/Microsoft Office/…").
                    for i in inner where i.hasSuffix(".app") { add((path as NSString).appendingPathComponent(i)) }
                }
            }
        }
        extraApps.forEach(add)
        // Hide ourselves and helper apps that make no sense to launch.
        return out.filter { $0.bundleID != Bundle.main.bundleIdentifier }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    @MainActor
    func items() -> [SearchItem] {
        apps.map { Self.item(for: $0) }
    }

    @MainActor
    static func item(for app: App) -> SearchItem {
        let url = URL(fileURLWithPath: app.path)
        let running = app.bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
        var actions: [LauncherAction] = [
            LauncherAction("Open Application", symbol: "arrow.up.forward.app") { _ in
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.openApplication(at: url, configuration: config)
            },
            LauncherAction("Show in Finder", symbol: "folder", shortcut: .cmdReturn) { _ in
                NSWorkspace.shared.activateFileViewerSelecting([url])
            },
            LauncherAction("Show Info in Finder", symbol: "info.circle", shortcut: .cmd("i")) { _ in
                FinderInfo.show(url)
            },
            LauncherAction("Show Package Contents", symbol: "shippingbox", shortcut: .cmdOpt("i")) { _ in
                NSWorkspace.shared.open(url.appendingPathComponent("Contents", isDirectory: true))
            },
            LauncherAction("Copy Path", symbol: "doc.on.doc", shortcut: .cmdShift("c")) { c in
                c.copyToClipboard(app.path, label: "Path")
            },
        ]
        if let running {
            actions.append(LauncherAction("Hide Application", symbol: "eye.slash", shortcut: .cmd("h")) { _ in running.hide() })
            actions.append(LauncherAction("Quit Application", symbol: "xmark.circle", shortcut: KeyShortcut(key: .char("q"), modifiers: [.command, .option])) { _ in
                running.terminate()
            })
            actions.append(LauncherAction("Force Quit Application", symbol: "exclamationmark.octagon", style: .destructive) { c in
                c.confirm(title: "Force quit \(app.name)?", message: "Unsaved changes in \(app.name) will be lost.", button: "Force Quit") {
                    running.forceTerminate()
                }
            })
        }
        return SearchItem(id: "app:" + (app.bundleID ?? app.path), title: app.name,
                          subtitle: running != nil ? "Running" : "",
                          icon: .file(app.path), kind: .app, keywords: app.extraKeywords,
                          actions: actions, appPath: app.path)
    }
}


/// Finder's Get Info window, through the Services menu entry Finder provides
/// (works in the sandbox, unlike scripting Finder).
enum FinderInfo {
    static func show(_ url: URL) {
        let board = NSPasteboard(name: NSPasteboard.Name("toolbelt.showinfo"))
        board.clearContents()
        board.writeObjects([url as NSURL])
        if !NSPerformService("Finder/Show Info", board) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}
