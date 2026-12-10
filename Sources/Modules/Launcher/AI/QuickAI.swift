import AppKit
import SwiftUI

/// The conversation shown on the launcher's "Ask AI" page.
@MainActor
final class QuickAI: ObservableObject {
    static let shared = QuickAI()

    @Published var turns: [AIMessage] = []
    @Published var answer = ""
    @Published var running = false
    @Published var error: String?
    @Published var model: AIModel = .defaultModel
    /// Shown instead of the prompt for AI commands, whose prompts are long.
    @Published var title: String?
    private var task: Task<Void, Never>?
    weak var controller: LauncherController?

    var question: String { turns.last(where: { $0.role == .user })?.text ?? "" }

    func start(_ question: String, model: AIModel, effort: String, title: String? = nil) {
        turns = [AIMessage(role: .user, text: question)]
        self.title = title
        self.model = model
        run(effort: effort)
    }

    private var lastRaw: String?

    func followUp(_ text: String, effort: String) {
        if !answer.isEmpty { turns.append(AIMessage(role: .assistant, text: answer, raw: lastRaw)) }
        turns.append(AIMessage(role: .user, text: text))
        run(effort: effort)
    }

    func regenerate(effort: String) {
        guard turns.last?.role == .user else { return }
        run(effort: effort)
    }

    func stop() { task?.cancel(); running = false }

    private func run(effort: String) {
        task?.cancel()
        answer = ""
        lastRaw = nil
        error = nil
        running = true
        let msgs = turns, model = model
        task = Task { [weak self] in
            do {
                var pending = "", last = Date()
                for try await e in AIService.shared.stream(msgs, model: model, effort: effort, feature: "quick-ai") {
                    guard let self else { return }
                    switch e {
                    case .text(let t):
                        pending += t
                        if Date().timeIntervalSince(last) > 0.04 { self.answer += pending; pending = ""; last = Date() }
                    case .done(_, _, _, _, let raw): self.lastRaw = raw
                    }
                }
                self?.answer += pending
            } catch is CancellationError {
            } catch {
                if (error as? URLError)?.code != .cancelled { self?.error = error.localizedDescription }
            }
            self?.running = false
            self?.controller?.refreshPage()
        }
    }

    /// The whole exchange, for "Continue in Chat".
    var transcript: [AIMessage] {
        var t = turns
        if !answer.isEmpty { t.append(AIMessage(role: .assistant, text: answer, raw: lastRaw)) }
        return t
    }
}

extension LauncherController {
    /// Opens the Ask AI page and starts answering `question` (or waits for one when empty).
    func askAI(_ question: String, title: String? = nil, model chosen: AIModel? = nil) {
        let ai = QuickAI.shared
        ai.controller = self
        let model = chosen ?? AIModel.from(key: settings.aiModel)
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { ai.turns = []; ai.answer = ""; ai.error = nil; ai.model = model; ai.title = nil }
        else { ai.start(q, model: model, effort: settings.aiQuickEffort, title: title) }
        var page = LauncherPage(title: title ?? "Ask AI", placeholder: q.isEmpty ? "Ask anything…" : "Ask a follow-up…",
                                icon: .symbol("sparkles", .purple), kind: .list({ [weak self] q in
            await MainActor.run { self?.quickAISections(q) ?? [] }
        }))
        page.layout = .answer
        push(page)
        query = ""
    }

    private func quickAISections(_ q: String) -> [SearchSection] {
        let ai = QuickAI.shared
        let typed = q.trimmingCharacters(in: .whitespacesAndNewlines)
        let effort = settings.aiQuickEffort
        var actions: [LauncherAction] = []
        if !typed.isEmpty {
            actions.append(LauncherAction(ai.turns.isEmpty ? "Ask" : "Ask Follow-up", symbol: "paperplane") { c in
                if ai.turns.isEmpty { ai.start(typed, model: AIModel.from(key: c.settings.aiModel), effort: effort) } else { ai.followUp(typed, effort: effort) }
                c.query = ""
                c.refreshPage()
            })
        }
        if !ai.answer.isEmpty {
            actions.append(LauncherAction("Copy Answer", symbol: "doc.on.doc", shortcut: .cmdShift("c")) { c in c.copyToClipboard(ai.answer, label: "Answer") })
            actions.append(LauncherAction("Paste Answer", symbol: "doc.on.clipboard", shortcut: .cmdReturn) { c in c.paste(ai.answer) })
        }
        if ai.running {
            actions.append(LauncherAction("Stop", symbol: "stop.circle", shortcut: .cmd(".")) { c in ai.stop(); c.refreshPage() })
        } else if !ai.turns.isEmpty {
            actions.append(LauncherAction("Regenerate", symbol: "arrow.clockwise", shortcut: .cmd("r")) { c in ai.regenerate(effort: effort); c.refreshPage() })
        }
        if !ai.turns.isEmpty {
            actions.append(LauncherAction("Continue in Chat", symbol: "bubble.left.and.bubble.right", shortcut: .cmd("o")) { c in
                c.hide()
                AIChatWindow.shared.open(transcript: ai.transcript, model: ai.model)
            })
        }
        actions.append(LauncherAction("Change Model…", symbol: "cpu", shortcut: .cmd("m")) { c in c.pickAIModel() })
        guard !actions.isEmpty else { return [] }
        return [SearchSection(title: "", items: [SearchItem(id: "quick-ai", title: ai.title ?? ai.question, icon: .symbol("sparkles", .purple), kind: .info, actions: actions)])]
    }

    /// A list page of Claude and Ollama models; picking one makes it the default.
    func pickAIModel() {
        push(LauncherPage(title: "Choose Model", placeholder: "Search models…", icon: .symbol("cpu", .gray), kind: .list({ [weak self] q in
            let ollama = await AIService.shared.ollamaModels()
            return await MainActor.run {
                guard let self else { return [] }
                let current = self.settings.aiModel
                func item(_ m: AIModel) -> SearchItem {
                    SearchItem(id: "model:" + m.key, title: m.name,
                               subtitle: m.provider == .claude ? String(format: "$%g / $%g per million tokens", m.price.0, m.price.1) : "Runs on this Mac",
                               icon: m.provider == .claude ? .symbol("sparkles", .orange) : .symbol("desktopcomputer", .gray),
                               kind: .info, accessory: m.key == current ? "Current" : nil,
                               actions: [LauncherAction("Use This Model", symbol: "checkmark") { c in
                                   c.settings.aiModel = m.key
                                   QuickAI.shared.model = m
                                   c.pop()
                                   c.showToast("Using \(m.name)")
                               }])
                }
                let f = { (m: AIModel) in q.isEmpty || m.name.localizedCaseInsensitiveContains(q) }
                var out = [SearchSection(title: "Claude", items: AIModel.claude.filter(f).map(item))]
                out.append(SearchSection(title: "Ollama", items: ollama.isEmpty
                    ? [SearchItem(id: "model:none", title: "No local models found", subtitle: "Install Ollama and pull a model, e.g. ollama pull llama3.2",
                                  icon: .symbol("desktopcomputer", .gray), kind: .info, actions: [])]
                    : ollama.filter(f).map(item)))
                return out
            }
        })))
    }
}

/// The full-width answer on the Ask AI page.
struct AnswerPane: View {
    @ObservedObject var session: QuickAI

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(session.turns.enumerated()), id: \.offset) { i, turn in
                        if turn.role == .user {
                            Text(i == 0 ? (session.title ?? turn.text) : turn.text).lineLimit(i == 0 && session.title == nil ? 6 : nil).font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, i == 0 ? 0 : 6)
                        } else {
                            MarkdownView(text: turn.text)
                        }
                    }
                    if session.turns.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Ask anything").font(.system(size: 15, weight: .semibold))
                            Text("Type a question and press ↵. Answers come from \(session.model.name); change it with ⌘M.")
                                .font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                    } else if let error = session.error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 13)).foregroundStyle(.orange)
                    } else if session.answer.isEmpty && session.running {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Thinking…").foregroundStyle(.secondary) }
                            .font(.system(size: 13))
                    } else {
                        MarkdownView(text: session.answer)
                    }
                    HStack(spacing: 6) {
                        Image(systemName: session.model.provider == .claude ? "sparkles" : "desktopcomputer")
                        Text(session.model.name)
                    }
                    .font(.system(size: 11.5)).foregroundStyle(.tertiary)
                    .opacity(session.turns.isEmpty ? 0 : 1)
                    Color.clear.frame(height: LauncherController.footerHeight).id("end")
                }
                .padding(.horizontal, LauncherController.iconColumn + 4)
                .padding(.top, 6)
            }
            .onChange(of: session.answer) { _, _ in
                if session.running { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }
}
