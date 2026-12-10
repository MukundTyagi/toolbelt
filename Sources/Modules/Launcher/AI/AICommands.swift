import AppKit
import SwiftUI

/// A saved prompt. `{selection}`, `{clipboard}`, `{argument name="…"}` and the other
/// placeholders are filled in before it's sent.
struct AICommand: Identifiable, Equatable {
    enum Output: String, CaseIterable, Identifiable {
        case show, replace, paste, copy
        var id: String { rawValue }
        var label: String {
            switch self {
            case .show: return "Show the answer in the launcher"
            case .replace: return "Replace the selected text"
            case .paste: return "Paste into the front app"
            case .copy: return "Copy to the clipboard"
            }
        }
    }
    var id: Int
    var name: String
    var prompt: String
    var output: Output
    /// "" uses the default model.
    var model: String
    var icon: String
}

enum AICommandStore {
    private static var db: LauncherStore { .shared }
    private static let ready: Bool = {
        LauncherStore.shared.exec("""
        CREATE TABLE IF NOT EXISTS ai_commands(id INTEGER PRIMARY KEY, name TEXT NOT NULL, prompt TEXT NOT NULL, output TEXT NOT NULL,
            model TEXT NOT NULL DEFAULT '', icon TEXT NOT NULL DEFAULT 'sparkles', created REAL NOT NULL)
        """)
        if !UserDefaults.standard.bool(forKey: "launcher.ai.commandsSeeded") {
            UserDefaults.standard.set(true, forKey: "launcher.ai.commandsSeeded")
            for c in builtIns { insert(c) }
        }
        return true
    }()

    static let builtIns: [AICommand] = {
        let keep = "Keep the original language, meaning and formatting. Reply with only the new text, no preamble or quotes."
        func c(_ name: String, _ icon: String, _ output: AICommand.Output, _ prompt: String) -> AICommand {
            AICommand(id: 0, name: name, prompt: prompt, output: output, model: "", icon: icon)
        }
        return [
            c("Fix Spelling and Grammar", "textformat.abc", .replace, "Fix the spelling and grammar of the text below. \(keep)\n\n{selection}"),
            c("Improve Writing", "pencil.and.outline", .replace, "Rewrite the text below so it reads clearly and naturally. \(keep)\n\n{selection}"),
            c("Make Shorter", "arrow.down.right.and.arrow.up.left", .replace, "Make the text below about half as long without losing anything important. \(keep)\n\n{selection}"),
            c("Make Longer", "arrow.up.left.and.arrow.down.right", .replace, "Expand the text below with useful detail, about twice as long. \(keep)\n\n{selection}"),
            c("Change Tone to Professional", "briefcase", .replace, "Rewrite the text below in a professional tone. \(keep)\n\n{selection}"),
            c("Change Tone to Friendly", "face.smiling", .replace, "Rewrite the text below in a warm, friendly tone. \(keep)\n\n{selection}"),
            c("Summarize", "text.alignleft", .show, "Summarize the text below in a few bullet points.\n\n{selection}"),
            c("Explain This in Simple Terms", "lightbulb", .show, "Explain the text below in simple terms.\n\n{selection}"),
            c("Explain Code Step by Step", "chevron.left.forwardslash.chevron.right", .show, "Explain what this code does, step by step.\n\n```\n{selection}\n```"),
            c("Find Bugs in Code", "ladybug", .show, "Review this code for bugs and risky edge cases. List each problem with a fix.\n\n```\n{selection}\n```"),
            c("Translate to English", "character.bubble", .show, "Translate the text below into English. Reply with only the translation.\n\n{selection}"),
            c("Write a Reply", "arrowshape.turn.up.left", .show, "Write a reply to the message below. What I want to say: {argument name=\"intent\"}. Reply with only the message text.\n\n{selection}"),
            c("Ask About Clipboard", "doc.on.clipboard", .show, "{argument name=\"question\"}\n\n{clipboard}"),
        ]
    }()

    @discardableResult
    private static func insert(_ c: AICommand) -> Int {
        db.exec("INSERT INTO ai_commands(name, prompt, output, model, icon, created) VALUES(?,?,?,?,?,?)",
                [.text(c.name), .text(c.prompt), .text(c.output.rawValue), .text(c.model), .text(c.icon), .real(Date().timeIntervalSince1970)])
        return db.query("SELECT last_insert_rowid()").first?.first?.int ?? 0
    }

    static func all() -> [AICommand] {
        _ = ready
        return db.query("SELECT id, name, prompt, output, model, icon FROM ai_commands ORDER BY name COLLATE NOCASE").map {
            AICommand(id: $0[0].int ?? 0, name: $0[1].text ?? "", prompt: $0[2].text ?? "",
                      output: AICommand.Output(rawValue: $0[3].text ?? "") ?? .show, model: $0[4].text ?? "", icon: $0[5].text ?? "sparkles")
        }
    }

    @discardableResult
    static func save(_ c: AICommand) -> Int {
        _ = ready
        if c.id == 0 { return insert(c) }
        db.exec("UPDATE ai_commands SET name=?, prompt=?, output=?, model=?, icon=? WHERE id=?",
                [.text(c.name), .text(c.prompt), .text(c.output.rawValue), .text(c.model), .text(c.icon), .int(Int64(c.id))])
        return c.id
    }

    static func delete(_ id: Int) { db.exec("DELETE FROM ai_commands WHERE id = ?", [.int(Int64(id))]) }

    /// Puts back any built-in command that was deleted.
    static func restoreBuiltIns() -> Int {
        let names = Set(all().map(\.name))
        let missing = builtIns.filter { !names.contains($0.name) }
        missing.forEach { insert($0) }
        return missing.count
    }
}

enum AICommandsProvider {
    static func items(controller c: LauncherController) -> [SearchItem] {
        AICommandStore.all().map(item)
    }

    static func item(_ cmd: AICommand) -> SearchItem {
        let usesSelection = cmd.prompt.contains("{selection")
        return SearchItem(
            id: "ai:\(cmd.id)", title: cmd.name, subtitle: usesSelection ? "AI Command · selected text" : "AI Command",
            icon: .symbol(cmd.icon, .purple), kind: .command, keywords: ["ai", "prompt"],
            actions: [
                LauncherAction("Run AI Command", symbol: "sparkles") { c in c.runAICommand(cmd) },
                LauncherAction("Show Answer in Launcher", symbol: "text.bubble", shortcut: .cmdReturn) { c in
                    var x = cmd; x.output = .show; c.runAICommand(x)
                },
                LauncherAction("Edit AI Command", symbol: "pencil", shortcut: .cmd("e")) { c in c.editAICommand(cmd) },
                LauncherAction("Duplicate AI Command", symbol: "plus.square.on.square", shortcut: .cmd("d")) { c in
                    var x = cmd; x.id = 0; x.name += " copy"; AICommandStore.save(x); c.reloadContext(); c.refreshPage()
                },
                LauncherAction("Create AI Command", symbol: "plus", shortcut: .cmd("n")) { c in c.editAICommand(nil) },
                LauncherAction("Delete AI Command", symbol: "trash", shortcut: .ctrlX, style: .destructive) { c in
                    c.confirm(title: "Delete “\(cmd.name)”?", message: "You can put built-in commands back from Manage AI Commands.", button: "Delete") {
                        AICommandStore.delete(cmd.id); c.reloadContext()
                    }
                },
            ])
    }
}

extension LauncherController {
    func runAICommand(_ cmd: AICommand) {
        let selection = selectionAtOpen
        if cmd.prompt.contains("{selection"), (selection ?? "").isEmpty {
            HUD.shared.failure("Select some text first", detail: "“\(cmd.name)” works on the text selected in the app you were using.")
            hide()
            return
        }
        let specs = Placeholders.arguments(in: cmd.prompt)
        let go: ([String: String]) -> Void = { [weak self] values in
            guard let self else { return }
            var ctx = SnippetExpander.placeholderContext(arguments: values)
            ctx.selection = { selection }
            let prompt = Placeholders.resolve(cmd.prompt, context: ctx).text.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = cmd.model.isEmpty ? AIModel.from(key: self.settings.aiModel) : AIModel.from(key: cmd.model)
            if cmd.output == .show {
                if self.currentPage != nil, case .input = self.currentPage!.kind { self.pop() }
                self.askAI(prompt, title: cmd.name, model: model)
                return
            }
            self.hide()
            HUD.shared.working(cmd.name, detail: "Asking \(model.name)…")
            Task { @MainActor in
                do {
                    let text = try await AIService.shared.complete([AIMessage(role: .user, text: prompt)], model: model,
                                                                   effort: "low", feature: "ai-command")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { HUD.shared.failure(cmd.name, detail: "The model returned nothing."); return }
                    switch cmd.output {
                    case .replace, .paste:
                        HUD.shared.hide()
                        self.paste(text)
                    case .copy, .show:
                        self.copyToClipboard(text, label: cmd.name)
                        HUD.shared.success("Copied", detail: cmd.name)
                    }
                } catch {
                    HUD.shared.failure(cmd.name, detail: error.localizedDescription)
                }
            }
        }
        if specs.isEmpty { go([:]); return }
        stayOpen()
        askArguments(specs, title: cmd.name, icon: .symbol(cmd.icon, .purple), prefilled: [:], then: go)
    }

    func editAICommand(_ cmd: AICommand?) {
        hide()
        EditorWindow.shared.open(title: cmd == nil ? "Create AI Command" : "Edit AI Command", size: NSSize(width: 580, height: 520)) { close in
            AICommandEditor(command: cmd ?? AICommand(id: 0, name: "", prompt: "{selection}", output: .show, model: "", icon: "sparkles"),
                            onSave: { [weak self] c in AICommandStore.save(c); self?.reloadContext(); HUD.shared.success("AI Command saved", detail: c.name); close() },
                            onCancel: close)
        }
    }

    func openAICommands() {
        push(LauncherPage(title: "AI Commands", placeholder: "Search AI commands…", icon: .symbol("sparkles", .purple), kind: .list({ q in
            var items = AICommandStore.all().map(AICommandsProvider.item)
            if !q.isEmpty { items = Ranker.rank(items, query: q, context: Ranker.Context()) }
            let create = SearchItem(id: "ai-create", title: "Create AI Command", icon: .symbol("plus", .purple), kind: .info,
                                    actions: [LauncherAction("Create AI Command", symbol: "plus") { c in c.editAICommand(nil) }])
            let restore = SearchItem(id: "ai-restore", title: "Restore Built-in Commands", icon: .symbol("arrow.counterclockwise", .gray), kind: .info,
                                     actions: [LauncherAction("Restore", symbol: "arrow.counterclockwise") { c in
                                         let n = AICommandStore.restoreBuiltIns(); c.reloadContext(); c.refreshPage()
                                         c.showToast(n == 0 ? "All built-in commands are there" : "Restored \(n) command\(n == 1 ? "" : "s")")
                                     }])
            return (items.isEmpty ? [] : [SearchSection(title: "Commands", items: items)]) + [SearchSection(title: "", items: [create, restore])]
        })))
    }
}

struct AICommandEditor: View {
    @State var command: AICommand
    let onSave: (AICommand) -> Void
    let onCancel: () -> Void
    @State private var ollama: [AIModel] = []

    private let icons = ["sparkles", "textformat.abc", "pencil.and.outline", "text.alignleft", "lightbulb", "character.bubble",
                         "chevron.left.forwardslash.chevron.right", "ladybug", "envelope", "list.bullet", "wand.and.stars", "brain"]

    var body: some View {
        Form {
            TextField("Name", text: $command.name)
            Picker("Icon", selection: $command.icon) {
                ForEach(icons, id: \.self) { Image(systemName: $0).tag($0) }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Prompt")
                    Spacer()
                    PlaceholderMenu { command.prompt += $0 }.fixedSize()
                }
                TextEditor(text: $command.prompt)
                    .font(.system(size: 13, design: .monospaced))
                    .frame(minHeight: 180)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
                Text("{selection} is the text selected in the app you were using; {argument name=\"…\"} asks for input when you run it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Output", selection: $command.output) {
                ForEach(AICommand.Output.allCases) { Text($0.label).tag($0) }
            }
            Picker("Model", selection: $command.model) {
                Text("Default model").tag("")
                ForEach(AIModel.claude) { Text($0.name).tag($0.key) }
                ForEach(ollama) { Text("\($0.name) (Ollama)").tag($0.key) }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save") { onSave(command) }.keyboardShortcut(.defaultAction)
                    .disabled(command.name.trimmingCharacters(in: .whitespaces).isEmpty || command.prompt.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(14)
        }
        .task { ollama = await AIService.shared.ollamaModels() }
    }
}
