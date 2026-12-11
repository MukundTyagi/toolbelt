import AppKit
import SwiftUI

/// Finds screenshots by the text in them. Text is read on this Mac with Vision and kept in launcher.sqlite.
@MainActor
final class ScreenshotIndex: ObservableObject {
    static let shared = ScreenshotIndex()
    @Published private(set) var indexing = false
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    weak var controller: LauncherController?

    private static let ready: Bool = {
        LauncherStore.shared.exec("CREATE TABLE IF NOT EXISTS screenshots(path TEXT PRIMARY KEY, mtime REAL NOT NULL, text TEXT NOT NULL)")
        return true
    }()

    /// The folder macOS saves screenshots to (Screenshot app → Options), else the Desktop.
    nonisolated static var folder: URL {
        if let loc = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !loc.isEmpty {
            let path = Sandbox.expandTilde(loc)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { return URL(fileURLWithPath: path) }
        }
        return Sandbox.homeURL.appendingPathComponent("Desktop")
    }

    nonisolated static func isScreenshot(_ name: String) -> Bool {
        let n = name.lowercased()
        let ext = (n as NSString).pathExtension
        guard ["png", "jpg", "jpeg", "heic"].contains(ext) else { return false }
        return n.hasPrefix("screenshot") || n.hasPrefix("screen shot") || n.hasPrefix("cleanshot") || n.hasPrefix("bildschirmfoto")
            || n.hasPrefix("capture d") || n.hasPrefix("schermafbeelding") || n.hasPrefix("captura de pantalla")
    }

    /// Screenshot files with their modification dates, newest first.
    nonisolated static func files(in folder: URL = folder) -> [(path: String, mtime: Date)] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
        return urls.filter { isScreenshot($0.lastPathComponent) }.map { u in
            (u.path, (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }.sorted { $0.mtime > $1.mtime }
    }

    /// Reads text from screenshots that are new or changed; forgets deleted ones.
    func update(folder: URL? = nil) {
        let folder = folder ?? ScreenshotIndex.folder
        _ = Self.ready
        guard !indexing else { return }
        let files = Self.files(in: folder)
        var known: [String: Double] = [:]
        for r in LauncherStore.shared.query("SELECT path, mtime FROM screenshots") { if let p = r[0].text { known[p] = r[1].real ?? 0 } }
        let present = Set(files.map(\.path))
        for p in known.keys where !present.contains(p) && p.hasPrefix(folder.path) {
            LauncherStore.shared.exec("DELETE FROM screenshots WHERE path = ?", [.text(p)])
        }
        let todo = files.filter { abs((known[$0.path] ?? -1) - $0.mtime.timeIntervalSince1970) > 0.5 }
        guard !todo.isEmpty else { return }
        indexing = true
        done = 0
        total = todo.count
        Task.detached(priority: .utility) {
            for (i, f) in todo.enumerated() {
                let text = ImageText.recognize(path: f.path)
                await MainActor.run {
                    LauncherStore.shared.exec("INSERT OR REPLACE INTO screenshots(path, mtime, text) VALUES(?,?,?)",
                                              [.text(f.path), .real(f.mtime.timeIntervalSince1970), .text(text)])
                    ScreenshotIndex.shared.done = i + 1
                    if (i + 1) % 10 == 0 || i + 1 == todo.count { ScreenshotIndex.shared.controller?.refreshPage() }
                }
            }
            await MainActor.run { ScreenshotIndex.shared.indexing = false; ScreenshotIndex.shared.controller?.refreshPage() }
        }
    }

    /// Screenshots whose text or name contains every word of the query.
    static func search(_ q: String, limit: Int = 200) -> [(path: String, text: String, mtime: Date)] {
        _ = ready
        let words = q.lowercased().split(separator: " ").map(String.init)
        var sql = "SELECT path, text, mtime FROM screenshots"
        var args: [LauncherStore.Value] = []
        if !words.isEmpty {
            sql += " WHERE " + words.map { _ in "(lower(text) LIKE ? OR lower(path) LIKE ?)" }.joined(separator: " AND ")
            for w in words { args += [.text("%\(w)%"), .text("%\(w)%")] }
        }
        sql += " ORDER BY mtime DESC LIMIT \(limit)"
        return LauncherStore.shared.query(sql, args).compactMap { r in
            guard let p = r[0].text, FileManager.default.fileExists(atPath: p) else { return nil }
            return (p, r[1].text ?? "", Date(timeIntervalSince1970: r[2].real ?? 0))
        }
    }

    /// The line of OCR text around the first match, for the subtitle.
    static func snippet(_ text: String, query: String) -> String {
        guard let w = query.split(separator: " ").first.map(String.init),
              let line = text.split(separator: "\n").first(where: { $0.localizedCaseInsensitiveContains(w) }) else {
            return text.split(separator: "\n").first.map(String.init) ?? ""
        }
        return String(line)
    }
}

extension LauncherController {
    func openScreenshotSearch() {
        let idx = ScreenshotIndex.shared
        idx.controller = self
        idx.update()
        var page = LauncherPage(title: "Search Screenshots", placeholder: "Search text in screenshots…", icon: .symbol("camera.viewfinder", .teal),
                                kind: .list({ q in
            await MainActor.run {
                let results = ScreenshotIndex.search(q.trimmingCharacters(in: .whitespaces))
                var sections: [SearchSection] = []
                if !FolderAccess.shared.covers(ScreenshotIndex.folder) {
                    sections.append(SearchSection(title: "", items: [SearchItem(id: "shots:access", title: "Allow Toolbelt to Read Your Screenshots…",
                        subtitle: "Choose your Desktop, your screenshots folder or your home folder",
                        icon: .symbol("folder.badge.plus", .blue), kind: .info, actions: [
                            LauncherAction("Choose Folder…", symbol: "folder.badge.plus") { c in
                                c.hide()
                                guard FolderAccess.shared.requestFolder(message: "Toolbelt reads the text in your screenshots on this Mac so you can search them.",
                                                                        startingAt: ScreenshotIndex.folder) != nil else { return }
                                c.show()
                                c.openScreenshotSearch()
                            }])]))
                }
                if idx.indexing {
                    sections.append(SearchSection(title: "", items: [SearchItem(id: "shots:progress", title: "Reading text in screenshots… \(idx.done) of \(idx.total)",
                        icon: .symbol("text.viewfinder", .gray), kind: .info, actions: [])]))
                }
                let f = DateFormatter()
                f.dateStyle = .medium
                f.timeStyle = .short
                let items = results.map { r in
                    SearchItem(id: "file:" + r.path, title: q.isEmpty ? (r.path as NSString).lastPathComponent : ScreenshotIndex.snippet(r.text, query: q),
                               icon: .file(r.path), kind: .file, accessory: RelativeDateTimeFormatter().localizedString(for: r.mtime, relativeTo: Date()),
                               actions: [
                                   LauncherAction("Open", symbol: "photo") { c in NSWorkspace.shared.open(URL(fileURLWithPath: r.path)); c.hide() },
                                   LauncherAction("Copy Image", symbol: "doc.on.doc", shortcut: .cmdShift("c")) { c in
                                       if let img = NSImage(contentsOfFile: r.path) {
                                           NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([img]); c.showToast("Image copied")
                                       }
                                   },
                                   LauncherAction("Copy Text", symbol: "text.alignleft", shortcut: .cmd("t")) { c in c.copyToClipboard(r.text, label: "Screenshot text") },
                                   LauncherAction("Show in Finder", symbol: "folder", shortcut: .cmdReturn) { c in
                                       NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.path)]); c.hide()
                                   },
                                   LauncherAction("Ask AI About This Screenshot", symbol: "sparkles", shortcut: .cmd("j")) { c in
                                       c.hide()
                                       AIChatWindow.shared.open()
                                       AIChatWindow.shared.session.load(nil)
                                       AIChatWindow.shared.session.pendingAttachments = [r.path]
                                   },
                                   LauncherAction("Move to Trash", symbol: "trash", shortcut: .ctrlX, style: .destructive) { c in
                                       try? FileManager.default.trashItem(at: URL(fileURLWithPath: r.path), resultingItemURL: nil)
                                       c.refreshPage()
                                   },
                               ],
                               preview: ItemPreview(body: .image(path: r.path), metadata: [
                                   ("Name", (r.path as NSString).lastPathComponent), ("Taken", f.string(from: r.mtime)),
                                   ("Text", r.text.isEmpty ? "None found" : String(r.text.prefix(300))),
                               ]))
                }
                if items.isEmpty && !idx.indexing {
                    sections.append(SearchSection(title: "", items: [SearchItem(id: "shots:none",
                        title: q.isEmpty ? "No screenshots in \(ScreenshotIndex.folder.lastPathComponent)" : "No screenshots contain “\(q)”",
                        icon: .symbol("camera.viewfinder", .gray), kind: .info, actions: [])]))
                } else if !items.isEmpty {
                    sections.append(SearchSection(title: "Screenshots", items: items))
                }
                return sections
            }
        }))
        page.layout = .preview
        push(page)
    }
}
