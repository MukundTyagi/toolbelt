import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Storage

struct Note: Identifiable, Equatable {
    var id: Int
    var body: String
    var created: Date
    var updated: Date
    var deleted: Date?
    /// 0–9: opens with ⌘<pin> in the notes window.
    var pin: Int?
    /// "yyyy-MM-dd" for daily notes.
    var day: String?

    var title: String {
        for line in body.split(separator: "\n", omittingEmptySubsequences: true) {
            let t = line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#>-*[] ")).trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { return t.count > 80 ? String(t.prefix(80)) + "…" : t }
        }
        return "Empty Note"
    }
    var preview: String {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: true).dropFirst()
        return lines.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
    var words: Int { Note.wordCount(body) }
    /// Words with at least one letter or digit, so Markdown marks (#, -, >) don't count.
    static func wordCount(_ s: String) -> Int {
        s.split { $0.isWhitespace || $0.isNewline }.filter { $0.contains { $0.isLetter || $0.isNumber } }.count
    }
}

enum NoteStore {
    private static var db: LauncherStore { .shared }
    private static let ready: Bool = {
        LauncherStore.shared.exec("""
        CREATE TABLE IF NOT EXISTS notes(id INTEGER PRIMARY KEY, body TEXT NOT NULL, created REAL NOT NULL, updated REAL NOT NULL,
            deleted REAL, pin INTEGER, day TEXT)
        """)
        // Recently deleted notes are kept for 30 days.
        LauncherStore.shared.exec("DELETE FROM notes WHERE deleted IS NOT NULL AND deleted < ?", [.real(Date().addingTimeInterval(-30 * 86400).timeIntervalSince1970)])
        return true
    }()
    static var revision = 0
    private static func changed() {
        revision += 1
        NotificationCenter.default.post(name: .notesChanged, object: nil)
    }

    private static func note(_ r: [LauncherStore.Value]) -> Note {
        Note(id: r[0].int ?? 0, body: r[1].text ?? "", created: Date(timeIntervalSince1970: r[2].real ?? 0),
             updated: Date(timeIntervalSince1970: r[3].real ?? 0), deleted: r[4].real.map { Date(timeIntervalSince1970: $0) },
             pin: r[5].int, day: r[6].text)
    }
    private static let cols = "id, body, created, updated, deleted, pin, day"

    static func all(deleted: Bool = false, search: String = "") -> [Note] {
        _ = ready
        let where_ = deleted ? "deleted IS NOT NULL" : "deleted IS NULL"
        if search.isEmpty {
            return db.query("SELECT \(cols) FROM notes WHERE \(where_) ORDER BY updated DESC").map(note)
        }
        return db.query("SELECT \(cols) FROM notes WHERE \(where_) AND body LIKE ? ORDER BY updated DESC", [.text("%\(search)%")]).map(note)
    }

    static func get(_ id: Int) -> Note? {
        _ = ready
        return db.query("SELECT \(cols) FROM notes WHERE id = ?", [.int(Int64(id))]).first.map(note)
    }

    static func create(_ body: String = "", day: String? = nil) -> Note {
        _ = ready
        let now = Date().timeIntervalSince1970
        db.exec("INSERT INTO notes(body, created, updated, day) VALUES(?,?,?,?)", [.text(body), .real(now), .real(now), .opt(day)])
        let id = db.query("SELECT last_insert_rowid()").first?.first?.int ?? 0
        changed()
        return get(id)!
    }

    static func save(id: Int, body: String) {
        db.exec("UPDATE notes SET body = ?, updated = ? WHERE id = ?", [.text(body), .real(Date().timeIntervalSince1970), .int(Int64(id))])
        changed()
    }

    static func setPin(_ pin: Int?, for id: Int) {
        if let pin { db.exec("UPDATE notes SET pin = NULL WHERE pin = ?", [.int(Int64(pin))]) }
        db.exec("UPDATE notes SET pin = ? WHERE id = ?", [pin.map { .int(Int64($0)) } ?? .null, .int(Int64(id))])
        changed()
    }

    static func pinned(_ pin: Int) -> Note? {
        _ = ready
        return db.query("SELECT \(cols) FROM notes WHERE pin = ? AND deleted IS NULL", [.int(Int64(pin))]).first.map(note)
    }

    static func trash(_ id: Int) {
        db.exec("UPDATE notes SET deleted = ?, pin = NULL WHERE id = ?", [.real(Date().timeIntervalSince1970), .int(Int64(id))])
        changed()
    }
    static func restore(_ id: Int) { db.exec("UPDATE notes SET deleted = NULL WHERE id = ?", [.int(Int64(id))]); changed() }
    static func deleteForever(_ id: Int) { db.exec("DELETE FROM notes WHERE id = ?", [.int(Int64(id))]); changed() }
    static func emptyTrash() { db.exec("DELETE FROM notes WHERE deleted IS NOT NULL"); changed() }

    static func todayKey(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// Today's daily note, created with a dated heading when missing.
    static func daily() -> Note {
        _ = ready
        let key = todayKey()
        if let n = db.query("SELECT \(cols) FROM notes WHERE day = ? AND deleted IS NULL", [.text(key)]).first.map(note) { return n }
        let f = DateFormatter()
        f.dateStyle = .full
        return create("# \(f.string(from: Date()))\n\n", day: key)
    }

    /// Writes each note as a Markdown file into `folder`. Returns how many.
    static func export(_ notes: [Note], to folder: URL) -> Int {
        var used = Set<String>(), n = 0
        for note in notes {
            var base = note.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            if base.isEmpty { base = "Note" }
            var name = base, i = 2
            while used.contains(name.lowercased()) { name = "\(base) \(i)"; i += 1 }
            used.insert(name.lowercased())
            let url = folder.appendingPathComponent(name + ".md")
            if (try? note.body.write(to: url, atomically: true, encoding: .utf8)) != nil {
                try? FileManager.default.setAttributes([.modificationDate: note.updated, .creationDate: note.created], ofItemAtPath: url.path)
                n += 1
            }
        }
        return n
    }
}

extension Notification.Name {
    static let notesChanged = Notification.Name("toolbelt.notesChanged")
}

// MARK: - Window

@MainActor
final class NotesWindow: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = NotesWindow()
    private var panel: NSPanel?
    private var keyMonitor: Any?
    @Published var current: Note?
    @Published var showList = false
    @Published var preview = false
    @AppStorage("notes.floating") var floating = true { didSet { panel?.level = floating ? .floating : .normal } }

    func open(_ note: Note? = nil) {
        if let note { select(note) } else if current == nil || NoteStore.get(current!.id)?.deleted != nil {
            select(NoteStore.all().first ?? NoteStore.create())
        }
        show()
    }

    func newNote(_ body: String = "") { select(NoteStore.create(body)); preview = false; show() }
    func openDaily() { select(NoteStore.daily()); preview = false; show() }

    func select(_ n: Note) {
        if let old = current, old.id != n.id {
            // After the editor's pending save (0.4 s) has landed.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.current?.id != old.id else { return }
                self.discardIfBlank(old.id)
            }
        }
        current = NoteStore.get(n.id) ?? n
    }

    /// Notes left with no text are thrown away rather than piling up in the list.
    private func discardIfBlank(_ id: Int) {
        guard let n = NoteStore.get(id), n.deleted == nil, n.pin == nil,
              n.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        NoteStore.deleteForever(id)
    }

    var isOpen: Bool { panel?.isVisible == true }

    private func show() {
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 520),
                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.titlebarAppearsTransparent = true
            p.titleVisibility = .hidden
            p.isFloatingPanel = true
            p.becomesKeyOnlyIfNeeded = false
            p.hidesOnDeactivate = false
            p.level = floating ? .floating : .normal
            p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            p.isReleasedWhenClosed = false
            p.title = "Notes"
            p.minSize = NSSize(width: 320, height: 260)
            let host = NSHostingController(rootView: NotesView(window: self))
            host.sizingOptions = [.minSize]   // SwiftUI sets the minimum only; it mustn't shrink the window
            p.contentViewController = host
            p.setContentSize(NSSize(width: 460, height: 520))
            p.restoreFrame(named: "ToolbeltNotes", minimum: NSSize(width: 340, height: 280))
            p.delegate = self
            panel = p
        }
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
        installKeys()
    }

    func close() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        if let c = current {
            // Let the editor's pending save land first, then drop the note if it's still blank.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.panel?.isVisible != true else { return }
                self.discardIfBlank(c.id)
                if NoteStore.get(c.id) == nil { self.current = nil }
            }
        }
    }

    /// ⌘0–9 opens pinned notes, ⌘N new, ⌘D daily, ⌘L list, ⌘⇧P preview.
    private func installKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.window === self.panel else { return e }
            let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
            let ch = e.charactersIgnoringModifiers?.lowercased() ?? ""
            if mods == .command, let d = Int(ch), (0...9).contains(d) {
                if let n = NoteStore.pinned(d) { self.select(n); self.preview = false } else { NSSound.beep() }
                return nil
            }
            if mods == .command && ch == "n" { self.newNote(); return nil }
            if mods == .command && ch == "d" { self.openDaily(); return nil }
            if mods == .command && ch == "l" { self.showList.toggle(); return nil }
            if mods == [.command, .shift] && ch == "p" { self.preview.toggle(); return nil }
            if mods == .command && ch == "w" { self.close(); return nil }
            return e
        }
    }

    func exportCurrent() {
        guard let n = current else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = n.title + ".md"
        if panel.runModal() == .OK, let url = panel.url { try? n.body.write(to: url, atomically: true, encoding: .utf8) }
    }

    static func exportAll() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let n = NoteStore.export(NoteStore.all(), to: url)
        HUD.shared.success("Exported \(n) note\(n == 1 ? "" : "s")", reveal: [url])
    }
}

struct NotesView: View {
    @ObservedObject var window: NotesWindow
    @State private var text = ""
    @State private var notes: [Note] = []
    @State private var search = ""
    @State private var saveTask: DispatchWorkItem?

    var body: some View {
        HStack(spacing: 0) {
            if window.showList {
                list.frame(width: 190)
                Divider()
            }
            VStack(spacing: 0) {
                toolbar
                if window.preview {
                    ScrollView { MarkdownView(text: text).padding(18) }
                } else {
                    MarkdownEditor(text: $text).padding(.horizontal, 10)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text(verbatim: "Start writing. Markdown works: # heading, - list, **bold**, `code`.")
                                    .font(.system(size: 14)).foregroundStyle(.tertiary)
                                    .padding(.leading, 21).padding(.top, 10).allowsHitTesting(false)
                            }
                        }
                }
                footer
            }
        }
        .background(VisualEffect(material: .popover))
        .onAppear { load() }
        .onChange(of: window.current?.id) { _, _ in load() }
        .onChange(of: text) { _, new in scheduleSave(new) }
        .onReceive(NotificationCenter.default.publisher(for: .notesChanged)) { _ in notes = NoteStore.all(search: search) }
        .onChange(of: search) { _, _ in notes = NoteStore.all(search: search) }
    }

    private func load() {
        flush()
        text = window.current?.body ?? ""
        notes = NoteStore.all(search: search)
    }

    private func scheduleSave(_ value: String) {
        guard let id = window.current?.id, value != window.current?.body else { return }
        saveTask?.cancel()
        let work = DispatchWorkItem { NoteStore.save(id: id, body: value); window.current?.body = value }
        saveTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func flush() {
        if let t = saveTask, !t.isCancelled { t.perform(); t.cancel() }
        saveTask = nil
    }

    private var toolbar: some View {
        HStack(spacing: 14) {
            Spacer().frame(width: 60) // traffic lights
            Button { window.showList.toggle() } label: { Image(systemName: "sidebar.left") }.help("Notes list (⌘L)")
            Spacer()
            Text(window.current?.title ?? "").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Button { window.preview.toggle() } label: { Image(systemName: window.preview ? "pencil" : "eye") }.help("Preview (⇧⌘P)")
            Menu {
                Button("New Note") { window.newNote() }
                Button("Daily Note") { window.openDaily() }
                Divider()
                if let n = window.current {
                    Menu("Pin to Shortcut") {
                        ForEach(0..<10) { i in
                            Button((n.pin == i ? "✓ " : "") + "⌘\(i)" + (NoteStore.pinned(i).map { $0.id == n.id ? "" : " (\($0.title))" } ?? "")) {
                                NoteStore.setPin(n.pin == i ? nil : i, for: n.id); window.select(n)
                            }
                        }
                    }
                    Button("Copy as Markdown") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
                    Button("Export…") { flush(); window.exportCurrent() }
                }
                Button("Export All Notes…") { flush(); NotesWindow.exportAll() }
                Toggle("Keep on Top", isOn: $window.floating)
                Divider()
                if let n = window.current {
                    Button("Delete Note", role: .destructive) {
                        flush()
                        NoteStore.trash(n.id)
                        window.select(NoteStore.all().first ?? NoteStore.create())
                    }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 34)
    }

    private var footer: some View {
        HStack {
            if let p = window.current?.pin { Text("⌘\(p)").font(.system(size: 11, weight: .medium)) }
            Spacer()
            Text("\(Note.wordCount(text)) words")
        }
        .font(.system(size: 11)).foregroundStyle(.tertiary)
        .padding(.horizontal, 14).padding(.vertical, 6)
    }

    private var list: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 34)
            TextField("Search", text: $search).textFieldStyle(.roundedBorder).padding(.horizontal, 8).padding(.bottom, 6)
            List(notes, selection: Binding(get: { window.current?.id }, set: { id in
                if let id, let n = notes.first(where: { $0.id == id }) { flush(); window.select(n) }
            })) { n in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(n.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                        Spacer()
                        if let p = n.pin { Text("⌘\(p)").font(.system(size: 10)).foregroundStyle(.secondary) }
                    }
                    Text(n.updated.formatted(.relative(presentation: .named))).font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                .tag(n.id)
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
    }
}

/// Plain-text Markdown editing with light styling for headings, emphasis, code and lists.
struct MarkdownEditor: NSViewRepresentable {
    @Binding var text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        let tv = scroll.documentView as! NSTextView
        tv.delegate = context.coordinator
        tv.drawsBackground = false
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.textContainerInset = NSSize(width: 6, height: 10)
        tv.font = MarkdownEditor.body
        Theme.style(editor: tv)
        tv.string = text
        MarkdownEditor.highlight(tv)
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let tv = scroll.documentView as! NSTextView
        if tv.string != text {
            tv.string = text
            MarkdownEditor.highlight(tv)
            tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownEditor
        init(_ p: MarkdownEditor) { parent = p }
        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            MarkdownEditor.highlight(tv)
            parent.text = tv.string
        }
        /// Continues bullet and numbered lists on ↵.
        func textView(_ tv: NSTextView, doCommandBy sel: Selector) -> Bool {
            guard sel == #selector(NSResponder.insertNewline(_:)) else { return false }
            let s = tv.string as NSString
            let lineRange = s.lineRange(for: NSRange(location: tv.selectedRange().location, length: 0))
            let line = s.substring(with: lineRange).trimmingCharacters(in: .newlines)
            let indent = String(line.prefix { $0 == " " || $0 == "\t" })
            let body = line.dropFirst(indent.count)
            var marker: String?
            for m in ["- [ ] ", "- [x] ", "- ", "* "] where body.hasPrefix(m) { marker = m == "- [x] " ? "- [ ] " : m; break }
            if marker == nil, let dot = body.firstIndex(of: "."), let n = Int(body[..<dot]), body[body.index(after: dot)...].hasPrefix(" ") { marker = "\(n + 1). " }
            guard let marker else { return false }
            if body.trimmingCharacters(in: .whitespaces) == marker.trimmingCharacters(in: .whitespaces) || body.count <= marker.count && body.hasSuffix(" ") {
                // An empty item ends the list.
                tv.insertText("", replacementRange: NSRange(location: lineRange.location, length: (line as NSString).length))
                return false
            }
            tv.insertText("\n" + indent + marker, replacementRange: tv.selectedRange())
            return true
        }
    }

    static let body = NSFont.systemFont(ofSize: 14)
    private static let heading = try! NSRegularExpression(pattern: "^(#{1,6}) .*$", options: .anchorsMatchLines)
    private static let bold = try! NSRegularExpression(pattern: "\\*\\*[^*\\n]+\\*\\*")
    private static let italic = try! NSRegularExpression(pattern: "(?<![*\\w])\\*[^*\\n]+\\*(?![*\\w])|(?<!\\w)_[^_\\n]+_(?!\\w)")
    private static let code = try! NSRegularExpression(pattern: "`[^`\\n]+`")
    private static let fence = try! NSRegularExpression(pattern: "^```[\\s\\S]*?^```", options: .anchorsMatchLines)
    private static let marker = try! NSRegularExpression(pattern: "^\\s*([-*]|\\d+\\.|>)( \\[[ x]\\])? ", options: .anchorsMatchLines)
    private static let done = try! NSRegularExpression(pattern: "^\\s*- \\[x\\] .*$", options: .anchorsMatchLines)

    static func highlight(_ tv: NSTextView) {
        guard let storage = tv.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        let s = storage.string
        storage.beginEditing()
        storage.setAttributes([.font: body, .foregroundColor: NSColor.labelColor], range: full)
        let mono = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        for m in heading.matches(in: s, range: full) {
            let level = m.range(at: 1).length
            let size: CGFloat = [22, 18, 16, 15, 14, 14][level - 1]
            storage.addAttribute(.font, value: NSFont.systemFont(ofSize: size, weight: .bold), range: m.range)
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: NSRange(location: m.range.location, length: level))
        }
        for m in bold.matches(in: s, range: full) { storage.applyFontTraits(.boldFontMask, range: m.range) }
        for m in italic.matches(in: s, range: full) { storage.applyFontTraits(.italicFontMask, range: m.range) }
        for m in marker.matches(in: s, range: full) { storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: m.range(at: 1)) }
        for m in done.matches(in: s, range: full) {
            storage.addAttributes([.foregroundColor: NSColor.secondaryLabelColor, .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: m.range)
        }
        for m in code.matches(in: s, range: full) + fence.matches(in: s, range: full) {
            storage.addAttributes([.font: mono, .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.25)], range: m.range)
        }
        storage.endEditing()
        tv.typingAttributes = [.font: body, .foregroundColor: NSColor.labelColor]
    }
}

// MARK: - Launcher

enum NotesProvider {
    static func item(_ n: Note, deleted: Bool = false) -> SearchItem {
        var actions: [LauncherAction]
        if deleted {
            actions = [
                LauncherAction("Restore Note", symbol: "arrow.uturn.backward") { c in NoteStore.restore(n.id); c.refreshPage(); c.showToast("Restored") },
                LauncherAction("Delete Permanently", symbol: "trash", shortcut: .ctrlX, style: .destructive) { c in
                    c.confirm(title: "Delete “\(n.title)” permanently?", message: "This can't be undone.", button: "Delete") { NoteStore.deleteForever(n.id) }
                },
                LauncherAction("Empty Recently Deleted", symbol: "trash.slash", shortcut: .cmdShift("x"), style: .destructive) { c in
                    c.confirm(title: "Empty Recently Deleted?", message: "Every note in it is deleted permanently.", button: "Empty") { NoteStore.emptyTrash() }
                },
            ]
        } else {
            actions = [
                LauncherAction("Open Note", symbol: "note.text") { c in c.hide(); NotesWindow.shared.open(n) },
                LauncherAction("Copy Note", symbol: "doc.on.doc", shortcut: .cmdShift("c")) { c in c.copyToClipboard(n.body, label: n.title) },
                LauncherAction("Paste Note", symbol: "doc.on.clipboard", shortcut: .cmdReturn) { c in c.paste(n.body) },
                LauncherAction("Create Note", symbol: "plus", shortcut: .cmd("n")) { c in c.hide(); NotesWindow.shared.newNote() },
                LauncherAction("Delete Note", symbol: "trash", shortcut: .ctrlX, style: .destructive) { c in
                    NoteStore.trash(n.id); c.refreshPage(); c.showToast("Moved to Recently Deleted")
                },
            ]
        }
        let f = RelativeDateTimeFormatter()
        return SearchItem(id: "note:\(n.id)", title: n.title, subtitle: "", icon: .symbol(n.day != nil ? "calendar" : "note.text", .yellow),
                          kind: .info, accessory: n.pin.map { "⌘\($0)" } ?? f.localizedString(for: n.updated, relativeTo: Date()),
                          actions: actions,
                          preview: ItemPreview(body: .text(n.body, monospaced: false), metadata: [
                              ("Words", "\(n.words)"), ("Created", n.created.formatted(date: .abbreviated, time: .shortened)),
                              ("Modified", n.updated.formatted(date: .abbreviated, time: .shortened)),
                          ] + (n.deleted.map { [("Deleted", $0.formatted(date: .abbreviated, time: .shortened))] } ?? [])))
    }
}

extension LauncherController {
    func openNotesSearch(deleted: Bool = false) {
        var page = LauncherPage(title: deleted ? "Recently Deleted Notes" : "Search Notes", placeholder: deleted ? "Search deleted notes…" : "Search notes…",
                                icon: .symbol(deleted ? "trash" : "note.text", .yellow), kind: .list({ q in
            let notes = NoteStore.all(deleted: deleted, search: q)
            if notes.isEmpty {
                return [SearchSection(title: "", items: [SearchItem(id: "note:none", title: q.isEmpty ? (deleted ? "Nothing deleted in the last 30 days" : "No notes yet") : "No notes match “\(q)”",
                    icon: .symbol("note.text", .gray), kind: .info,
                    actions: deleted ? [] : [LauncherAction("Create Note", symbol: "plus") { c in c.hide(); NotesWindow.shared.newNote(q) }])])]
            }
            return [SearchSection(title: deleted ? "Deleted" : "Notes", items: notes.map { NotesProvider.item($0, deleted: deleted) })]
        }))
        page.layout = .preview
        push(page)
    }
}

final class NotesWidget: LauncherWidget {
    private var notes: [Note] = []
    private var seen = -1

    init() { super.init(id: "notes", title: "Notes", symbol: "note.text") }
    override var refreshInterval: TimeInterval { 2 }
    override var primaryTitle: String { "Open Notes" }

    override func refresh() async {
        guard NoteStore.revision != seen || notes.isEmpty else { return }
        seen = NoteStore.revision
        let all = NoteStore.all()
        notes = Array((all.filter { $0.pin != nil }.sorted { ($0.pin ?? 0) < ($1.pin ?? 0) } + all.filter { $0.pin == nil }).prefix(3))
        if notes.isEmpty {
            template = .empty(symbol: "note.text", message: "No notes yet", hint: "↵ to write one")
            return
        }
        template = .list(notes.enumerated().map { i, n in
            WItem(id: "\(n.id)", title: n.title, subtitle: n.preview, accessory: "⌘\(i + 1)", symbol: n.pin != nil ? "pin.fill" : "note.text")
        }, tiles: false)
    }

    override func primary(_ c: LauncherController) { c.hide(); NotesWindow.shared.open() }

    override func activateItem(_ index: Int, _ c: LauncherController) -> Bool {
        guard let n = notes[safe: index] else { return false }
        c.hide(); NotesWindow.shared.open(n)
        return true
    }

    override func actions(_ c: LauncherController) -> [LauncherAction] {
        [LauncherAction("Create Note", symbol: "plus", shortcut: .cmd("n")) { c in c.hide(); NotesWindow.shared.newNote() },
         LauncherAction("Daily Note", symbol: "calendar", shortcut: .cmd("d")) { c in c.hide(); NotesWindow.shared.openDaily() },
         LauncherAction("Search Notes", symbol: "magnifyingglass", shortcut: .cmd("f")) { c in c.openNotesSearch() }]
    }
}
