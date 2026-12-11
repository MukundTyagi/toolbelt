import AppKit
import SwiftUI

/// Facts about the App Sandbox, which only the Mac App Store build runs in.
enum Sandbox {
    /// True when the process runs in the App Sandbox (the APP_STORE build).
    static let isActive: Bool = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil

    /// The user's real home folder. Inside the sandbox `NSHomeDirectory()` and
    /// `homeDirectoryForCurrentUser` point at the app's container instead.
    static let home: String = {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return String(cString: dir)
        }
        return NSHomeDirectory()
    }()

    static var homeURL: URL { URL(fileURLWithPath: home, isDirectory: true) }

    /// Expands a leading `~` to the real home folder (NSString's version
    /// expands it to the container inside the sandbox).
    static func expandTilde(_ path: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst(1) }
        return path
    }

    /// `path` with the real home folder shortened to `~`.
    static func abbreviate(_ path: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

/// Folders the user has let the sandboxed build read and write, kept as
/// security-scoped bookmarks and opened for the app's whole run.
///
/// Outside the sandbox every folder counts as granted, so callers can use it
/// unconditionally.
@MainActor
final class FolderAccess: ObservableObject {
    static let shared = FolderAccess()

    @Published private(set) var folders: [URL] = []

    private let key = "sandbox.folderBookmarks"
    private var open: [URL] = []

    private init() {
        guard Sandbox.isActive else { return }
        restore()
    }

    /// Resolves the saved bookmarks and starts accessing each folder.
    private func restore() {
        let saved = UserDefaults.standard.array(forKey: key) as? [Data] ?? []
        var fresh: [Data] = []
        for data in saved {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                                     relativeTo: nil, bookmarkDataIsStale: &stale) else { continue }
            guard url.startAccessingSecurityScopedResource() else { continue }
            open.append(url)
            if stale, let renewed = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                fresh.append(renewed)
            } else {
                fresh.append(data)
            }
        }
        UserDefaults.standard.set(fresh, forKey: key)
        folders = open
    }

    /// True when Toolbelt can read and write `url` (always, outside the sandbox).
    func covers(_ url: URL) -> Bool {
        guard Sandbox.isActive else { return true }
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return folders.contains { folder in
            let f = folder.standardizedFileURL.resolvingSymlinksInPath().path
            return path == f || path.hasPrefix(f.hasSuffix("/") ? f : f + "/")
        }
    }

    func covers(path: String) -> Bool { covers(URL(fileURLWithPath: path)) }

    /// Makes sure every URL is inside a granted folder, asking the user for one
    /// folder that holds them all when needed. Returns whether access is now in place.
    @discardableResult
    func ensureAccess(to urls: [URL], reason: String) -> Bool {
        guard Sandbox.isActive else { return true }
        let missing = urls.filter { !covers($0) }
        guard !missing.isEmpty else { return true }
        let suggestion = Self.commonFolder(of: missing)
        // Suggest the home folder when the files live inside it: one grant then covers everything.
        let start = suggestion.path.hasPrefix(Sandbox.home + "/") ? Sandbox.homeURL : suggestion
        _ = requestFolder(message: reason, startingAt: start)
        return missing.allSatisfy(covers)
    }

    /// Shows an open panel for a folder and keeps access to the one picked.
    @discardableResult
    func requestFolder(message: String, startingAt start: URL? = nil) -> URL? {
        guard Sandbox.isActive else { return nil }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "Allow Access"
        panel.message = message
        panel.directoryURL = start ?? Sandbox.homeURL
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        add(url)
        return url
    }

    func add(_ url: URL) {
        guard Sandbox.isActive, !folders.contains(url),
              let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        else { return }
        _ = url.startAccessingSecurityScopedResource()
        open.append(url)
        var saved = UserDefaults.standard.array(forKey: key) as? [Data] ?? []
        saved.append(data)
        UserDefaults.standard.set(saved, forKey: key)
        folders = open
    }

    func remove(_ url: URL) {
        guard let i = open.firstIndex(of: url) else { return }
        url.stopAccessingSecurityScopedResource()
        open.remove(at: i)
        var saved = UserDefaults.standard.array(forKey: key) as? [Data] ?? []
        if i < saved.count { saved.remove(at: i) }
        UserDefaults.standard.set(saved, forKey: key)
        folders = open
    }

    /// The deepest folder that contains every URL.
    static func commonFolder(of urls: [URL]) -> URL {
        let dirs = urls.map { $0.hasDirectoryPath ? $0 : $0.deletingLastPathComponent() }
        guard var parts = dirs.first?.standardizedFileURL.pathComponents else { return Sandbox.homeURL }
        for d in dirs.dropFirst() {
            let other = d.standardizedFileURL.pathComponents
            var n = 0
            while n < parts.count, n < other.count, parts[n] == other[n] { n += 1 }
            parts = Array(parts.prefix(n))
        }
        return URL(fileURLWithPath: NSString.path(withComponents: parts.isEmpty ? ["/"] : parts), isDirectory: true)
    }
}

extension FolderAccess {
    static let promptMessage = "Choose the folders Toolbelt may search and edit. Picking your home folder covers everything in it."

    /// A launcher row that asks for folder access (sandboxed build, nothing granted yet).
    static func promptSection() -> SearchSection {
        let item = SearchItem(id: "folder-access", title: "Allow Toolbelt to Search Your Files…",
                              subtitle: "Choose your home folder or the folders you want searched",
                              icon: .symbol("folder.badge.plus", .blue), kind: .info,
                              actions: [LauncherAction("Choose Folders…", symbol: "folder.badge.plus") { c in
                                  c.hide()
                                  guard FolderAccess.shared.requestFolder(message: promptMessage) != nil else { return }
                                  c.show()
                                  c.openFileSearch()
                              }])
        return SearchSection(title: "", items: [item])
    }
}

/// Settings list of the folders the sandboxed build may use.
struct FolderAccessList: View {
    @ObservedObject private var access = FolderAccess.shared
    var caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Folders Toolbelt can use")
            if access.folders.isEmpty {
                Text("None yet.").foregroundStyle(.secondary)
            }
            ForEach(access.folders, id: \.self) { url in
                HStack {
                    Image(systemName: "folder")
                    Text(Sandbox.abbreviate(url.path)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { access.remove(url) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Stop letting Toolbelt use this folder")
                }
            }
            Button("Add Folder…") { access.requestFolder(message: FolderAccess.promptMessage) }
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
    }
}
