import Cocoa
import FinderSync

/// Toolbelt's Finder Sync extension: a "Toolbelt" submenu in Finder's
/// right-click menu and a toolbar button. It does no file work itself (it is
/// sandboxed and can't touch the files); each item hands the selection to the
/// Toolbelt app through a `toolbelt://finder?...` URL. Copy Path is the
/// exception: it only needs the pasteboard, so it happens here instantly.
final class FinderSync: FIFinderSync {
    private var mountObservers: [NSObjectProtocol] = []

    override init() {
        super.init()
        watchEverything()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            mountObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.watchEverything()
            })
        }
    }

    /// Menus appear in every folder: the startup disk and each mounted drive.
    private func watchEverything() {
        var urls: Set<URL> = [URL(fileURLWithPath: "/")]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        urls.formUnion(volumes)
        FIFinderSyncController.default().directoryURLs = urls
    }

    // MARK: - Toolbar

    override var toolbarItemName: String { "Toolbelt" }
    override var toolbarItemToolTip: String { "Toolbelt: copy, move, new file, terminal and more" }
    override var toolbarItemImage: NSImage {
        NSImage(systemSymbolName: "wrench.and.screwdriver", accessibilityDescription: "Toolbelt") ?? NSImage()
    }

    // MARK: - Menus

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let selection = FIFinderSyncController.default().selectedItemURLs() ?? []
        switch menuKind {
        case .contextualMenuForItems:
            let menu = NSMenu(title: "")
            let parent = NSMenuItem(title: "Toolbelt", action: nil, keyEquivalent: "")
            parent.image = symbol("wrench.and.screwdriver")
            parent.submenu = itemsMenu(selection: selection, includeContainer: true)
            menu.addItem(parent)
            return menu
        case .contextualMenuForContainer:
            let menu = NSMenu(title: "")
            let parent = NSMenuItem(title: "Toolbelt", action: nil, keyEquivalent: "")
            parent.image = symbol("wrench.and.screwdriver")
            parent.submenu = containerMenu()
            menu.addItem(parent)
            return menu
        case .toolbarItemMenu:
            let menu = selection.isEmpty ? containerMenu() : itemsMenu(selection: selection, includeContainer: true)
            menu.addItem(item("Show Transfers", "arrow.left.arrow.right", #selector(showTransfers)))
            menu.addItem(item("Finder Tools Settings…", "gearshape", #selector(openSettings)))
            return menu
        default:
            return nil
        }
    }

    private func itemsMenu(selection: [URL], includeContainer: Bool) -> NSMenu {
        let menu = NSMenu(title: "Toolbelt")
        menu.addItem(item("Copy To…", "doc.on.doc", #selector(copyTo)))
        menu.addItem(item("Move To…", "folder", #selector(moveTo)))
        menu.addItem(item(selection.count > 1 ? "Copy Paths" : "Copy Path", "link", #selector(copyPath)))
        menu.addItem(item("Compress", "archivebox", #selector(compress)))
        let onlyFolder = selection.count == 1 && isFolder(selection[0])
        if onlyFolder {
            menu.addItem(item("Open in Terminal", "terminal", #selector(openTerminal)))
        }
        if includeContainer {
            // No separator: Finder draws one in an extension's submenu as a blank row.
            menu.addItem(item("New File", "doc.badge.plus", #selector(newFile)))
            menu.addItem(item("New Folder", "folder.badge.plus", #selector(newFolder)))
            if !onlyFolder { menu.addItem(item("Open Terminal Here", "terminal", #selector(openTerminalHere))) }
        }
        return menu
    }

    private func containerMenu() -> NSMenu {
        let menu = NSMenu(title: "Toolbelt")
        menu.addItem(item("New File", "doc.badge.plus", #selector(newFile)))
        menu.addItem(item("New Folder", "folder.badge.plus", #selector(newFolder)))
        menu.addItem(item("Open Terminal Here", "terminal", #selector(openTerminalHere)))
        menu.addItem(item("Copy Path", "link", #selector(copyFolderPath)))
        return menu
    }

    private func item(_ title: String, _ symbolName: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = symbol(symbolName)
        return item
    }

    private func symbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }

    private func isFolder(_ url: URL) -> Bool {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        if let v { return v.isDirectory == true && v.isPackage != true }
        return url.hasDirectoryPath
    }

    // MARK: - Actions

    @objc private func copyTo(_ sender: AnyObject?) { send("copy-to") }
    @objc private func moveTo(_ sender: AnyObject?) { send("move-to") }
    @objc private func compress(_ sender: AnyObject?) { send("compress") }
    @objc private func newFile(_ sender: AnyObject?) { send("new-file") }
    @objc private func newFolder(_ sender: AnyObject?) { send("new-folder") }
    @objc private func openTerminal(_ sender: AnyObject?) { send("terminal") }
    @objc private func openTerminalHere(_ sender: AnyObject?) { send("terminal", includeSelection: false) }
    @objc private func showTransfers(_ sender: AnyObject?) { send("transfers", includeSelection: false) }
    @objc private func openSettings(_ sender: AnyObject?) { send("settings", includeSelection: false) }

    @objc private func copyPath(_ sender: AnyObject?) {
        let urls = FIFinderSyncController.default().selectedItemURLs() ?? []
        copyToPasteboard(urls)
    }

    @objc private func copyFolderPath(_ sender: AnyObject?) {
        if let dir = FIFinderSyncController.default().targetedURL() { copyToPasteboard([dir]) }
    }

    private func copyToPasteboard(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let text = urls.map { $0.path }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Hands the request to the Toolbelt app (launching it if needed).
    private func send(_ action: String, includeSelection: Bool = true) {
        let controller = FIFinderSyncController.default()
        var components = URLComponents()
        components.scheme = "toolbelt"
        components.host = "finder"
        var query = [URLQueryItem(name: "action", value: action)]
        if let dir = controller.targetedURL() { query.append(URLQueryItem(name: "dir", value: dir.path)) }
        if includeSelection {
            for url in controller.selectedItemURLs() ?? [] { query.append(URLQueryItem(name: "path", value: url.path)) }
        }
        components.queryItems = query
        guard let url = components.url else { return }
        NSWorkspace.shared.open(url)
    }
}
