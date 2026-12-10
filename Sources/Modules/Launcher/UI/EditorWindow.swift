import AppKit
import SwiftUI

/// A normal window for longer edits (snippets, quicklinks) that the launcher panel can't host.
@MainActor
final class EditorWindow: NSObject, NSWindowDelegate {
    static let shared = EditorWindow()
    private var window: NSWindow?

    func open<V: View>(title: String, size: NSSize, @ViewBuilder content: (@escaping () -> Void) -> V) {
        window?.close()
        let close: () -> Void = { [weak self] in self?.window?.close() }
        let host = NSHostingController(rootView: content(close))
        let w = NSWindow(contentViewController: host)
        w.title = title
        w.styleMask = [.titled, .closable, .resizable]
        w.setContentSize(size)
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { self.window = nil }
    }

    var isOpen: Bool { window?.isVisible == true }

    func editSnippet(_ snippet: Snippet?, onSave: @escaping (Snippet) -> Void) {
        open(title: snippet == nil ? "Create Snippet" : "Edit Snippet", size: NSSize(width: 560, height: 470)) { close in
            SnippetEditor(snippet: snippet ?? Snippet(id: 0, name: "", keyword: nil, text: "", created: Date(), uses: 0),
                          onSave: { onSave($0); close() }, onCancel: close)
        }
    }

    func editQuicklink(_ link: Quicklink?, onSave: @escaping (Quicklink) -> Void) {
        open(title: link == nil ? "Create Quicklink" : "Edit Quicklink", size: NSSize(width: 560, height: 360)) { close in
            QuicklinkEditor(link: link ?? Quicklink(id: 0, name: "", link: "", app: nil, tags: []),
                            onSave: { onSave($0); close() }, onCancel: close)
        }
    }
}

struct PlaceholderMenu: View {
    let insert: (String) -> Void
    var forLinks = false

    var body: some View {
        Menu("Insert Placeholder") {
            if forLinks {
                Button("Argument") { insert("{argument name=\"query\"}") }
                Button("Argument with options") { insert("{argument name=\"type\" options=\"a, b, c\"}") }
            }
            Button("Clipboard Text") { insert("{clipboard}") }
            Button("Previous Clipboard Text") { insert("{clipboard offset=1}") }
            Button("Selected Text") { insert("{selection}") }
            if !forLinks { Button("Cursor Position") { insert("{cursor}") } }
            Divider()
            Button("Date") { insert("{date}") }
            Button("Time") { insert("{time}") }
            Button("Date and Time") { insert("{datetime}") }
            Button("Weekday") { insert("{day}") }
            Button("Date in 7 Days (yyyy-MM-dd)") { insert("{date offset=\"+7d\" format=\"yyyy-MM-dd\"}") }
            Divider()
            if !forLinks { Button("Argument (asked when pasting)") { insert("{argument name=\"name\"}") } }
            Button("UUID") { insert("{uuid}") }
            Button("Browser Tab URL") { insert("{browser-tab}") }
            Button("Another Snippet") { insert("{snippet name=\"\"}") }
            Button("Calculation") { insert("{calculator expression=\"2+2\"}") }
        }
        .fixedSize()
    }
}

struct SnippetEditor: View {
    @State var snippet: Snippet
    let onSave: (Snippet) -> Void
    let onCancel: () -> Void
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                TextField("Name", text: $snippet.name, prompt: Text("Email signature"))
                TextField("Keyword", text: Binding(get: { snippet.keyword ?? "" }, set: { snippet.keyword = $0 }), prompt: Text("Optional, e.g. ;sig"))
            }
            HStack {
                Text("Snippet").font(.headline)
                Spacer()
                PlaceholderMenu { snippet.text += $0 }
            }
            TextEditor(text: $snippet.text)
                .font(.system(size: 13, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.3)))
            Text("Typing the keyword anywhere replaces it with the snippet. Placeholders like {clipboard}, {date} and {cursor} are filled in when it's inserted.")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save Snippet") { save() }.keyboardShortcut("s", modifiers: .command).buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
    }

    private func save() {
        snippet.name = snippet.name.trimmingCharacters(in: .whitespaces)
        let kw = snippet.keyword?.trimmingCharacters(in: .whitespaces) ?? ""
        snippet.keyword = kw.isEmpty ? nil : kw
        if snippet.text.isEmpty { error = "The snippet is empty."; return }
        if snippet.name.isEmpty { snippet.name = String(snippet.text.prefix(40)) }
        if let kw = snippet.keyword, kw.contains(where: \.isWhitespace) { error = "Keywords can't contain spaces."; return }
        if let kw = snippet.keyword, LauncherStore.shared.snippets().contains(where: { $0.keyword == kw && $0.id != snippet.id }) {
            error = "Another snippet already uses “\(kw)”."; return
        }
        onSave(snippet)
    }
}

struct QuicklinkEditor: View {
    @State var link: Quicklink
    let onSave: (Quicklink) -> Void
    let onCancel: () -> Void
    @State private var error: String?
    @State private var tags = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Form {
                TextField("Name", text: $link.name, prompt: Text("Search GitHub"))
                HStack {
                    TextField("Link", text: $link.link, prompt: Text("https://github.com/search?q={argument name=\"query\"}"))
                    PlaceholderMenu(insert: { link.link += $0 }, forLinks: true)
                }
                HStack {
                    Text("Open with")
                    Spacer()
                    Text(link.app.map { FileManager.default.displayName(atPath: $0) } ?? "Default app").foregroundStyle(.secondary)
                    Button("Choose…") { chooseApp() }
                    if link.app != nil { Button("Default") { link.app = nil } }
                }
                TextField("Tags", text: $tags, prompt: Text("Optional, comma separated"))
            }
            Text("A link can be a web address, a file or folder path, or an app deep link. Arguments are asked for when you open it, or typed after its name in the launcher (“\(link.name.isEmpty ? "name" : link.name.lowercased()) your words”).")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            Spacer()
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save Quicklink") { save() }.keyboardShortcut("s", modifiers: .command).buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .onAppear { tags = link.tags.joined(separator: ", ") }
    }

    private func chooseApp() {
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowedContentTypes = [.application]
        if p.runModal() == .OK, let url = p.url { link.app = url.path }
    }

    private func save() {
        link.name = link.name.trimmingCharacters(in: .whitespaces)
        link.link = link.link.trimmingCharacters(in: .whitespacesAndNewlines)
        link.tags = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !link.name.isEmpty else { error = "Give it a name."; return }
        guard !link.link.isEmpty else { error = "Enter a link."; return }
        if !link.isFileLink {
            let probe = link.link.replacingOccurrences(of: #"\{[^}]*\}"#, with: "x", options: .regularExpression)
            guard let u = URL(string: probe), u.scheme != nil else { error = "That doesn't look like a link (it needs https:// or another scheme)."; return }
        }
        onSave(link)
    }
}
