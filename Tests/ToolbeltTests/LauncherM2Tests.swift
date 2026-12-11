import XCTest
import AppKit
@testable import Toolbelt

final class LauncherM2Tests: XCTestCase {

    // MARK: Placeholders

    private func ctx(_ args: [String: String] = [:]) -> Placeholders.Context {
        var c = Placeholders.Context()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        c.calendar = cal
        c.locale = Locale(identifier: "en_US_POSIX")
        c.now = ISO8601DateFormatter().date(from: "2026-12-10T12:00:00Z")!
        c.arguments = args
        c.clipboard = { $0 == 0 ? "clip0" : ($0 == 1 ? "clip1" : nil) }
        c.selection = { "selected" }
        c.snippet = { $0 == "sig" ? "Best, {argument name=\"who\" default=\"M\"}" : nil }
        return c
    }

    func testPlaceholdersResolve() {
        XCTAssertEqual(Placeholders.resolve("Hi {clipboard}, {clipboard offset=1}!", context: ctx()).text, "Hi clip0, clip1!")
        XCTAssertEqual(Placeholders.resolve("{date format=\"yyyy-MM-dd\"}", context: ctx()).text, "2026-12-10")
        XCTAssertEqual(Placeholders.resolve("{date offset=\"+2d -1M\" format=\"yyyy-MM-dd\"}", context: ctx()).text, "2026-11-12")
        XCTAssertEqual(Placeholders.resolve("{day}", context: ctx()).text, "Thursday")
        XCTAssertEqual(Placeholders.resolve("{selection | uppercase}", context: ctx()).text, "SELECTED")
        XCTAssertEqual(Placeholders.resolve("a {argument name=\"x\" default=\"z\"} b", context: ctx()).text, "a z b")
        XCTAssertEqual(Placeholders.resolve("{argument name=\"x\"}", context: ctx(["x": "y"])).text, "y")
        XCTAssertEqual(Placeholders.resolve("{snippet name=\"sig\"}", context: ctx()).text, "Best, M")
        XCTAssertEqual(Placeholders.resolve("{calculator expression=\"6*7\"}", context: ctx()).text, "42")
        XCTAssertEqual(Placeholders.resolve("unknown {thing} stays", context: ctx()).text, "unknown {thing} stays")
        XCTAssertEqual(Placeholders.resolve("{uuid}", context: ctx()).text.count, 36)
        // Cursor
        let r = Placeholders.resolve("Dear {cursor}, thanks", context: ctx())
        XCTAssertEqual(r.text, "Dear , thanks")
        XCTAssertEqual(r.cursorOffsetFromEnd, 8)
        // URL encoding of arguments
        var c = ctx(["query": "a b&c"])
        c.encodeArguments = true
        XCTAssertEqual(Placeholders.resolve("https://x.com/?q={argument name=\"query\"}", context: c).text, "https://x.com/?q=a%20b%26c")
        XCTAssertEqual(Placeholders.resolve("{argument name=\"query\" | raw}", context: c).text, "a b&c")
        XCTAssertEqual(Placeholders.resolve("{clipboard | json-stringify}", context: { var x = ctx(); x.clipboard = { _ in "say \"hi\"" }; return x }()).text, "\"say \\\"hi\\\"\"")
    }

    func testPlaceholderArguments() {
        let specs = Placeholders.arguments(in: "{argument name=\"q\"} {argument name=\"lang\" options=\"en, fr\" default=\"en\"} {argument name=\"q\"}")
        XCTAssertEqual(specs.map(\.name), ["q", "lang"])
        XCTAssertEqual(specs[1].options, ["en", "fr"])
        XCTAssertEqual(specs[1].defaultValue, "en")
        XCTAssertEqual(Placeholders.arguments(in: "https://google.com/search?q={query}").map(\.name), ["query"])
    }

    // MARK: Snippet matching

    func testSnippetMatcherModes() {
        var m = SnippetMatcher(keywords: [";sig", ";s"], mode: .delimiterKeep)
        XCTAssertNil(m.feed("hello ;sig"))
        XCTAssertEqual(m.feed(" "), SnippetMatcher.Match(keyword: ";sig", deleteCount: 5, trailing: " "))
        m = SnippetMatcher(keywords: [";sig"], mode: .delimiterDiscard)
        XCTAssertEqual(m.feed(";sig."), SnippetMatcher.Match(keyword: ";sig", deleteCount: 5, trailing: ""))
        m = SnippetMatcher(keywords: ["ty"], mode: .immediately)
        XCTAssertEqual(m.feed("ty"), SnippetMatcher.Match(keyword: "ty", deleteCount: 2, trailing: ""))
        // Not inside a word unless allowed.
        XCTAssertNil(m.feed("pretty"))
        m.reset()
        m.expandWithinWords = true
        XCTAssertNotNil(m.feed("pretty"))
        // Backspace edits the buffer.
        m = SnippetMatcher(keywords: [";a"], mode: .delimiterKeep)
        _ = m.feed(";b")
        m.backspace()
        XCTAssertNotNil(m.feed("a "))
        // Reset forgets.
        _ = m.feed(";a")
        m.reset()
        XCTAssertNil(m.feed(" "))
    }

    func testSnippetImporters() {
        let json = #"[{"name":"Sig","text":"Best","keyword":";sig"},{"text":"no name"}]"#.data(using: .utf8)!
        XCTAssertEqual(SnippetImporter.parseJSON(json), [.init(name: "Sig", keyword: ";sig", text: "Best"), .init(name: "no name", keyword: nil, text: "no name")])
        let yaml = """
        matches:
          - trigger: ":hi"
            replace: "Hello\\nthere"
          - trigger: ':addr'
            replace: |
              1 Main St
              Springfield
          - trigger: ":c"
            replace: "Hi $|$ bye"
        """
        let items = SnippetImporter.parseEspanso(yaml)
        XCTAssertEqual(items.map(\.keyword), [":hi", ":addr", ":c"])
        XCTAssertEqual(items[0].text, "Hello\nthere")
        XCTAssertEqual(items[1].text, "1 Main St\nSpringfield")
        XCTAssertEqual(items[2].text, "Hi {cursor} bye")
        let store = LauncherStore(url: nil)
        XCTAssertEqual(SnippetImporter.add(items, to: store), 3)
        XCTAssertEqual(SnippetImporter.add(items, to: store), 0)   // no duplicates
    }

    // MARK: Store

    func testStoreClipboardSnippetsQuicklinks() {
        let s = LauncherStore(url: nil)
        let a = s.upsertClip(kind: .text, text: "one", app: "x", appName: "X", hash: "h1", folder: nil, size: 3, meta: [:],
                             date: Date(timeIntervalSince1970: 100))
        XCTAssertTrue(a.isNew)
        _ = s.upsertClip(kind: .text, text: "two", app: nil, appName: nil, hash: "h2", folder: nil, size: 3, meta: [:], date: Date(timeIntervalSince1970: 200))
        let again = s.upsertClip(kind: .text, text: "one", app: nil, appName: nil, hash: "h1", folder: nil, size: 3, meta: [:], date: Date(timeIntervalSince1970: 300))
        XCTAssertFalse(again.isNew)
        XCTAssertEqual(s.recentClips(limit: 5).map(\.text), ["one", "two"])
        XCTAssertEqual(s.clipEntry(id: a.id)?.copies, 2)
        XCTAssertEqual(s.clipEntry(id: a.id)?.appName, "X")   // kept when re-copied without an app
        s.setClipPinned(true, id: again.id)
        XCTAssertEqual(s.deleteClips(where: "pinned=0"), [])   // returns folders; these entries have none
        XCTAssertEqual(s.clipCount(), 1)

        let id = s.saveSnippet(Snippet(id: 0, name: "Sig", keyword: ";sig", text: "Best", created: Date(), uses: 0))
        s.saveSnippet(Snippet(id: id, name: "Sig 2", keyword: "  ", text: "Best!", created: Date(), uses: 0))
        XCTAssertEqual(s.snippets().first?.name, "Sig 2")
        XCTAssertNil(s.snippets().first?.keyword)
        s.recordSnippetUse(id: id)
        XCTAssertEqual(s.snippets().first?.uses, 1)

        let q = s.saveQuicklink(Quicklink(id: 0, name: "GitHub", link: "https://github.com/search?q={argument name=\"query\"}", app: nil, tags: ["code", "git"]))
        XCTAssertEqual(s.quicklinks().first?.tags, ["code", "git"])
        XCTAssertEqual(s.quicklinks().first?.arguments.map(\.name), ["query"])
        s.deleteQuicklink(id: q)
        XCTAssertTrue(s.quicklinks().isEmpty)
    }

    @MainActor
    func testQuicklinkInlineArguments() {
        let links = [Quicklink(id: 1, name: "GitHub", link: "https://github.com/search?q={argument}", app: nil, tags: []),
                     Quicklink(id: 2, name: "Docs", link: "https://docs.example.com", app: nil, tags: [])]
        let hits = QuicklinksProvider.inlineMatches("github swift actors", links: links, aliases: [:])
        XCTAssertEqual(hits.map(\.title), ["GitHub: swift actors"])
        XCTAssertEqual(QuicklinksProvider.inlineMatches("gh swift", links: links, aliases: ["ql:1": "gh"]).map(\.id), ["ql:1"])
        XCTAssertTrue(QuicklinksProvider.inlineMatches("docs foo", links: links, aliases: [:]).isEmpty)   // no argument
    }

    // MARK: Clipboard capture

    @MainActor
    func testClipboardCaptureAndWriteBack() {
        let store = LauncherStore(url: nil)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let history = ClipboardHistory(store: store, folder: dir)
        let pb = NSPasteboard(name: NSPasteboard.Name("toolbelt-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }

        pb.clearContents(); pb.setString("https://example.com/a", forType: .string)
        history.capture(pb, app: "com.apple.Safari", appName: "Safari")
        pb.clearContents(); pb.setString("#ff8800", forType: .string)
        history.capture(pb, app: nil, appName: nil)
        pb.clearContents(); pb.setString("plain words", forType: .string)
        history.capture(pb, app: nil, appName: nil)
        // Secrets and password managers are skipped.
        pb.clearContents(); pb.setString("hunter2", forType: .string); pb.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        history.capture(pb, app: nil, appName: nil)
        pb.clearContents(); pb.setString("pw", forType: .string)
        history.capture(pb, app: "com.1password.1password", appName: "1Password")
        // Same text again moves it to the top.
        pb.clearContents(); pb.setString("https://example.com/a", forType: .string)
        history.capture(pb, app: nil, appName: nil)

        let entries = store.recentClips(limit: 10)
        XCTAssertEqual(entries.map(\.kind), [.link, .text, .color])
        XCTAssertEqual(entries.first?.copies, 2)
        XCTAssertFalse(entries.contains { $0.text == "hunter2" || $0.text == "pw" })

        // An image keeps its bytes and dimensions.
        let img = NSImage(size: NSSize(width: 4, height: 3), flipped: false) { r in NSColor.red.setFill(); r.fill(); return true }
        pb.clearContents(); pb.writeObjects([img])
        history.capture(pb, app: nil, appName: nil)
        let imageEntry = store.recentClips(limit: 1).first!
        XCTAssertEqual(imageEntry.kind, .image)
        XCTAssertNotNil(imageEntry.meta["image"])
        XCTAssertNotNil(imageEntry.folder)
        XCTAssertTrue(imageEntry.meta["image"]!.hasPrefix(dir.path))
        // Writing back restores the exact types.
        let target = NSPasteboard(name: NSPasteboard.Name("toolbelt-test-out-\(UUID().uuidString)"))
        defer { target.releaseGlobally() }
        XCTAssertTrue(history.write(store.recentClips(limit: 10).first { $0.kind == .link }!, to: target))
        XCTAssertEqual(target.string(forType: .string), "https://example.com/a")
    }

    // MARK: Colors

    func testColorParser() {
        XCTAssertEqual(ColorParser.parse("#f80")?.hexString, "#FF8800")
        XCTAssertEqual(ColorParser.parse("rgb(255, 136, 0)")?.hexString, "#FF8800")
        XCTAssertEqual(ColorParser.parse("hsl(0, 100%, 50%)")?.hexString, "#FF0000")
        XCTAssertNil(ColorParser.parse("#xyz"))
        XCTAssertNil(ColorParser.parse("hello"))
    }

    // MARK: Window geometry

    func testWindowGeometry() {
        let screen = CGRect(x: 0, y: 25, width: 1200, height: 800)
        let win = CGRect(x: 100, y: 100, width: 500, height: 400)
        XCTAssertEqual(WindowGeometry.frame(for: .leftHalf, screen: screen, window: win), CGRect(x: 0, y: 25, width: 600, height: 800))
        XCTAssertEqual(WindowGeometry.frame(for: .lastThird, screen: screen, window: win), CGRect(x: 800, y: 25, width: 400, height: 800))
        XCTAssertEqual(WindowGeometry.frame(for: .bottomRightQuarter, screen: screen, window: win), CGRect(x: 600, y: 425, width: 600, height: 400))
        XCTAssertEqual(WindowGeometry.frame(for: .topCenterSixth, screen: screen, window: win), CGRect(x: 400, y: 25, width: 400, height: 400))
        XCTAssertEqual(WindowGeometry.frame(for: .center, screen: screen, window: win), CGRect(x: 350, y: 225, width: 500, height: 400))
        XCTAssertEqual(WindowGeometry.frame(for: .maximizeHeight, screen: screen, window: win), CGRect(x: 100, y: 25, width: 500, height: 800))
        // Gaps: full at edges, half between windows.
        XCTAssertEqual(WindowGeometry.frame(for: .leftHalf, screen: screen, window: win, gap: 10), CGRect(x: 10, y: 35, width: 585, height: 780))
        XCTAssertEqual(WindowGeometry.frame(for: .maximize, screen: screen, window: win, gap: 10), CGRect(x: 10, y: 35, width: 1180, height: 780))
        // Cycling: already at the left half → two thirds → one third → half.
        let half = WindowGeometry.frame(for: .leftHalf, screen: screen, window: win)!
        XCTAssertEqual(WindowGeometry.cycled(.leftHalf, screen: screen, window: half, gap: 0), .firstTwoThirds)
        let twoThirds = WindowGeometry.frame(for: .firstTwoThirds, screen: screen, window: win)!
        XCTAssertEqual(WindowGeometry.cycled(.leftHalf, screen: screen, window: twoThirds, gap: 0), .firstThird)
        XCTAssertEqual(WindowGeometry.cycled(.leftHalf, screen: screen, window: win, gap: 0), .leftHalf)
        // Moving to another display keeps the relative place.
        let other = CGRect(x: 1200, y: 0, width: 2400, height: 1600)
        XCTAssertEqual(WindowGeometry.move(half, from: screen, to: other), CGRect(x: 1200, y: 0, width: 1200, height: 1600))
        // Smaller never goes below the minimum or off-screen.
        let tiny = WindowGeometry.frame(for: .makeSmaller, screen: screen, window: CGRect(x: 0, y: 25, width: 210, height: 160))!
        XCTAssertEqual(tiny.width, 200)
        XCTAssertGreaterThanOrEqual(tiny.minX, 0)
    }

    // MARK: Hyper key mapping

    func testHyperKeyMappingKeepsOtherRemaps() {
        let other = HyperKeyMapping.Pair(src: 0x7_0000_00E0, dst: 0x7_0000_00E3)
        let on = HyperKeyMapping.merged([other], enable: true)
        XCTAssertEqual(on, [other, .init(src: HyperKeyMapping.capsLock, dst: HyperKeyMapping.f18)])
        XCTAssertEqual(HyperKeyMapping.merged(on, enable: false), [other])
        // Someone else's Caps Lock mapping survives turning ours off.
        let theirs = HyperKeyMapping.Pair(src: HyperKeyMapping.capsLock, dst: 0x7_0000_0029)
        XCTAssertEqual(HyperKeyMapping.merged([theirs], enable: false), [theirs])
        let text = """
        (
                {
                HIDKeyboardModifierMappingDst = 30064771181;
                HIDKeyboardModifierMappingSrc = 30064771129;
            }
        )
        """
        XCTAssertEqual(HyperKeyMapping.parse(text), [.init(src: HyperKeyMapping.capsLock, dst: HyperKeyMapping.f18)])
        XCTAssertEqual(HyperKeyMapping.parse("(null)"), [])
        XCTAssertTrue(HyperKeyMapping.json(on).contains("\"HIDKeyboardModifierMappingSrc\":30064771129"))
    }

    // MARK: Script commands

    func testScriptCommandParsing() {
        let text = """
        #!/bin/bash
        # @raycast.schemaVersion 1
        # @raycast.title Say Hello
        # @raycast.mode compact
        # @raycast.icon 👋
        # @raycast.packageName Demo
        # @raycast.argument1 { "type": "text", "placeholder": "Name", "optional": true }
        # @raycast.argument2 { "type": "dropdown", "placeholder": "Tone", "data": [{"title": "Kind", "value": "kind"}, {"title": "Loud", "value": "loud"}] }
        # @raycast.refreshTime 5m
        # @raycast.needsConfirmation true
        echo hi
        """
        let cmd = ScriptCommand.parse(path: "/tmp/x.sh", text: text)!
        XCTAssertEqual(cmd.title, "Say Hello")
        XCTAssertEqual(cmd.mode, .compact)
        XCTAssertEqual(cmd.icon, "👋")
        XCTAssertEqual(cmd.arguments.count, 2)
        XCTAssertTrue(cmd.arguments[0].optional)
        XCTAssertEqual(cmd.arguments[1].options, ["kind", "loud"])
        XCTAssertEqual(cmd.refreshTime, 300)
        XCTAssertTrue(cmd.needsConfirmation)
        XCTAssertNil(ScriptCommand.parse(path: "/tmp/y.sh", text: "#!/bin/bash\necho no metadata"))
        XCTAssertEqual(ScriptCommand.parse(path: "/tmp/z.js", text: "// @toolbelt.title JS one\n// @toolbelt.mode inline")?.mode, .inline)
    }

    func testScriptRunnerRunsWithArguments() throws {
        if Sandbox.isActive {
            throw XCTSkip("The sandboxed build runs scripts only from its Application Scripts folder, which tests can't write to")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("hello.sh")
        try "#!/bin/bash\n# @raycast.title Hello\necho \"hi $1\"\necho err >&2\nexit 3\n".write(to: file, atomically: true, encoding: .utf8)
        // Not executable: runs through its shebang.
        let cmd = ScriptCommand.parse(path: file.path, text: try String(contentsOf: file, encoding: .utf8))!
        let r = ScriptRunner.run(cmd, arguments: ["there"])
        XCTAssertEqual(r.output, "hi there\n")
        XCTAssertEqual(r.error, "err\n")
        XCTAssertEqual(r.status, 3)
        XCTAssertEqual(ANSI.strip("\u{1B}[31mred\u{1B}[0m"), "red")
    }

    // MARK: Emoji

    func testEmojiCatalog() {
        let all = EmojiCatalog.all
        XCTAssertGreaterThan(all.count, 1200)
        XCTAssertTrue(all.contains { $0.char == "😀" && $0.category == "Smileys & People" })
        XCTAssertTrue(all.contains { $0.char == "🇮🇳" && $0.category == "Flags" })
        XCTAssertTrue(all.contains { $0.char == "⌘" })
        XCTAssertEqual(EmojiCatalog.search("thumbs up").first?.char, "👍")
        XCTAssertEqual(EmojiCatalog.search("india").first?.char, "🇮🇳")
        let thumbs = all.first { $0.char == "👍" }!
        XCTAssertTrue(thumbs.toneable)
        XCTAssertEqual(thumbs.with(tone: 3), "👍🏽")
        XCTAssertEqual(thumbs.with(tone: 0), "👍")
        let heart = all.first { $0.char == "❤️" }
        XCTAssertNotNil(heart)
    }
}
