import AppKit
import Security

// MARK: - Models

enum AIProvider: String, CaseIterable, Codable { case claude, ollama }

struct AIModel: Hashable, Identifiable, Codable {
    var provider: AIProvider
    var id: String
    var name: String
    /// $ per million tokens (input, output); Ollama runs locally and is free.
    var price: (Double, Double) {
        switch id {
        case "claude-opus-5-5": return (4, 20)
        case "claude-sonnet-5-5": return (2, 10)
        case "claude-haiku-5-5": return (0.10, 0.50)
        default: return (0, 0)
        }
    }

    static let claude: [AIModel] = [
        AIModel(provider: .claude, id: "claude-opus-5-5", name: "Claude Opus 5.5"),
        AIModel(provider: .claude, id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5"),
        AIModel(provider: .claude, id: "claude-haiku-5-5", name: "Claude Haiku 5.5"),
    ]
    static let defaultModel = claude[0]

    /// Stored as "claude:<id>" or "ollama:<id>".
    var key: String { "\(provider.rawValue):\(id)" }
    static func from(key: String) -> AIModel {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let p = AIProvider(rawValue: parts[0]) else { return defaultModel }
        if p == .claude { return claude.first { $0.id == parts[1] } ?? defaultModel }
        return AIModel(provider: .ollama, id: parts[1], name: parts[1])
    }
}

struct AIMessage: Codable, Equatable {
    enum Role: String, Codable { case user, assistant }
    var role: Role
    var text: String
    /// Image files sent with a user message.
    var images: [String] = []
    /// For Claude replies: the exact content blocks (JSON), replayed unchanged on the next turn
    /// so thinking blocks stay valid.
    var raw: String? = nil

    init(role: Role, text: String, images: [String] = [], raw: String? = nil) {
        self.role = role; self.text = text; self.images = images; self.raw = raw
    }

    /// Content for the Messages API.
    var claudeContent: Any {
        if role == .assistant, let raw, let d = raw.data(using: .utf8),
           let blocks = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]], !blocks.isEmpty { return blocks }
        let imgs: [[String: Any]] = images.compactMap { path in
            guard let data = AIMessage.imageData(path) else { return nil }
            return ["type": "image", "source": ["type": "base64", "media_type": data.1, "data": data.0.base64EncodedString()]]
        }
        if imgs.isEmpty { return text }
        return imgs + [["type": "text", "text": text.isEmpty ? "Describe this image." : text]]
    }

    /// PNG/JPEG bytes, downscaled so the long side is at most 1568 px.
    static func imageData(_ path: String) -> (Data, String)? {
        guard let img = NSImage(contentsOfFile: path), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        let w = CGFloat(rep.pixelsWide), h = CGFloat(rep.pixelsHigh)
        let scale = min(1, 1568 / max(w, h, 1))
        var out = rep
        if scale < 1, let small = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * scale), pixelsHigh: Int(h * scale),
                                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: small)
            rep.draw(in: NSRect(x: 0, y: 0, width: w * scale, height: h * scale))
            NSGraphicsContext.restoreGraphicsState()
            out = small
        }
        let jpeg = path.lowercased().hasSuffix(".jpg") || path.lowercased().hasSuffix(".jpeg")
        guard let data = out.representation(using: jpeg ? .jpeg : .png, properties: jpeg ? [.compressionFactor: 0.85] : [:]) else { return nil }
        return (data, jpeg ? "image/jpeg" : "image/png")
    }
}

enum AIEvent {
    case text(String)
    /// `raw` is the reply's content blocks as JSON (Claude only), to store with the message.
    case done(stop: String?, inputTokens: Int, outputTokens: Int, model: String, raw: String?)
}

enum AIError: LocalizedError {
    case noKey, http(Int, String), ollamaOffline(String), refused(String)
    var errorDescription: String? {
        switch self {
        case .noKey: return "Add your Anthropic API key in Settings → Launcher → AI, or switch to an Ollama model."
        case .http(let code, let msg): return msg.isEmpty ? "The request failed (HTTP \(code))." : msg
        case .ollamaOffline(let url): return "Ollama isn't running at \(url). Start it with `ollama serve`, or pick a Claude model."
        case .refused(let why): return why.isEmpty ? "Claude declined to answer this request." : "Claude declined to answer this request: \(why)"
        }
    }
}

// MARK: - Keychain

enum AIKeychain {
    private static let service = "com.toolbelt.ai"
    private static let account = "anthropic-api-key"

    static var apiKey: String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        let s = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (s?.isEmpty ?? true) ? nil : s
    }

    static func setAPIKey(_ key: String?) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard let key, !key.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Service

/// Streams answers from Claude (Messages API, server-sent events) or a local Ollama model.
final class AIService: @unchecked Sendable {
    static let shared = AIService()
    /// Where the Anthropic key comes from (tests swap this).
    var keyProvider: () -> String? = { AIKeychain.apiKey }
    var ollamaURL: String { UserDefaults.standard.string(forKey: "launcher.ai.ollamaURL") ?? "http://localhost:11434" }

    static func systemPrompt(extra: String? = nil) -> String {
        let df = DateFormatter()
        df.dateStyle = .full
        var s = """
        You are the assistant built into Toolbelt, a Mac launcher. Answer directly and concisely; \
        use Markdown (short paragraphs, lists, fenced code blocks with a language) when it helps. \
        Today is \(df.string(from: Date())).
        """
        if let extra, !extra.isEmpty { s += "\n\n" + extra }
        return s
    }

    /// - effort: "low", "medium", "high" (Claude only).
    func stream(_ messages: [AIMessage], model: AIModel, system: String? = nil, effort: String = "medium",
                feature: String) -> AsyncThrowingStream<AIEvent, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    switch model.provider {
                    case .claude: try await self.claude(messages, model: model, system: system ?? Self.systemPrompt(), effort: effort, feature: feature, cont: cont)
                    case .ollama: try await self.ollama(messages, model: model, system: system ?? Self.systemPrompt(), feature: feature, cont: cont)
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// Collects a whole answer.
    func complete(_ messages: [AIMessage], model: AIModel, system: String? = nil, effort: String = "low", feature: String) async throws -> String {
        var text = ""
        for try await e in stream(messages, model: model, system: system, effort: effort, feature: feature) {
            switch e {
            case .text(let t): text += t
            case .done: break
            }
        }
        return text
    }

    // MARK: Claude

    private func claude(_ messages: [AIMessage], model: AIModel, system: String, effort: String, feature: String,
                        cont: AsyncThrowingStream<AIEvent, Error>.Continuation) async throws {
        guard let key = keyProvider() else { throw AIError.noKey }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        var body: [String: Any] = [
            "model": model.id,
            "max_tokens": 32000,
            "stream": true,
            "system": system,
            "messages": messages.map { ["role": $0.role.rawValue, "content": $0.claudeContent] },
            "output_config": ["effort": effort],
        ]
        // If a safety check declines the request, let the API retry it on a suitable model.
        if model.id != "claude-haiku-5-5" {
            req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            body["fallbacks"] = "default"
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            var raw = Data()
            for try await b in bytes { raw.append(b); if raw.count > 64_000 { break } }
            let json = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any]
            let msg = ((json?["error"] as? [String: Any])?["message"] as? String) ?? String(data: raw, encoding: .utf8) ?? ""
            if status == 401 { throw AIError.http(status, "Your Anthropic API key was rejected. Check it in Settings → Launcher → AI.") }
            throw AIError.http(status, msg)
        }

        var input = 0, output = 0, stop: String?, served = model.id, refusal = ""
        var blocks: [Int: [String: Any]] = [:]
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let data = payload.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let type = obj["type"] as? String else { continue }
            switch type {
            case "message_start":
                let m = obj["message"] as? [String: Any]
                served = (m?["model"] as? String) ?? served
                input = ((m?["usage"] as? [String: Any])?["input_tokens"] as? Int) ?? 0
            case "content_block_start":
                // A "fallback" block marks where another model took over; text already received stays valid.
                if let i = obj["index"] as? Int, let b = obj["content_block"] as? [String: Any] { blocks[i] = b }
            case "content_block_delta":
                let d = obj["delta"] as? [String: Any]
                let i = obj["index"] as? Int ?? -1
                switch d?["type"] as? String {
                case "text_delta":
                    if let t = d?["text"] as? String {
                        cont.yield(.text(t))
                        let prev = (blocks[i]?["text"] as? String) ?? ""
                        blocks[i]?["text"] = prev + t
                    }
                case "thinking_delta":
                    if let t = d?["thinking"] as? String {
                        let prev = (blocks[i]?["thinking"] as? String) ?? ""
                        blocks[i]?["thinking"] = prev + t
                    }
                case "signature_delta":
                    if let sig = d?["signature"] as? String { blocks[i]?["signature"] = sig }
                default: break
                }
            case "message_delta":
                if let s = (obj["delta"] as? [String: Any])?["stop_reason"] as? String { stop = s }
                if let sd = (obj["delta"] as? [String: Any])?["stop_details"] as? [String: Any] {
                    refusal = (sd["explanation"] as? String) ?? ""
                }
                if let o = (obj["usage"] as? [String: Any])?["output_tokens"] as? Int { output = o }
            case "error":
                let msg = ((obj["error"] as? [String: Any])?["message"] as? String) ?? "The stream ended with an error."
                throw AIError.http(500, msg)
            default: break
            }
        }
        AIUsage.record(provider: .claude, model: served, feature: feature, input: input, output: output)
        if stop == "refusal" { throw AIError.refused(refusal) }
        let ordered = blocks.keys.sorted().compactMap { blocks[$0] }
        let raw = (try? JSONSerialization.data(withJSONObject: ordered)).flatMap { String(data: $0, encoding: .utf8) }
        cont.yield(.done(stop: stop, inputTokens: input, outputTokens: output, model: served, raw: raw))
    }

    // MARK: Ollama

    private func ollama(_ messages: [AIMessage], model: AIModel, system: String, feature: String,
                        cont: AsyncThrowingStream<AIEvent, Error>.Continuation) async throws {
        guard let url = URL(string: ollamaURL + "/api/chat") else { throw AIError.ollamaOffline(ollamaURL) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let msgs: [[String: Any]] = [["role": "system", "content": system]] + messages.map { m in
            var d: [String: Any] = ["role": m.role.rawValue, "content": m.text]
            let imgs = m.images.compactMap { AIMessage.imageData($0)?.0.base64EncodedString() }
            if !imgs.isEmpty { d["images"] = imgs }
            return d
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["model": model.id, "messages": msgs, "stream": true])
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do { (bytes, response) = try await URLSession.shared.bytes(for: req) } catch { throw AIError.ollamaOffline(ollamaURL) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            var raw = Data()
            for try await b in bytes { raw.append(b); if raw.count > 16_000 { break } }
            let msg = ((try? JSONSerialization.jsonObject(with: raw)) as? [String: Any])?["error"] as? String
            throw AIError.http(status, msg ?? "Ollama returned HTTP \(status).")
        }
        var input = 0, output = 0
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let d = line.data(using: .utf8), let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
            if let err = obj["error"] as? String { throw AIError.http(500, err) }
            if let t = (obj["message"] as? [String: Any])?["content"] as? String, !t.isEmpty { cont.yield(.text(t)) }
            if obj["done"] as? Bool == true {
                input = obj["prompt_eval_count"] as? Int ?? 0
                output = obj["eval_count"] as? Int ?? 0
            }
        }
        AIUsage.record(provider: .ollama, model: model.id, feature: feature, input: input, output: output)
        cont.yield(.done(stop: "end_turn", inputTokens: input, outputTokens: output, model: model.id, raw: nil))
    }

    /// Installed Ollama models, or [] when Ollama isn't running.
    func ollamaModels() async -> [AIModel] {
        guard let url = URL(string: ollamaURL + "/api/tags") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 2
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let models = obj["models"] as? [[String: Any]] else { return [] }
        return models.compactMap { $0["name"] as? String }.sorted().map { AIModel(provider: .ollama, id: $0, name: $0) }
    }
}

// MARK: - Usage

enum AIUsage {
    struct Row { var date: Date; var provider: String; var model: String; var feature: String; var input: Int; var output: Int; var cost: Double }

    private static let ready: Bool = {
        LauncherStore.shared.exec("""
        CREATE TABLE IF NOT EXISTS ai_usage(id INTEGER PRIMARY KEY, ts REAL NOT NULL, provider TEXT NOT NULL, model TEXT NOT NULL,
            feature TEXT NOT NULL, input INTEGER NOT NULL, output INTEGER NOT NULL, cost REAL NOT NULL)
        """)
        return true
    }()

    static func record(provider: AIProvider, model: String, feature: String, input: Int, output: Int) {
        _ = ready
        let m = AIModel(provider: provider, id: model, name: model)
        let cost = Double(input) / 1_000_000 * m.price.0 + Double(output) / 1_000_000 * m.price.1
        LauncherStore.shared.exec("INSERT INTO ai_usage(ts, provider, model, feature, input, output, cost) VALUES(?,?,?,?,?,?,?)",
                                  [.real(Date().timeIntervalSince1970), .text(provider.rawValue), .text(model), .text(feature),
                                   .int(Int64(input)), .int(Int64(output)), .real(cost)])
        DispatchQueue.main.async { NotificationCenter.default.post(name: .aiUsageChanged, object: nil) }
    }

    /// Totals since a date: requests, tokens in/out, dollars.
    static func totals(since: Date) -> (requests: Int, input: Int, output: Int, cost: Double) {
        _ = ready
        let r = LauncherStore.shared.query("SELECT count(*), coalesce(sum(input),0), coalesce(sum(output),0), coalesce(sum(cost),0) FROM ai_usage WHERE ts >= ?",
                                           [.real(since.timeIntervalSince1970)]).first ?? []
        return (r[safe: 0]?.int ?? 0, r[safe: 1]?.int ?? 0, r[safe: 2]?.int ?? 0, r[safe: 3]?.real ?? 0)
    }

    /// Daily dollar totals for the last `days` days, oldest first.
    static func daily(days: Int) -> [Double] {
        _ = ready
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: Date()))!
        let rows = LauncherStore.shared.query("SELECT ts, cost FROM ai_usage WHERE ts >= ?", [.real(start.timeIntervalSince1970)])
        var out = Array(repeating: 0.0, count: days)
        for r in rows {
            guard let ts = r[0].real else { continue }
            let i = cal.dateComponents([.day], from: start, to: Date(timeIntervalSince1970: ts)).day ?? 0
            if out.indices.contains(i) { out[i] += r[1].real ?? 0 }
        }
        return out
    }
}

extension Notification.Name {
    static let aiUsageChanged = Notification.Name("toolbelt.aiUsageChanged")
    static let aiChatsChanged = Notification.Name("toolbelt.aiChatsChanged")
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
