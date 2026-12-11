import AppKit
import SwiftUI
import PDFKit
import UniformTypeIdentifiers

// MARK: - Storage

struct AIChat: Identifiable, Equatable {
    var id: Int
    var title: String
    var project: Int?
    var model: String
    var created: Date
    var updated: Date
    var archived: Bool
    var pinned: Bool
}

struct AIProject: Identifiable, Equatable {
    var id: Int
    var name: String
    var instructions: String
}

struct StoredMessage: Identifiable, Equatable {
    var id: Int
    var message: AIMessage
}

enum ChatStore {
    private static var db: LauncherStore { .shared }
    private static let ready: Bool = {
        LauncherStore.shared.exec("""
        CREATE TABLE IF NOT EXISTS ai_projects(id INTEGER PRIMARY KEY, name TEXT NOT NULL, instructions TEXT NOT NULL DEFAULT '', created REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS ai_chats(id INTEGER PRIMARY KEY, title TEXT NOT NULL, project INTEGER, model TEXT NOT NULL,
            created REAL NOT NULL, updated REAL NOT NULL, archived INTEGER NOT NULL DEFAULT 0, pinned INTEGER NOT NULL DEFAULT 0);
        CREATE TABLE IF NOT EXISTS ai_messages(id INTEGER PRIMARY KEY, chat INTEGER NOT NULL, role TEXT NOT NULL, text TEXT NOT NULL,
            images TEXT, raw TEXT, ts REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS ai_messages_chat ON ai_messages(chat);
        """)
        return true
    }()

    private static func changed() { NotificationCenter.default.post(name: .aiChatsChanged, object: nil) }
    private static func lastID() -> Int { db.query("SELECT last_insert_rowid()").first?.first?.int ?? 0 }

    private static func chat(_ r: [LauncherStore.Value]) -> AIChat {
        AIChat(id: r[0].int ?? 0, title: r[1].text ?? "", project: r[2].int, model: r[3].text ?? AIModel.defaultModel.key,
               created: Date(timeIntervalSince1970: r[4].real ?? 0), updated: Date(timeIntervalSince1970: r[5].real ?? 0),
               archived: (r[6].int ?? 0) != 0, pinned: (r[7].int ?? 0) != 0)
    }
    private static let cols = "id, title, project, model, created, updated, archived, pinned"

    /// Chats, newest first. `search` matches titles and message text.
    static func chats(archived: Bool = false, search: String = "", limit: Int = 500) -> [AIChat] {
        _ = ready
        if search.isEmpty {
            return db.query("SELECT \(cols) FROM ai_chats WHERE archived = ? ORDER BY pinned DESC, updated DESC LIMIT ?",
                            [.int(archived ? 1 : 0), .int(Int64(limit))]).map(chat)
        }
        let like = LauncherStore.Value.text("%\(search)%")
        return db.query("""
            SELECT \(cols) FROM ai_chats WHERE archived = ? AND (title LIKE ? OR id IN (SELECT chat FROM ai_messages WHERE text LIKE ?))
            ORDER BY pinned DESC, updated DESC LIMIT ?
            """, [.int(archived ? 1 : 0), like, like, .int(Int64(limit))]).map(chat)
    }

    static func chat(_ id: Int) -> AIChat? {
        _ = ready
        return db.query("SELECT \(cols) FROM ai_chats WHERE id = ?", [.int(Int64(id))]).first.map(chat)
    }

    static func create(title: String, model: String, project: Int?) -> Int {
        _ = ready
        let now = Date().timeIntervalSince1970
        db.exec("INSERT INTO ai_chats(title, project, model, created, updated) VALUES(?,?,?,?,?)",
                [.text(title), project.map { .int(Int64($0)) } ?? .null, .text(model), .real(now), .real(now)])
        let id = lastID()
        changed()
        return id
    }

    static func update(_ c: AIChat) {
        db.exec("UPDATE ai_chats SET title=?, project=?, model=?, archived=?, pinned=?, updated=? WHERE id=?",
                [.text(c.title), c.project.map { .int(Int64($0)) } ?? .null, .text(c.model), .int(c.archived ? 1 : 0),
                 .int(c.pinned ? 1 : 0), .real(c.updated.timeIntervalSince1970), .int(Int64(c.id))])
        changed()
    }

    static func delete(_ id: Int) {
        db.exec("DELETE FROM ai_messages WHERE chat = ?", [.int(Int64(id))])
        db.exec("DELETE FROM ai_chats WHERE id = ?", [.int(Int64(id))])
        changed()
    }

    static func messages(_ chat: Int) -> [StoredMessage] {
        _ = ready
        return db.query("SELECT id, role, text, images, raw FROM ai_messages WHERE chat = ? ORDER BY id", [.int(Int64(chat))]).map { r in
            let images = (r[3].text?.data(using: .utf8)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
            return StoredMessage(id: r[0].int ?? 0, message: AIMessage(role: AIMessage.Role(rawValue: r[1].text ?? "user") ?? .user,
                                                                       text: r[2].text ?? "", images: images, raw: r[4].text))
        }
    }

    @discardableResult
    static func append(_ m: AIMessage, to chat: Int) -> Int {
        let images = (try? JSONEncoder().encode(m.images)).flatMap { String(data: $0, encoding: .utf8) }
        db.exec("INSERT INTO ai_messages(chat, role, text, images, raw, ts) VALUES(?,?,?,?,?,?)",
                [.int(Int64(chat)), .text(m.role.rawValue), .text(m.text), .opt(images), .opt(m.raw), .real(Date().timeIntervalSince1970)])
        let id = lastID()
        db.exec("UPDATE ai_chats SET updated = ? WHERE id = ?", [.real(Date().timeIntervalSince1970), .int(Int64(chat))])
        changed()
        return id
    }

    /// Removes this message and everything after it (to regenerate or edit).
    static func truncate(chat: Int, from messageID: Int) {
        db.exec("DELETE FROM ai_messages WHERE chat = ? AND id >= ?", [.int(Int64(chat)), .int(Int64(messageID))])
        changed()
    }

    static func projects() -> [AIProject] {
        _ = ready
        return db.query("SELECT id, name, instructions FROM ai_projects ORDER BY name COLLATE NOCASE").map {
            AIProject(id: $0[0].int ?? 0, name: $0[1].text ?? "", instructions: $0[2].text ?? "")
        }
    }

    static func saveProject(_ p: AIProject) -> Int {
        _ = ready
        if p.id == 0 {
            db.exec("INSERT INTO ai_projects(name, instructions, created) VALUES(?,?,?)", [.text(p.name), .text(p.instructions), .real(Date().timeIntervalSince1970)])
            let id = lastID(); changed(); return id
        }
        db.exec("UPDATE ai_projects SET name=?, instructions=? WHERE id=?", [.text(p.name), .text(p.instructions), .int(Int64(p.id))])
        changed()
        return p.id
    }

    static func deleteProject(_ id: Int) {
        db.exec("UPDATE ai_chats SET project = NULL WHERE project = ?", [.int(Int64(id))])
        db.exec("DELETE FROM ai_projects WHERE id = ?", [.int(Int64(id))])
        changed()
    }

    /// Archives unpinned chats untouched for `days` days. Returns how many.
    @discardableResult
    static func autoArchive(days: Int) -> Int {
        _ = ready
        guard days > 0 else { return 0 }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400).timeIntervalSince1970
        let n = db.query("SELECT count(*) FROM ai_chats WHERE archived = 0 AND pinned = 0 AND updated < ?", [.real(cutoff)]).first?.first?.int ?? 0
        if n > 0 {
            db.exec("UPDATE ai_chats SET archived = 1 WHERE archived = 0 AND pinned = 0 AND updated < ?", [.real(cutoff)])
            changed()
        }
        return n
    }

    static func count() -> Int {
        _ = ready
        return db.query("SELECT count(*) FROM ai_chats WHERE archived = 0").first?.first?.int ?? 0
    }

    /// Markdown export of a chat.
    static func markdown(_ chat: Int) -> String {
        let title = self.chat(chat)?.title ?? "Chat"
        return "# \(title)\n\n" + messages(chat).map { m in
            (m.message.role == .user ? "**You:** " : "**AI:** ") + m.message.text
        }.joined(separator: "\n\n")
    }
}

// MARK: - Attachments

enum Attachments {
    static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "tiff", "webp", "bmp"]

    /// Files selected in the frontmost Finder window (asks for Automation once).
    static func finderSelection() -> [String] {
        let src = """
        tell application id "com.apple.finder"
            set out to ""
            repeat with i in (get selection)
                set out to out & POSIX path of (i as alias) & linefeed
            end repeat
            return out
        end tell
        """
        var err: NSDictionary?
        let s = NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue ?? ""
        return s.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// Lets the user drag out a region (or press Space for a window); returns the PNG path.
    static func captureScreenshot() async -> String? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ToolbeltAI", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("Screenshot \(Int(Date().timeIntervalSince1970)).png").path
        return await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-i", "-x", path]
            p.terminationHandler = { _ in cont.resume(returning: FileManager.default.fileExists(atPath: path) ? path : nil) }
            do { try p.run() } catch { cont.resume(returning: nil) }
        }
    }

    /// Splits paths into images and a text block with the readable files' contents.
    static func load(_ paths: [String]) -> (images: [String], text: String) {
        var images: [String] = [], text = ""
        for path in paths {
            let ext = (path as NSString).pathExtension.lowercased()
            let name = (path as NSString).lastPathComponent
            if imageTypes.contains(ext) { images.append(path); continue }
            var body: String?
            if ext == "pdf" { body = PDFDocument(url: URL(fileURLWithPath: path))?.string }
            else if let d = FileManager.default.contents(atPath: path), d.count < 400_000 { body = String(data: d, encoding: .utf8) }
            if let body, !body.isEmpty {
                let clipped = body.count > 150_000 ? String(body.prefix(150_000)) + "\n[… file truncated]" : body
                text += "\n\nAttached file \(name):\n```\n\(clipped)\n```"
            } else {
                text += "\n\n(Attached \(name), which isn't text, so only its name is included.)"
            }
        }
        return (images, text)
    }
}

// MARK: - Session

@MainActor
final class ChatSession: ObservableObject {
    @Published var chatID: Int?
    @Published var messages: [StoredMessage] = []
    @Published var streaming = ""
    @Published var running = false
    @Published var error: String?
    @Published var model: AIModel = AIModel.from(key: LauncherModule.sharedSettings?.aiModel ?? AIModel.defaultModel.key)
    @Published var project: Int?
    @Published var pendingAttachments: [String] = []
    private var task: Task<Void, Never>?

    func load(_ id: Int?) {
        stop()
        chatID = id
        error = nil
        streaming = ""
        pendingAttachments = []
        if let id, let c = ChatStore.chat(id) {
            messages = ChatStore.messages(id)
            model = AIModel.from(key: c.model)
            project = c.project
        } else {
            messages = []
        }
    }

    func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !pendingAttachments.isEmpty, !running else { return }
        let files = Attachments.load(pendingAttachments)
        let msg = AIMessage(role: .user, text: trimmed + files.text, images: files.images)
        pendingAttachments = []
        let id = chatID ?? ChatStore.create(title: Self.title(for: trimmed.isEmpty ? "Attachment" : trimmed), model: model.key, project: project)
        chatID = id
        let mid = ChatStore.append(msg, to: id)
        messages.append(StoredMessage(id: mid, message: msg))
        respond()
    }

    /// Drops the last reply and asks again.
    func regenerate() {
        guard let id = chatID, !running else { return }
        if let last = messages.last, last.message.role == .assistant {
            ChatStore.truncate(chat: id, from: last.id)
            messages.removeLast()
        }
        guard messages.last?.message.role == .user else { return }
        respond()
    }

    func stop() {
        task?.cancel()
        task = nil
        if running, let id = chatID, !streaming.isEmpty {
            let m = AIMessage(role: .assistant, text: streaming)
            messages.append(StoredMessage(id: ChatStore.append(m, to: id), message: m))
        }
        streaming = ""
        running = false
    }

    func setModel(_ m: AIModel) {
        model = m
        if let id = chatID, var c = ChatStore.chat(id) { c.model = m.key; ChatStore.update(c) }
    }

    private func respond() {
        guard let id = chatID else { return }
        error = nil
        streaming = ""
        running = true
        let history = messages.map(\.message), model = model
        let instructions = project.flatMap { p in ChatStore.projects().first { $0.id == p }?.instructions }
        let effort = LauncherModule.sharedSettings?.aiChatEffort ?? "medium"
        task = Task { [weak self] in
            var raw: String?
            do {
                var pending = "", last = Date()
                for try await e in AIService.shared.stream(history, model: model, system: AIService.systemPrompt(extra: instructions),
                                                           effort: effort, feature: "chat") {
                    guard let self else { return }
                    switch e {
                    case .text(let t):
                        pending += t
                        if Date().timeIntervalSince(last) > 0.04 { self.streaming += pending; pending = ""; last = Date() }
                    case .done(_, _, _, _, let r): raw = r
                    }
                }
                guard let self else { return }
                self.streaming += pending
                let m = AIMessage(role: .assistant, text: self.streaming, raw: raw)
                self.messages.append(StoredMessage(id: ChatStore.append(m, to: id), message: m))
                self.streaming = ""
            } catch is CancellationError {
                return
            } catch {
                if (error as? URLError)?.code == .cancelled { return }
                self?.error = error.localizedDescription
                self?.streaming = ""
            }
            self?.running = false
        }
    }

    static func title(for text: String) -> String {
        let firstLine = text.split(separator: "\n").first.map(String.init) ?? text
        let words = firstLine.split(separator: " ").prefix(8).joined(separator: " ")
        return words.count > 60 ? String(words.prefix(60)) + "…" : words
    }
}

// MARK: - Window

@MainActor
final class AIChatWindow: NSObject, NSWindowDelegate {
    static let shared = AIChatWindow()
    private var window: NSWindow?
    let session = ChatSession()

    func open(chat: Int? = nil) {
        ChatStore.autoArchive(days: UserDefaults.standard.integer(forKey: "launcher.ai.archiveDays"))
        if let chat { session.load(chat) }
        show()
    }

    /// Starts a new chat from a Quick AI exchange.
    func open(transcript: [AIMessage], model: AIModel) {
        session.load(nil)
        session.model = model
        guard let first = transcript.first else { show(); return }
        let id = ChatStore.create(title: ChatSession.title(for: first.text), model: model.key, project: nil)
        for m in transcript { ChatStore.append(m, to: id) }
        session.load(id)
        show()
    }

    private func show() {
        if window == nil {
            let host = NSHostingController(rootView: AIChatView(session: session))
            host.sizingOptions = [.minSize]
            let w = NSWindow(contentViewController: host)
            w.title = "AI Chat"
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.toolbarStyle = .unified
            w.setContentSize(NSSize(width: 980, height: 680))
            w.minSize = NSSize(width: 640, height: 420)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.restoreFrame(named: "ToolbeltAIChat", minimum: NSSize(width: 660, height: 440))
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { session.stop() }
}

struct AIChatView: View {
    @ObservedObject var session: ChatSession
    @State private var chats: [AIChat] = []
    @State private var projects: [AIProject] = []
    @State private var search = ""
    @State private var showArchived = false
    @State private var draft = ""
    @State private var composerHeight: CGFloat = 22
    @State private var ollama: [AIModel] = []
    @State private var editingProject: AIProject?

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            detail
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .aiChatsChanged)) { _ in reload() }
        .onChange(of: search) { _, _ in reload() }
        .onChange(of: showArchived) { _, _ in reload() }
        .task { ollama = await AIService.shared.ollamaModels() }
        .sheet(item: $editingProject) { p in
            ProjectEditor(project: p) { saved in
                let id = ChatStore.saveProject(saved)
                if saved.id == 0 { session.project = id }
                editingProject = nil
            } onCancel: { editingProject = nil }
        }
    }

    private func reload() {
        chats = ChatStore.chats(archived: showArchived, search: search)
        projects = ChatStore.projects()
    }

    // Sidebar

    private var sidebar: some View {
        List(selection: Binding(get: { session.chatID }, set: { id in if id != session.chatID { session.load(id) } })) {
            let pinned = chats.filter(\.pinned)
            if !pinned.isEmpty { Section("Pinned") { ForEach(pinned) { row($0) } } }
            ForEach(projects) { p in
                let inProject = chats.filter { $0.project == p.id && !$0.pinned }
                Section {
                    ForEach(inProject) { row($0) }
                } header: {
                    HStack {
                        Label(p.name, systemImage: "folder")
                        Spacer()
                        Menu {
                            Button("New Chat in \(p.name)") { session.load(nil); session.project = p.id }
                            Button("Edit Project…") { editingProject = p }
                            Button("Delete Project", role: .destructive) { ChatStore.deleteProject(p.id) }
                        } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    }
                }
            }
            let loose = chats.filter { $0.project == nil && !$0.pinned }
            ForEach(groups(loose), id: \.0) { title, items in
                Section(title) { ForEach(items) { row($0) } }
            }
            if chats.isEmpty {
                Text(search.isEmpty ? (showArchived ? "No archived chats" : "No chats yet") : "No chats match “\(search)”")
                    .foregroundStyle(.secondary).font(.callout)
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $search, placement: .sidebar, prompt: "Search chats")
        .safeAreaInset(edge: .bottom) {
            HStack {
                Toggle(isOn: $showArchived) { Label("Archived", systemImage: "archivebox") }
                    .toggleStyle(.button).buttonStyle(.borderless)
                Spacer()
                Button { editingProject = AIProject(id: 0, name: "", instructions: "") } label: { Image(systemName: "folder.badge.plus") }
                    .buttonStyle(.borderless).help("New Project")
            }
            .padding(10)
        }
        .toolbar {
            ToolbarItem {
                Button { session.load(nil); session.project = nil } label: { Image(systemName: "square.and.pencil") }
                    .help("New Chat (⌘N)").keyboardShortcut("n")
            }
        }
    }

    private func groups(_ items: [AIChat]) -> [(String, [AIChat])] {
        let cal = Calendar.current
        var today: [AIChat] = [], week: [AIChat] = [], older: [AIChat] = []
        for c in items {
            if cal.isDateInToday(c.updated) { today.append(c) }
            else if c.updated > Date().addingTimeInterval(-7 * 86400) { week.append(c) }
            else { older.append(c) }
        }
        return [("Today", today), ("Previous 7 Days", week), ("Older", older)].filter { !$0.1.isEmpty }
    }

    private func row(_ c: AIChat) -> some View {
        Text(c.title).lineLimit(1).tag(Optional(c.id))
            .contextMenu {
                Button(c.pinned ? "Unpin" : "Pin") { var x = c; x.pinned.toggle(); ChatStore.update(x) }
                Menu("Move to Project") {
                    Button("None") { var x = c; x.project = nil; ChatStore.update(x) }
                    ForEach(projects) { p in Button(p.name) { var x = c; x.project = p.id; ChatStore.update(x) } }
                }
                Button("Rename…") { rename(c) }
                Button("Copy as Markdown") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ChatStore.markdown(c.id), forType: .string)
                }
                Button(c.archived ? "Unarchive" : "Archive") { var x = c; x.archived.toggle(); ChatStore.update(x); if session.chatID == c.id { session.load(nil) } }
                Divider()
                Button("Delete", role: .destructive) {
                    if session.chatID == c.id { session.load(nil) }
                    ChatStore.delete(c.id)
                }
            }
    }

    private func rename(_ c: AIChat) {
        let alert = NSAlert()
        alert.messageText = "Rename Chat"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = c.title
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty {
            var x = c; x.title = field.stringValue; ChatStore.update(x)
        }
    }

    // Detail

    private var detail: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        if session.messages.isEmpty && !session.running {
                            emptyState
                        }
                        ForEach(session.messages) { m in bubble(m.message).id(m.id) }
                        if session.running {
                            if session.streaming.isEmpty {
                                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Thinking…").foregroundStyle(.secondary) }
                            } else {
                                MarkdownView(text: session.streaming)
                            }
                        }
                        if let e = session.error {
                            HStack(alignment: .top) {
                                Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                Spacer()
                                Button("Try Again") { session.regenerate() }
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .frame(maxWidth: 760)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: session.streaming) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: session.messages.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
            }
            composer
        }
        .navigationTitle(session.chatID.flatMap { ChatStore.chat($0)?.title } ?? "New Chat")
        .toolbar {
            ToolbarItem {
                Menu {
                    Section("Claude") { ForEach(AIModel.claude) { m in Button(m.name) { session.setModel(m) } } }
                    Section("Ollama") {
                        if ollama.isEmpty { Text("Ollama isn't running") }
                        ForEach(ollama) { m in Button(m.name) { session.setModel(m) } }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: session.model.provider == .claude ? "sparkles" : "desktopcomputer")
                        Text(session.model.name)
                    }
                }
                .menuIndicator(.visible)
                .fixedSize()
                .help("Model for this chat")
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(session.project.flatMap { p in projects.first { $0.id == p }?.name }.map { "New chat in \($0)" } ?? "New chat")
                .font(.title2.weight(.semibold))
            Text("Ask anything. Attach files from Finder or a screenshot with the paperclip. ↵ sends, ⇧↵ adds a line.")
                .foregroundStyle(.secondary)
        }
        .padding(.top, 60)
    }

    @ViewBuilder private func bubble(_ m: AIMessage) -> some View {
        if m.role == .user {
            VStack(alignment: .trailing, spacing: 6) {
                if !m.images.isEmpty {
                    HStack { ForEach(m.images, id: \.self) { p in
                        if let img = NSImage(contentsOfFile: p) {
                            Image(nsImage: img).resizable().scaledToFit().frame(maxHeight: 140).clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    } }
                }
                Text(m.text).textSelection(.enabled)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.accentColor.opacity(0.16)))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                MarkdownView(text: m.text)
                HStack(spacing: 12) {
                    Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(m.text, forType: .string) } label: { Image(systemName: "doc.on.doc") }
                        .help("Copy")
                    if m == session.messages.last?.message {
                        Button { session.regenerate() } label: { Image(systemName: "arrow.clockwise") }.help("Regenerate")
                    }
                }
                .buttonStyle(.borderless).foregroundStyle(.secondary).font(.system(size: 12))
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !session.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack { ForEach(session.pendingAttachments, id: \.self) { p in
                        HStack(spacing: 4) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: p)).resizable().frame(width: 16, height: 16)
                            Text((p as NSString).lastPathComponent).lineLimit(1)
                            Button { session.pendingAttachments.removeAll { $0 == p } } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless).foregroundStyle(.secondary)
                        }
                        .font(.caption).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                    } }
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                Menu {
                    Button("Selected Finder Files") {
                        let paths = Attachments.finderSelection()
                        // The sandboxed build may read them only inside a granted folder.
                        if FolderAccess.shared.ensureAccess(to: paths.map { URL(fileURLWithPath: $0) },
                                                            reason: "To attach Finder files, Toolbelt needs access to the folder they're in.") {
                            session.pendingAttachments += paths
                        }
                    }
                    Button("Take Screenshot…") {
                        Task { if let p = await Attachments.captureScreenshot() { session.pendingAttachments.append(p) } }
                    }
                    Button("Choose Files…") {
                        let panel = NSOpenPanel()
                        panel.allowsMultipleSelection = true
                        if panel.runModal() == .OK { session.pendingAttachments += panel.urls.map(\.path) }
                    }
                } label: { Image(systemName: "paperclip").font(.system(size: 15)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .padding(.bottom, 6)
                ComposerField(text: $draft, height: $composerHeight, placeholder: "Message \(session.model.name)") { send() }
                    .frame(height: min(160, max(22, composerHeight)))
                    .overlay(alignment: .topLeading) {
                        if draft.isEmpty {
                            Text("Message \(session.model.name)").font(.system(size: 14)).foregroundStyle(.tertiary)
                                .padding(.leading, 5).padding(.top, 3).allowsHitTesting(false)
                        }
                    }
                if session.running {
                    Button { session.stop() } label: { Image(systemName: "stop.circle.fill").font(.system(size: 22)) }
                        .buttonStyle(.borderless).keyboardShortcut(".", modifiers: .command)
                } else {
                    Button { send() } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 22)) }
                        .buttonStyle(.borderless)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && session.pendingAttachments.isEmpty)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        }
        .frame(maxWidth: 760)
        .padding(.horizontal, 28)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity)
    }

    private func send() {
        let text = draft
        draft = ""
        session.send(text)
    }
}

/// A growing text view: ↵ submits, ⇧↵ inserts a newline.
struct ComposerField: NSViewRepresentable {
    @Binding var text: String
    /// The height the text needs, so the field grows line by line.
    @Binding var height: CGFloat
    var placeholder: String
    var onSubmit: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let tv = scroll.documentView as! NSTextView
        tv.delegate = context.coordinator
        tv.font = .systemFont(ofSize: 14)
        tv.drawsBackground = false
        tv.isRichText = false
        tv.allowsUndo = true
        tv.textContainerInset = NSSize(width: 0, height: 3)
        Theme.style(editor: tv)
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let tv = scroll.documentView as! NSTextView
        if tv.string != text { tv.string = text }
        tv.setAccessibilityPlaceholderValue(placeholder)
        context.coordinator.parent = self
        DispatchQueue.main.async { context.coordinator.measure(tv) }
        tv.needsDisplay = true
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerField
        init(_ p: ComposerField) { parent = p }
        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? NSTextView else { return }
            parent.text = tv.string
            measure(tv)
        }
        func measure(_ tv: NSTextView) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let h = ceil(lm.usedRect(for: tc).height + tv.textContainerInset.height * 2)
            if abs(h - parent.height) > 0.5 { parent.height = h }
        }
        func textView(_ tv: NSTextView, doCommandBy sel: Selector) -> Bool {
            if sel == #selector(NSResponder.insertNewline(_:)) {
                if NSEvent.modifierFlags.contains(.shift) { tv.insertNewlineIgnoringFieldEditor(nil); return true }
                parent.onSubmit()
                return true
            }
            return false
        }
    }
}

struct ProjectEditor: View {
    @State var project: AIProject
    let onSave: (AIProject) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(project.id == 0 ? "New Project" : "Edit Project").font(.headline)
            TextField("Name", text: $project.name)
            Text("Instructions for every chat in this project").font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $project.instructions)
                .font(.system(size: 13)).frame(height: 140)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save") { onSave(project) }.keyboardShortcut(.defaultAction)
                    .disabled(project.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}


extension NSWindow {
    /// Restores the last saved frame (ignoring one that was saved too small), else centres
    /// the window at its current size; then keeps saving the frame under `name`.
    func restoreFrame(named name: String, minimum: NSSize) {
        let fallback = frame.size
        setFrameAutosaveName(name)   // may apply the saved frame itself
        if !setFrameUsingName(name) || frame.width < minimum.width || frame.height < minimum.height {
            setFrame(NSRect(origin: frame.origin, size: fallback), display: false)
            center()
        }
    }
}
