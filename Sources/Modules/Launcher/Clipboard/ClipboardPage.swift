import AppKit
import SwiftUI

extension LauncherController {
    static let clipboardFilters = ["All Types", "Text", "Images", "Files", "Links", "Colors", "Pinned"]

    func openClipboardHistory(query initial: String = "") {
        push(LauncherPage(title: "Clipboard History", placeholder: "Search copied text, links, images and files…",
                          icon: .symbol("doc.on.clipboard", .teal), kind: .list({ [weak self] q in
            guard let self else { return [] }
            return self.clipboardSections(q)
        }), initialQuery: initial, layout: .preview, filters: Self.clipboardFilters))
    }

    func clipboardSections(_ q: String) -> [SearchSection] {
        var entries = store.clipEntries()
        switch pageFilter {
        case "Text": entries = entries.filter { $0.kind == .text }
        case "Images": entries = entries.filter { $0.kind == .image }
        case "Files": entries = entries.filter { $0.kind == .file }
        case "Links": entries = entries.filter { $0.kind == .link }
        case "Colors": entries = entries.filter { $0.kind == .color }
        case "Pinned": entries = entries.filter(\.pinned)
        default: break
        }
        let words = q.lowercased().split(separator: " ").map(String.init)
        if !words.isEmpty {
            entries = entries.filter { e in
                let hay = [e.title ?? "", e.text, e.ocr ?? "", e.appName ?? "", e.kind.rawValue].joined(separator: " ").lowercased()
                return words.allSatisfy { hay.contains($0) }
            }
        }
        guard !entries.isEmpty else {
            let enabled = settings.clipboardEnabled
            return [SearchSection(title: "", items: [SearchItem(
                id: "clip-empty", title: q.isEmpty ? (enabled ? "Nothing copied yet" : "Clipboard history is off") : "No matches",
                subtitle: enabled ? "" : "Turn it on in Settings → Launcher",
                icon: .symbol("doc.on.clipboard", .gray), kind: .info, actions: [])])]
        }
        let cal = Calendar.current
        var groups: [(String, [SearchItem])] = []
        func add(_ title: String, _ item: SearchItem) {
            if let i = groups.firstIndex(where: { $0.0 == title }) { groups[i].1.append(item) } else { groups.append((title, [item])) }
        }
        let front = NSWorkspace.shared.frontmostApplication?.localizedName
        for e in entries.prefix(400) {
            let item = clipItem(e, frontApp: front)
            let group: String
            if e.pinned { group = "Pinned" }
            else if cal.isDateInToday(e.date) { group = "Today" }
            else if cal.isDateInYesterday(e.date) { group = "Yesterday" }
            else if e.date > Date().addingTimeInterval(-7 * 86400) { group = "This Week" }
            else { group = "Older" }
            add(group, item)
        }
        return groups.map { SearchSection(title: $0.0, items: $0.1) }
    }

    private func clipItem(_ e: ClipEntry, frontApp: String?) -> SearchItem {
        let history = ClipboardHistory.shared
        let icon: ItemIcon
        switch e.kind {
        case .text: icon = .symbol("text.alignleft", .gray)
        case .link: icon = .symbol("link", .blue)
        case .image: icon = .symbol("photo", .purple)
        case .file: icon = .file(String(e.text.split(separator: "\n").first ?? ""))
        case .color: icon = .image(Self.swatch(ColorParser.parse(e.text) ?? .gray))
        }

        var actions: [LauncherAction] = [
            LauncherAction(frontApp.map { "Paste to \($0)" } ?? "Paste", symbol: "doc.on.clipboard") { c in
                if history.write(e) { c.pasteClipboard() }
            },
            LauncherAction("Copy to Clipboard", symbol: "doc.on.doc", shortcut: .cmdReturn) { c in
                if history.write(e) { HUD.shared.success("Copied to Clipboard") }
            },
        ]
        if e.kind != .file, e.kind != .image || !(e.ocr ?? "").isEmpty {
            actions.append(LauncherAction("Paste as Plain Text", symbol: "textformat", shortcut: .shiftReturn) { c in
                if history.write(e, plainText: true) { c.pasteClipboard() }
            })
        }
        if e.kind == .link, let url = URL(string: e.text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            actions.append(LauncherAction("Open Link", symbol: "safari", shortcut: .cmd("o")) { _ in NSWorkspace.shared.open(url) })
        }
        for payload in ImageText.qrPayloads(in: e.ocr).prefix(2) {
            if let url = URL(string: payload), url.scheme != nil {
                actions.append(LauncherAction("Open QR Code Link", symbol: "qrcode", shortcut: .cmd("o")) { _ in NSWorkspace.shared.open(url) })
            }
            actions.append(LauncherAction("Copy QR Code Content", symbol: "qrcode") { c in c.copyToClipboard(payload, label: payload) })
        }
        if e.kind == .image, let ocr = e.ocr?.split(separator: "\n").filter({ !$0.hasPrefix("QR: ") }).joined(separator: "\n"), !ocr.isEmpty {
            actions.append(LauncherAction("Copy Text in Image", symbol: "text.viewfinder", shortcut: .cmdShift("t")) { c in c.copyToClipboard(ocr, label: ocr) })
        }
        if e.kind == .color, let color = ColorParser.parse(e.text) {
            actions.append(LauncherAction("Copy as HEX (\(color.hexString))", symbol: "number") { c in c.copyToClipboard(color.hexString, label: color.hexString) })
            actions.append(LauncherAction("Copy as RGB", symbol: "paintpalette") { c in c.copyToClipboard(color.rgbString, label: color.rgbString) })
        }
        if e.kind == .file {
            let paths = e.text.split(separator: "\n").map(String.init)
            actions.append(LauncherAction("Show in Finder", symbol: "folder", shortcut: .cmdShift("f")) { _ in
                NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
            })
            if let first = paths.first {
                actions.append(LauncherAction("Quick Look", symbol: "eye", shortcut: .cmd("y")) { c in c.quickLook(first) })
            }
        }
        if e.kind == .image, let path = e.meta["image"] {
            actions.append(LauncherAction("Quick Look", symbol: "eye", shortcut: .cmd("y")) { c in c.quickLook(path) })
            actions.append(LauncherAction("Save Image As…", symbol: "square.and.arrow.down", shortcut: .cmd("s")) { c in
                c.hide()
                Self.saveImage(path: path)
            })
        }
        actions.append(LauncherAction(e.pinned ? "Unpin" : "Pin", symbol: e.pinned ? "pin.slash" : "pin", shortcut: .cmdShift("p")) { c in
            c.store.setClipPinned(!e.pinned, id: e.id)
            c.refreshPage()
            c.showToast(e.pinned ? "Unpinned" : "Pinned")
        })
        actions.append(LauncherAction(e.title == nil ? "Rename…" : "Rename (\(e.title!))…", symbol: "pencil", shortcut: .cmd("r")) { c in
            c.push(LauncherPage(title: "Rename Entry", placeholder: "Name this entry", icon: icon,
                                kind: .input(hint: "Shown instead of the content. Leave empty to remove the name.") { text in
                c.store.setClipTitle(text, id: e.id)
                return text.isEmpty ? "Name removed" : "Renamed"
            }, initialQuery: e.title ?? ""))
        })
        actions.append(LauncherAction("Delete Entry", symbol: "trash", shortcut: .ctrlX, style: .destructive) { c in
            history.delete(e)
            c.refreshPage()
        })
        actions.append(LauncherAction("Delete All Entries…", symbol: "trash.slash",
                                      shortcut: KeyShortcut(key: .char("x"), modifiers: [.control, .shift]), style: .destructive) { c in
            c.confirm(title: "Delete all clipboard history?", message: "Pinned entries are kept. This can't be undone.", button: "Delete All") {
                history.deleteAll(keepPinned: true)
            }
        })

        return SearchItem(id: "clip:\(e.id)", title: e.displayTitle, icon: icon, kind: .clip,
                          accessory: Self.shortAge(e.date), actions: actions, preview: Self.clipPreview(e))
    }

    static func clipPreview(_ e: ClipEntry) -> ItemPreview {
        let body: ItemPreview.Body
        switch e.kind {
        case .text, .link: body = .text(e.text, monospaced: false)
        case .image: body = e.meta["image"].map { .image(path: $0) } ?? .none
        case .file: body = .file(String(e.text.split(separator: "\n").first ?? ""))
        case .color: body = ColorParser.parse(e.text).map { .color($0, e.text) } ?? .text(e.text, monospaced: true)
        }
        var meta: [(String, String)] = []
        if let app = e.appName { meta.append(("Application", app)) }
        let kindName: String = {
            switch e.kind {
            case .text: return e.meta["rich"] == "1" ? "Rich Text" : "Text"
            case .link: return "Link"
            case .image: return "Image"
            case .file: return e.text.contains("\n") ? "Files" : "File"
            case .color: return "Color"
            }
        }()
        meta.append(("Content type", kindName))
        switch e.kind {
        case .text, .link:
            let words = e.text.split { $0.isWhitespace || $0.isNewline }.count
            meta.append(("Characters", "\(e.text.count)"))
            meta.append(("Words", "\(words)"))
        case .image:
            if let w = e.meta["width"], let h = e.meta["height"] { meta.append(("Dimensions", "\(w) × \(h)")) }
            meta.append(("Size", ByteCountFormatter.string(fromByteCount: Int64(e.size), countStyle: .file)))
            if let ocr = e.ocr, !ocr.isEmpty { meta.append(("Text found", "\(ocr.split(separator: "\n").count) lines")) }
        case .file:
            meta.append(("Path", e.text.split(separator: "\n").first.map { String($0).replacingOccurrences(of: NSHomeDirectory(), with: "~") } ?? ""))
        case .color:
            if let c = ColorParser.parse(e.text) { meta.append(("HEX", c.hexString)); meta.append(("RGB", c.rgbString)) }
        }
        if e.copies > 1 { meta.append(("Times copied", "\(e.copies)")) }
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        meta.append(("Copied", df.string(from: e.date)))
        if abs(e.firstDate.timeIntervalSince(e.date)) > 60 { meta.append(("First copied", df.string(from: e.firstDate))) }
        return ItemPreview(body: body, metadata: meta)
    }

    static func shortAge(_ date: Date) -> String {
        let s = Date().timeIntervalSince(date)
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86400 { return "\(Int(s / 3600))h" }
        if s < 86400 * 30 { return "\(Int(s / 86400))d" }
        let f = DateFormatter()
        f.dateFormat = "d MMM"
        return f.string(from: date)
    }

    static func swatch(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 24, height: 24), flipped: false) { r in
            let path = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)
            color.setFill(); path.fill()
            NSColor.white.withAlphaComponent(0.3).setStroke(); path.lineWidth = 1; path.stroke()
            return true
        }
    }

    static func saveImage(path: String) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Clipboard Image.png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let url = panel.url,
              let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, cg, nil)
        if CGImageDestinationFinalize(dest) { HUD.shared.success("Saved", detail: url.lastPathComponent) }
    }

    /// Hides the launcher and presses ⌘V in the app underneath.
    func pasteClipboard() {
        hide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { KeyboardHub.postPaste() }
    }
}

// MARK: - Widget (last few copies)

@MainActor
final class ClipboardWidget: LauncherWidget {
    private var seenRevision = -1
    private var entries: [ClipEntry] = []

    init() { super.init(id: "clipboard", title: "Clipboard", symbol: "doc.on.clipboard") }
    override var refreshInterval: TimeInterval { 1 }
    override var primaryTitle: String { "Open Clipboard History" }

    override func refresh() async {
        let rev = ClipboardHistory.shared.revision
        guard rev != seenRevision || entries.isEmpty else { return }
        seenRevision = rev
        entries = LauncherStore.shared.recentClips(limit: 3)
        if entries.isEmpty {
            template = .empty(symbol: "doc.on.clipboard", message: "Nothing copied yet", hint: "Copies show up here")
            return
        }
        template = .list(entries.enumerated().map { i, e in
            let symbol: String = ["text": "text.alignleft", "link": "link", "image": "photo", "file": "doc", "color": "paintpalette"][e.kind.rawValue] ?? "doc"
            return WItem(id: "\(e.id)", title: e.displayTitle, subtitle: "", accessory: "⌘\(i + 1)", symbol: symbol)
        }, tiles: false)
    }

    override func primary(_ c: LauncherController) { c.openClipboardHistory() }

    override func activateItem(_ index: Int, _ c: LauncherController) -> Bool {
        guard let e = entries[safe: index], ClipboardHistory.shared.write(e) else { return false }
        c.pasteClipboard()
        return true
    }

    override func actions(_ c: LauncherController) -> [LauncherAction] {
        guard let e = entries.first else { return [] }
        return [LauncherAction("Paste Latest", symbol: "doc.on.clipboard", shortcut: .cmdReturn) { c in
            if ClipboardHistory.shared.write(e) { c.pasteClipboard() }
        }]
    }
}
