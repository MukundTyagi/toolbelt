import XCTest
import AppKit
@testable import Toolbelt

/// Serves canned responses for api.anthropic.com and Ollama.
final class MockAIProtocol: URLProtocol {
    nonisolated(unsafe) static var body = ""
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var lastRequest: [String: Any]?
    nonisolated(unsafe) static var lastHeaders: [String: String] = [:]

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "api.anthropic.com" || request.url?.port == 11434
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody
        if data == nil, let s = request.httpBodyStream {
            s.open(); var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
            while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; d.append(buf, count: n) }
            s.close(); data = d
        }
        Self.lastRequest = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        Self.lastHeaders = request.allHTTPHeaderFields ?? [:]
        let resp = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class LauncherM3Tests: XCTestCase {
    private let testFeature = "Toolbelt Test"

    override func setUp() async throws {
        URLProtocol.registerClass(MockAIProtocol.self)
        AIService.shared.keyProvider = { "test-key" }
        MockAIProtocol.status = 200
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(MockAIProtocol.self)
        AIService.shared.keyProvider = { AIKeychain.apiKey }
        LauncherStore.shared.exec("DELETE FROM ai_usage WHERE feature = ?", [.text(testFeature)])
    }

    private func sse(_ events: [[String: Any]]) -> String {
        events.map { e in
            let d = try! JSONSerialization.data(withJSONObject: e)
            return "event: \(e["type"]!)\ndata: \(String(data: d, encoding: .utf8)!)\n\n"
        }.joined()
    }

    // MARK: Claude client

    func testClaudeStreamsTextRecordsUsageAndKeepsBlocks() async throws {
        MockAIProtocol.body = sse([
            ["type": "message_start", "message": ["id": "msg_1", "model": "claude-opus-5-5", "usage": ["input_tokens": 1000, "output_tokens": 1]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "sig123"]],
            ["type": "content_block_stop", "index": 0],
            ["type": "content_block_start", "index": 1, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": "Hello"]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "text_delta", "text": " world"]],
            ["type": "content_block_stop", "index": 1],
            ["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 500]],
            ["type": "message_stop"],
        ])
        var text = "", raw: String?, input = 0, output = 0
        for try await e in AIService.shared.stream([AIMessage(role: .user, text: "hi")], model: AIModel.claude[0], effort: "low", feature: testFeature) {
            switch e {
            case .text(let t): text += t
            case .done(_, let i, let o, _, let r): input = i; output = o; raw = r
            }
        }
        XCTAssertEqual(text, "Hello world")
        XCTAssertEqual(input, 1000)
        XCTAssertEqual(output, 500)
        // Request shape: version header, key, model, effort, fallbacks, no sampling parameters.
        let req = try XCTUnwrap(MockAIProtocol.lastRequest)
        XCTAssertEqual(req["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(req["stream"] as? Bool, true)
        XCTAssertEqual((req["output_config"] as? [String: Any])?["effort"] as? String, "low")
        XCTAssertEqual(req["fallbacks"] as? String, "default")
        XCTAssertNil(req["temperature"])
        XCTAssertNil(req["thinking"])
        XCTAssertEqual(MockAIProtocol.lastHeaders["anthropic-version"], "2026-10-21")
        XCTAssertEqual(MockAIProtocol.lastHeaders["x-api-key"], "test-key")
        XCTAssertEqual(MockAIProtocol.lastHeaders["anthropic-beta"], "server-side-fallback-2026-07-01")
        // The reply's blocks come back unchanged on the next turn, thinking signature included.
        let replay = AIMessage(role: .assistant, text: text, raw: raw)
        let blocks = try XCTUnwrap(replay.claudeContent as? [[String: Any]])
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks[0]["type"] as? String, "thinking")
        XCTAssertEqual(blocks[0]["signature"] as? String, "sig123")
        XCTAssertEqual(blocks[1]["text"] as? String, "Hello world")
        // Usage: 1000 in × $4/M + 500 out × $20/M = $0.014.
        let row = LauncherStore.shared.query("SELECT input, output, cost FROM ai_usage WHERE feature = ? ORDER BY id DESC LIMIT 1", [.text(testFeature)]).first
        XCTAssertEqual(row?[0].int, 1000)
        XCTAssertEqual(row?[2].real ?? 0, 0.014, accuracy: 1e-9)
    }

    func testFallbackKeepsTextAndHaikuSendsNoFallbacks() async throws {
        MockAIProtocol.body = sse([
            ["type": "message_start", "message": ["model": "claude-sonnet-5-5", "usage": ["input_tokens": 10]]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": "Part one. "]],
            ["type": "content_block_start", "index": 1, "content_block": ["type": "fallback", "from": ["model": "claude-sonnet-5-5"], "to": ["model": "claude-sonnet-5"]]],
            ["type": "content_block_start", "index": 2, "content_block": ["type": "text", "text": ""]],
            ["type": "content_block_delta", "index": 2, "delta": ["type": "text_delta", "text": "Part two."]],
            ["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 5]],
        ])
        let text = try await AIService.shared.complete([AIMessage(role: .user, text: "x")], model: AIModel.claude[1], feature: testFeature)
        XCTAssertEqual(text, "Part one. Part two.")

        MockAIProtocol.body = sse([["type": "message_delta", "delta": ["stop_reason": "end_turn"], "usage": ["output_tokens": 1]]])
        _ = try await AIService.shared.complete([AIMessage(role: .user, text: "x")], model: AIModel.claude[2], feature: testFeature)
        XCTAssertNil(MockAIProtocol.lastRequest?["fallbacks"])
        XCTAssertNil(MockAIProtocol.lastHeaders["anthropic-beta"])
    }

    func testRefusalAndHTTPErrorsSurface() async {
        MockAIProtocol.body = sse([["type": "message_delta", "delta": ["stop_reason": "refusal", "stop_details": ["type": "refusal", "explanation": "nope"]],
                                    "usage": ["output_tokens": 0]]])
        do {
            _ = try await AIService.shared.complete([AIMessage(role: .user, text: "x")], model: AIModel.claude[0], feature: testFeature)
            XCTFail("expected a refusal")
        } catch { XCTAssertTrue(error.localizedDescription.contains("declined")) }

        MockAIProtocol.status = 401
        MockAIProtocol.body = #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#
        do {
            _ = try await AIService.shared.complete([AIMessage(role: .user, text: "x")], model: AIModel.claude[0], feature: testFeature)
            XCTFail("expected 401")
        } catch { XCTAssertTrue(error.localizedDescription.contains("API key")) }

        AIService.shared.keyProvider = { nil }
        do {
            _ = try await AIService.shared.complete([AIMessage(role: .user, text: "x")], model: AIModel.claude[0], feature: testFeature)
            XCTFail("expected no key")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Settings")) }
    }

    func testOllamaStreamsNDJSON() async throws {
        MockAIProtocol.body = [
            #"{"message":{"role":"assistant","content":"Hi"},"done":false}"#,
            #"{"message":{"role":"assistant","content":" there"},"done":false}"#,
            #"{"message":{"role":"assistant","content":""},"done":true,"prompt_eval_count":12,"eval_count":3}"#,
        ].joined(separator: "\n") + "\n"
        let m = AIModel.from(key: "ollama:llama3.2")
        XCTAssertEqual(m.provider, .ollama)
        XCTAssertEqual(m.price.0, 0)
        let text = try await AIService.shared.complete([AIMessage(role: .user, text: "x")], model: m, feature: testFeature)
        XCTAssertEqual(text, "Hi there")
        let msgs = MockAIProtocol.lastRequest?["messages"] as? [[String: Any]]
        XCTAssertEqual(msgs?.first?["role"] as? String, "system")
        XCTAssertEqual(msgs?.last?["content"] as? String, "x")
    }

    func testModelKeysAndImageContent() throws {
        XCTAssertEqual(AIModel.from(key: "claude:claude-haiku-5-5").name, "Claude Haiku 5.5")
        XCTAssertEqual(AIModel.from(key: "garbage"), AIModel.defaultModel)
        XCTAssertEqual(AIModel.defaultModel.id, "claude-opus-5-5")
        // A user message with an image becomes image + text blocks.
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("toolbelt-test-\(UUID().uuidString).png").path
        let img = NSImage(size: NSSize(width: 20, height: 10), flipped: false) { r in NSColor.red.setFill(); r.fill(); return true }
        let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        defer { try? FileManager.default.removeItem(atPath: path) }
        let content = try XCTUnwrap(AIMessage(role: .user, text: "what?", images: [path]).claudeContent as? [[String: Any]])
        XCTAssertEqual(content.first?["type"] as? String, "image")
        XCTAssertEqual((content.first?["source"] as? [String: Any])?["media_type"] as? String, "image/png")
        XCTAssertEqual(content.last?["text"] as? String, "what?")
        XCTAssertEqual(AIMessage(role: .user, text: "plain").claudeContent as? String, "plain")
    }

    // MARK: Markdown

    func testMarkdownBlocks() {
        let blocks = MarkdownView.parse("# Title\n\nSome **bold** text\nmore\n\n- one\n  - two\n1. first\n> quote\n```swift\nlet x = 1\n```\n---")
        XCTAssertEqual(blocks, [
            .heading(1, "Title"), .paragraph("Some **bold** text\nmore"), .bullet("•", 0, "one"), .bullet("•", 1, "two"),
            .bullet("1.", 0, "first"), .quote("quote"), .code("swift", "let x = 1"), .rule,
        ])
        XCTAssertEqual(MarkdownView.parse("```\nunterminated"), [.code("", "unterminated")])
    }

    // MARK: Chats and commands

    func testChatStoreLifecycle() throws {
        let id = ChatStore.create(title: "Toolbelt Test chat", model: AIModel.claude[0].key, project: nil)
        defer { ChatStore.delete(id) }
        ChatStore.append(AIMessage(role: .user, text: "Toolbelt Test question zebra"), to: id)
        let a = ChatStore.append(AIMessage(role: .assistant, text: "answer", raw: "[{\"type\":\"text\",\"text\":\"answer\"}]"), to: id)
        XCTAssertEqual(ChatStore.messages(id).count, 2)
        XCTAssertEqual(ChatStore.messages(id).last?.message.raw, "[{\"type\":\"text\",\"text\":\"answer\"}]")
        XCTAssertTrue(ChatStore.chats(search: "zebra").contains { $0.id == id })
        ChatStore.truncate(chat: id, from: a)
        XCTAssertEqual(ChatStore.messages(id).count, 1)
        var c = try XCTUnwrap(ChatStore.chat(id))
        c.archived = true
        ChatStore.update(c)
        XCTAssertFalse(ChatStore.chats().contains { $0.id == id })
        XCTAssertTrue(ChatStore.chats(archived: true).contains { $0.id == id })
        XCTAssertTrue(ChatStore.markdown(id).contains("**You:** Toolbelt Test question zebra"))
        XCTAssertEqual(ChatSession.title(for: "one two three four five six seven eight nine ten"), "one two three four five six seven eight")
    }

    func testAICommandsSeededAndResolve() {
        let all = AICommandStore.all()
        XCTAssertTrue(all.contains { $0.name == "Fix Spelling and Grammar" && $0.output == .replace })
        let cmd = AICommandStore.builtIns.first { $0.name == "Write a Reply" }!
        XCTAssertEqual(Placeholders.arguments(in: cmd.prompt).map(\.name), ["intent"])
        var ctx = Placeholders.Context()
        ctx.arguments = ["intent": "yes"]
        ctx.selection = { "Can you come?" }
        let prompt = Placeholders.resolve(cmd.prompt, context: ctx).text
        XCTAssertTrue(prompt.contains("What I want to say: yes."))
        XCTAssertTrue(prompt.hasSuffix("Can you come?"))
    }

    // MARK: Notes

    func testNotesStoreTrashRestorePinAndExport() throws {
        let n = NoteStore.create("# Toolbelt Test note\n\nbody words here")
        defer { NoteStore.deleteForever(n.id) }
        XCTAssertEqual(n.title, "Toolbelt Test note")
        XCTAssertEqual(n.words, 6)
        NoteStore.save(id: n.id, body: "# Toolbelt Test note\n\nchanged quokka")
        XCTAssertTrue(NoteStore.all(search: "quokka").contains { $0.id == n.id })
        let previousPin = NoteStore.pinned(9)
        if previousPin == nil {
            NoteStore.setPin(9, for: n.id)
            XCTAssertEqual(NoteStore.pinned(9)?.id, n.id)
        }
        NoteStore.trash(n.id)
        XCTAssertFalse(NoteStore.all().contains { $0.id == n.id })
        XCTAssertTrue(NoteStore.all(deleted: true).contains { $0.id == n.id })
        XCTAssertNil(NoteStore.get(n.id)?.pin, "trashing unpins")
        NoteStore.restore(n.id)
        XCTAssertTrue(NoteStore.all().contains { $0.id == n.id })
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("toolbelt-test-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(NoteStore.export([NoteStore.get(n.id)!, NoteStore.get(n.id)!], to: dir), 2)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(names, ["Toolbelt Test note 2.md", "Toolbelt Test note.md"])
    }

    // MARK: Focus

    func testFocusRules() {
        var c = FocusConfig()
        c.sites = ["x.com", "reddit.com"]
        c.apps = ["com.tinyspeck.slackmacgap"]
        XCTAssertTrue(c.blocks(host: "www.reddit.com"))
        XCTAssertTrue(c.blocks(host: "old.reddit.com"))
        XCTAssertFalse(c.blocks(host: "notreddit.com"))
        XCTAssertTrue(c.blocks(app: "com.tinyspeck.slackmacgap"))
        XCTAssertFalse(c.blocks(app: "com.apple.Safari"))
        c.mode = .allow
        XCTAssertFalse(c.blocks(host: "x.com"))
        XCTAssertTrue(c.blocks(host: "youtube.com"))
        XCTAssertTrue(c.blocks(app: "com.apple.Safari"))
        XCTAssertFalse(c.blocks(app: "com.apple.finder"), "Finder is never blocked")
        XCTAssertFalse(c.blocks(app: Bundle.main.bundleIdentifier ?? "com.toolbelt"), "Toolbelt is never blocked")
    }

    // MARK: Language

    func testLanguageDetection() {
        XCTAssertEqual(Translator.detect("Où est la gare, s'il vous plaît ? Je suis perdu."), "fr")
        XCTAssertEqual(Translator.detect("¿Dónde está la estación de tren? Estoy perdido."), "es")
        XCTAssertEqual(Dictation.vocabulary("Toolbelt, Kubernetes\nAnya,, "), ["Toolbelt", "Kubernetes", "Anya"])
    }

    // MARK: Script widgets

    func testScriptWidgetTemplates() {
        if case .list(let items, let tiles) = ScriptWidget.parse(#"{"template":"list","items":[{"title":"A","url":"https://a"},{"title":"B"}]}"#, status: 0, error: "", into: nil) {
            XCTAssertEqual(items.map(\.title), ["A", "B"]); XCTAssertFalse(tiles)
        } else { XCTFail("list") }
        if case .stats(let s) = ScriptWidget.parse(#"{"template":"stats","stats":[{"label":"CPU","value":42,"fraction":0.42,"color":"green"}]}"#, status: 0, error: "", into: nil) {
            XCTAssertEqual(s.first?.value, "42"); XCTAssertEqual(s.first?.fraction, 0.42)
        } else { XCTFail("stats") }
        if case .chart(let c) = ScriptWidget.parse(#"{"template":"chart","title":"T","value":"9","points":[1,2.5,3]}"#, status: 0, error: "", into: nil) {
            XCTAssertEqual(c.points, [1, 2.5, 3])
        } else { XCTFail("chart") }
        if case .empty(_, let msg, _) = ScriptWidget.parse("not json", status: 0, error: "", into: nil) { XCTAssertTrue(msg.contains("JSON")) } else { XCTFail("bad json") }
        if case .empty(_, let msg, _) = ScriptWidget.parse("", status: 2, error: "boom", into: nil) { XCTAssertTrue(msg.contains("failed")) } else { XCTFail("status") }
        let cmd = ScriptCommand.parse(path: "/tmp/w.sh", text: "#!/bin/bash\n# @raycast.title Weather\n# @toolbelt.widget true\n# @raycast.refreshTime 5m\n")
        XCTAssertEqual(cmd?.isWidget, true)
        XCTAssertEqual(cmd?.refreshTime, 300)
    }

    // MARK: Screenshots (real Vision OCR on a generated image)

    func testScreenshotIndexFindsTextInImage() async throws {
        XCTAssertTrue(ScreenshotIndex.isScreenshot("Screenshot 2026-12-10 at 10.00.00.png"))
        XCTAssertTrue(ScreenshotIndex.isScreenshot("CleanShot 2026-12-10.jpg"))
        XCTAssertFalse(ScreenshotIndex.isScreenshot("holiday.png"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("toolbelt-test-shots-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("Screenshot Toolbelt Test.png").path
        defer {
            LauncherStore.shared.exec("DELETE FROM screenshots WHERE path LIKE '%Screenshot Toolbelt Test.png'")
            try? FileManager.default.removeItem(at: dir)
        }
        let img = NSImage(size: NSSize(width: 900, height: 200), flipped: false) { r in
            NSColor.white.setFill(); r.fill()
            ("INVOICE NUMBER 4821" as NSString).draw(at: NSPoint(x: 40, y: 70), withAttributes: [.font: NSFont.systemFont(ofSize: 56, weight: .bold), .foregroundColor: NSColor.black])
            return true
        }
        try NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
        ScreenshotIndex.shared.update(folder: dir)
        for _ in 0..<100 where ScreenshotIndex.shared.indexing { try await Task.sleep(nanoseconds: 100_000_000) }
        let name = (path as NSString).lastPathComponent
        let indexed = LauncherStore.shared.query("SELECT path, text FROM screenshots WHERE path LIKE ?", [.text("%" + name)])
        let hits = ScreenshotIndex.search("invoice 4821")
        XCTAssertTrue(hits.contains { $0.path.hasSuffix(name) }, "OCR text should be searchable; indexed: \(indexed.map { "\($0[0].text ?? "") = \($0[1].text ?? "")" })")
        XCTAssertTrue(ScreenshotIndex.search("invoice zzzz").allSatisfy { !$0.path.hasSuffix(name) })
    }

    // MARK: Sync

    func testSyncMergeNotesAndAdditions() throws {
        let created = Date().addingTimeInterval(-1000).timeIntervalSince1970
        let p = CloudSync.Payload(device: "Toolbelt Test Mac", exported: Date().timeIntervalSince1970,
                                  snippets: [.init(name: "Toolbelt Test snippet", keyword: ";tbt", text: "hello")],
                                  quicklinks: [], notes: [.init(created: created, updated: created + 10, deleted: nil, body: "Toolbelt Test synced v1", day: nil)],
                                  aiCommands: [], settingsChanged: 0, settings: ["launcher.compact": .bool(true)])
        defer {
            for s in LauncherStore.shared.snippets() where s.name == "Toolbelt Test snippet" { LauncherStore.shared.deleteSnippet(id: s.id) }
            LauncherStore.shared.exec("DELETE FROM notes WHERE body LIKE 'Toolbelt Test synced%'")
        }
        let compactBefore = UserDefaults.standard.object(forKey: "launcher.compact")
        var r = CloudSync.Report()
        CloudSync.merge(p, into: &r)
        XCTAssertEqual(r.snippets, 1)
        XCTAssertEqual(r.notes, 1)
        XCTAssertFalse(r.settings, "older settings don't overwrite this Mac's")
        XCTAssertEqual(UserDefaults.standard.object(forKey: "launcher.compact") as? Bool, compactBefore as? Bool)
        // Merging again changes nothing; a newer edit wins; an older one doesn't.
        var r2 = CloudSync.Report()
        CloudSync.merge(p, into: &r2)
        XCTAssertEqual(r2.snippets + r2.notes, 0)
        var newer = p
        newer.notes[0].updated += 100
        newer.notes[0].body = "Toolbelt Test synced v2"
        var r3 = CloudSync.Report()
        CloudSync.merge(newer, into: &r3)
        XCTAssertEqual(r3.notes, 1)
        XCTAssertTrue(NoteStore.all(search: "Toolbelt Test synced v2").count == 1)
        XCTAssertTrue(NoteStore.all(search: "Toolbelt Test synced v1").isEmpty)
        XCTAssertFalse(CloudSync.syncs("launcher.files.scopes"))
        XCTAssertFalse(CloudSync.syncs("launcher.hyper"))
        XCTAssertTrue(CloudSync.syncs("launcher.ai.model"))
        // A full round trip into a scratch folder writes this Mac's file.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("toolbelt-test-sync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let report = try CloudSync.sync(folder: dir)
        XCTAssertEqual(report.devices, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(CloudSync.device + ".json").path))
    }

    // MARK: Themes

    func testThemesParse() {
        XCTAssertGreaterThanOrEqual(LauncherTheme.builtIns.count, 8)
        for t in LauncherTheme.builtIns where !t.accent.isEmpty { XCTAssertNotNil(ColorParser.parse(t.accent), t.name) }
        let t = LauncherTheme(name: "Toolbelt Test", accent: "#FF0000", tint: "", tintOpacity: 0, appearance: "dark")
        let back = try? JSONDecoder().decode(LauncherTheme.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back, t)
        XCTAssertEqual(t.nsAppearance?.name, .darkAqua)
    }
}
