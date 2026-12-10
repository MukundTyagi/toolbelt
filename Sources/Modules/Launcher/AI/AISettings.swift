import SwiftUI

struct AISettingsSection: View {
    @ObservedObject var settings: LauncherSettings
    @State private var keyField = ""
    @State private var hasKey = AIKeychain.apiKey != nil
    @State private var ollama: [AIModel] = []
    @State private var status = ""
    @State private var testing = false
    @AppStorage("launcher.ai.archiveDays") private var archiveDays = 30

    var body: some View {
        Section("AI") {
            HStack {
                if hasKey {
                    Label("Anthropic API key saved in your Keychain", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    Spacer()
                    Button("Remove") { AIKeychain.setAPIKey(nil); hasKey = false; status = "" }
                } else {
                    SecureField("Anthropic API key", text: $keyField)
                    Button("Save") {
                        AIKeychain.setAPIKey(keyField.trimmingCharacters(in: .whitespacesAndNewlines))
                        keyField = ""
                        hasKey = AIKeychain.apiKey != nil
                    }
                    .disabled(keyField.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Picker("Default model", selection: $settings.aiModel) {
                ForEach(AIModel.claude) { m in Text("\(m.name)  ($\(m.price.0, specifier: "%g") / $\(m.price.1, specifier: "%g") per M tokens)").tag(m.key) }
                ForEach(ollama) { m in Text("\(m.name) (Ollama, on this Mac)").tag(m.key) }
                if !AIModel.claude.contains(where: { $0.key == settings.aiModel }) && !ollama.contains(where: { $0.key == settings.aiModel }) {
                    Text(AIModel.from(key: settings.aiModel).name).tag(settings.aiModel)
                }
            }
            Picker("Quick AI effort", selection: $settings.aiQuickEffort) {
                Text("Low (fastest)").tag("low"); Text("Medium").tag("medium"); Text("High").tag("high")
            }
            Picker("AI Chat effort", selection: $settings.aiChatEffort) {
                Text("Low").tag("low"); Text("Medium").tag("medium"); Text("High").tag("high"); Text("Extra high").tag("xhigh")
            }
            Toggle("Tab in the launcher asks AI", isOn: $settings.aiTabToAsk)
            Picker("Archive chats untouched for", selection: $archiveDays) {
                Text("Never").tag(0); Text("7 days").tag(7); Text("30 days").tag(30); Text("90 days").tag(90)
            }
            HStack {
                TextField("Ollama address", text: $settings.ollamaURL)
                Button(testing ? "Checking…" : "Check Ollama") {
                    testing = true
                    Task {
                        ollama = await AIService.shared.ollamaModels()
                        status = ollama.isEmpty ? "Ollama isn't reachable, or has no models." : "Found \(ollama.count) model\(ollama.count == 1 ? "" : "s")."
                        testing = false
                    }
                }
            }
            if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
            let month = AIUsage.totals(since: Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: Date()))!)
            LabeledContent("This month") {
                Text("\(month.requests) requests · \(month.input + month.output) tokens · \(month.cost, format: .currency(code: "USD"))")
            }
            Text("Claude requests go straight from this Mac to Anthropic with your key, and are billed to your Anthropic account. Ollama models run locally. Get a key at console.anthropic.com → API Keys.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task { ollama = await AIService.shared.ollamaModels() }
    }
}
