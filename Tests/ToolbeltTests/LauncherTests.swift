import XCTest
@testable import Toolbelt

final class LauncherTests: XCTestCase {

    // MARK: Fuzzy matching and ranking

    func testFuzzyMatcherPrefersPrefixesAndWordStarts() {
        let prefix = FuzzyMatcher.match("saf", in: "Safari")!
        let inner = FuzzyMatcher.match("saf", in: "Unsafe Mode")!
        XCTAssertGreaterThan(prefix.score, inner.score)
        let acronym = FuzzyMatcher.match("vsc", in: "Visual Studio Code")!
        XCTAssertEqual(acronym.positions, [0, 7, 14])
        XCTAssertNotNil(FuzzyMatcher.match("sysset", in: "System Settings"))
        XCTAssertNil(FuzzyMatcher.match("xyz", in: "Safari"))
        XCTAssertEqual(FuzzyMatcher.match("safari", in: "Safari")?.score, 1000)
    }

    private func item(_ id: String, _ title: String, keywords: [String] = []) -> SearchItem {
        SearchItem(id: id, title: title, icon: .symbol("app", .gray), kind: .app, keywords: keywords, actions: [])
    }

    func testRankerOrder() {
        let items = [item("app:a", "Activity Monitor"), item("app:s", "Safari"), item("app:t", "Terminal", keywords: ["shell"]),
                     item("app:sk", "Sketch"), item("app:ss", "System Settings")]
        // Alias beats everything.
        var ctx = Ranker.Context(aliases: ["app:t": "s"])
        XCTAssertEqual(Ranker.rank(items, query: "s", context: ctx).first?.id, "app:t")
        // Title match beats keyword match.
        ctx = Ranker.Context()
        XCTAssertEqual(Ranker.rank(items, query: "saf", context: ctx).first?.id, "app:s")
        XCTAssertEqual(Ranker.rank(items, query: "shell", context: ctx).first?.id, "app:t")
        // Frecency breaks ties between similar matches.
        ctx = Ranker.Context(usage: ["app:sk": LauncherStore.Usage(count: 30, last: Date())])
        XCTAssertEqual(Ranker.rank(items, query: "s", context: ctx).first?.id, "app:sk")
    }

    func testFrecencyDecaysOverTime() {
        let now = Date()
        let fresh = Ranker.frecencyBonus(LauncherStore.Usage(count: 10, last: now), now: now)
        let weekOld = Ranker.frecencyBonus(LauncherStore.Usage(count: 10, last: now.addingTimeInterval(-7 * 86400)), now: now)
        let monthOld = Ranker.frecencyBonus(LauncherStore.Usage(count: 10, last: now.addingTimeInterval(-30 * 86400)), now: now)
        XCTAssertGreaterThan(fresh, weekOld)
        XCTAssertGreaterThan(weekOld, monthOld)
        XCTAssertEqual(Double(weekOld), Double(fresh) / 2, accuracy: 2)
        XCTAssertLessThanOrEqual(Ranker.frecencyBonus(LauncherStore.Usage(count: 100_000, last: now), now: now), 300)
    }

    func testStoreRoundTrips() {
        let s = LauncherStore(url: nil)
        s.recordUse("app:x"); s.recordUse("app:x")
        XCTAssertEqual(s.allUsage()["app:x"]?.count, 2)
        s.setAlias(" SF ", for: "app:safari")
        XCTAssertEqual(s.aliases()["app:safari"], "sf")
        s.setAlias("", for: "app:safari")
        XCTAssertNil(s.aliases()["app:safari"])
        s.setFavorite(true, id: "a"); s.setFavorite(true, id: "b")
        XCTAssertEqual(s.favorites(), ["a", "b"])
        s.moveFavorite("b", by: -1)
        XCTAssertEqual(s.favorites(), ["b", "a"])
        s.setHotkey(.init(id: "app:x", keyCode: 1, modifiers: 2, display: "⌘S"), for: "app:x")
        XCTAssertEqual(s.hotkeys().first?.display, "⌘S")
        s.addCalc(input: "2+2", output: "4"); s.addCalc(input: "2+2", output: "4")
        XCTAssertEqual(s.calcHistory().count, 1)
    }

    // MARK: Calculator

    private var env: Calculator.Environment {
        var e = Calculator.Environment()
        e.locale = Locale(identifier: "en_US")
        e.rates = CurrencyRates(perEUR: ["EUR": 1, "USD": 1.1, "INR": 100, "IDR": 20000, "GBP": 0.85], date: "2026-12-09", fetched: Date())
        e.localCurrency = "INR"
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        e.calendar = cal
        e.timeZone = cal.timeZone
        e.now = cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12))!
        return e
    }

    private func calc(_ s: String) -> String? { Calculator.evaluate(s, env: env)?.output }
    private func copy(_ s: String) -> String? { Calculator.evaluate(s, env: env)?.copyValue }

    func testArithmetic() {
        XCTAssertEqual(calc("2+2"), "4")
        XCTAssertEqual(calc("2 + 3 * 4"), "14")
        XCTAssertEqual(calc("(2+3)*4"), "20")
        XCTAssertEqual(calc("2^10"), "1,024")
        XCTAssertEqual(calc("2^3^2"), "512")
        XCTAssertEqual(calc("10/4"), "2.5")
        XCTAssertEqual(calc("0.1+0.2"), "0.3")
        XCTAssertEqual(calc("-3 + 5"), "2")
        XCTAssertEqual(calc("5!"), "120")
        XCTAssertEqual(calc("sqrt(16) + abs(-2)"), "6")
        XCTAssertEqual(calc("round(pi, 2)"), "3.14")
        XCTAssertEqual(calc("max(3, 9, 2)"), "9")
        XCTAssertEqual(calc("gcd(12, 18)"), "6")
        XCTAssertEqual(calc("2pi"), Calculator.format(2 * .pi, env: env))
        XCTAssertEqual(calc("3(4+1)"), "15")
        XCTAssertEqual(calc("17 mod 5"), "2")
        XCTAssertEqual(calc("1,000 * 3"), "3,000")
        XCTAssertEqual(calc("4 x 5"), "20")
        XCTAssertEqual(copy("1,000 * 3"), "3000")
        XCTAssertNil(calc("42"), "a bare number isn't a calculation")
        XCTAssertNil(calc("safari"))
        XCTAssertNil(calc("1/0"))
        XCTAssertNil(calc("2 +"))
    }

    func testPercentages() {
        XCTAssertEqual(calc("200 + 10%"), "220")
        XCTAssertEqual(calc("200 - 25%"), "150")
        XCTAssertEqual(calc("15% of 200"), "30")
        XCTAssertEqual(calc("20% off 80"), "64")
        XCTAssertEqual(calc("tip 18% on 50"), "9")
        XCTAssertEqual(calc("30 is what % of 120"), "25%")
        XCTAssertEqual(calc("% change from 50 to 75"), "+50%")
    }

    func testBases() {
        XCTAssertEqual(calc("255 in hex"), "0xFF")
        XCTAssertEqual(calc("10 to binary"), "0b1010")
        XCTAssertEqual(calc("0xff"), "255")
        XCTAssertEqual(calc("0xff + 1"), "256")
        XCTAssertEqual(calc("0b1010 in dec"), "10")
    }

    func testUnits() {
        XCTAssertEqual(calc("10 km in mi"), "6.2137 mi")
        XCTAssertEqual(calc("5 ft 3 in to cm"), "160.02 cm")
        XCTAssertEqual(calc("100 c to f"), "212 °F")
        XCTAssertEqual(calc("12 in in cm"), "30.48 cm")
        XCTAssertEqual(calc("1 gb in mb"), "1,000 MB")
        XCTAssertEqual(calc("90 min to hours"), "1.5 h")
        XCTAssertEqual(calc("3*4 kg in lb"), "26.4555 lb")
        XCTAssertEqual(calc("10km"), "6.2137 mi", "bare quantity converts to the usual counterpart")
        XCTAssertTrue(calc("70 kg")?.hasPrefix("154.32") == true)
        XCTAssertNil(calc("10 km in kg"), "mismatched dimensions")
    }

    func testCurrency() {
        XCTAssertEqual(copy("100 usd in inr"), String(format: "%.2f", 100 / 1.1 * 100))
        XCTAssertEqual(copy("$100 to eur"), String(format: "%.2f", 100 / 1.1))
        XCTAssertEqual(copy("50 € in usd"), "55.00")
        XCTAssertEqual(copy("1k inr to idr"), "200000.00")
        XCTAssertEqual(copy("100 usd"), String(format: "%.2f", 100 / 1.1 * 100), "bare money converts to the local currency")
        XCTAssertEqual(copy("100 inr"), String(format: "%.2f", 1.1), "local money converts to USD")
        XCTAssertNotNil(Calculator.evaluate("100 usd in inr", env: env)?.detail.contains("ECB 2026-12-09"))
    }

    func testTimeZones() {
        // 12:00 in Kolkata = 06:30 UTC = 15:30 Tokyo
        let tokyo = Calculator.evaluate("time in tokyo", env: env)
        XCTAssertNotNil(tokyo)
        XCTAssertTrue(tokyo!.output.contains("3:30"), tokyo!.output)
        XCTAssertTrue(tokyo!.detail.contains("3h 30m ahead"), tokyo!.detail)
        XCTAssertNotNil(Calculator.evaluate("london time", env: env))
        let conv = Calculator.evaluate("3pm london in delhi", env: env)
        XCTAssertTrue(conv?.output.contains("8:30") == true, conv?.output ?? "nil")
        XCTAssertEqual(TimeZones.resolve("bali")?.identifier, "Asia/Makassar")
        XCTAssertEqual(TimeZones.resolve("new york")?.identifier, "America/New_York")
        XCTAssertEqual(TimeZones.resolve("utc+5:30")?.secondsFromGMT(), 19800)
        XCTAssertNil(TimeZones.parseClock("3"))
        XCTAssertEqual(TimeZones.parseClock("12am")?.hour, 0)
        XCTAssertEqual(TimeZones.parseClock("3:15 pm")?.hour, 15)
    }

    func testDates() {
        XCTAssertEqual(copy("days until 25 dec"), "15")
        XCTAssertEqual(copy("days until christmas"), "15")
        XCTAssertEqual(copy("days since 1 dec 2026"), "9")
        XCTAssertEqual(copy("today + 3 weeks"), "2026-12-31")
        XCTAssertEqual(copy("in 10 days"), "2026-12-20")
        XCTAssertEqual(copy("today - 10 days"), "2026-11-30")
        XCTAssertEqual(copy("days until 1 jan"), "22")
    }

    // MARK: Widget layout

    func testWidgetLayoutRules() {
        var l = WidgetLayout()
        XCTAssertTrue(l.add("a"))
        XCTAssertEqual(l.spans, [12])
        l.add("b")
        XCTAssertEqual(l.spans, [6, 6])
        XCTAssertTrue(l.resize(at: 0, grow: true))
        XCTAssertEqual(l.spans, [8, 4])
        XCTAssertTrue(l.resize(at: 0, grow: true))
        XCTAssertEqual(l.spans, [9, 3])
        XCTAssertFalse(l.resize(at: 0, grow: true), "9+3 is the widest for two")
        XCTAssertTrue(l.resize(at: 0, grow: false))
        XCTAssertEqual(l.spans, [8, 4])
        l.add("c")
        XCTAssertEqual(l.spans, [4, 4, 4], "adding resets to equal widths")
        XCTAssertTrue(l.resize(at: 1, grow: true))
        XCTAssertEqual(l.spans, [3, 6, 3])
        l.move(at: 1, by: 1)
        XCTAssertEqual(l.ids, ["a", "c", "b"])
        XCTAssertEqual(l.spans, [3, 3, 6], "width moves with the card")
        l.add("d")
        XCTAssertEqual(l.spans, [3, 3, 3, 3])
        XCTAssertFalse(l.add("e"), "four is the limit")
        XCTAssertFalse(l.resize(at: 0, grow: true))
        l.remove("a")
        XCTAssertEqual(l.spans, [4, 4, 4], "removing resets to equal widths")
        XCTAssertEqual(WidgetLayout(ids: ["x", "y"], spans: [5, 7]).spans, [6, 6], "invalid saved spans fall back to equal")
        for (count, layouts) in WidgetLayout.allowed {
            for layout in layouts { XCTAssertEqual(layout.reduce(0, +), 12); XCTAssertEqual(layout.count, count) }
        }
    }

    // MARK: Providers

    func testAppsScanFindsSafari() {
        let apps = AppsProvider.scan()
        XCTAssertTrue(apps.contains { $0.bundleID == "com.apple.Safari" })
        XCTAssertTrue(apps.contains { $0.bundleID == "com.apple.finder" })
        XCTAssertFalse(apps.contains { $0.bundleID == Bundle.main.bundleIdentifier && $0.bundleID != nil && $0.path.contains("Toolbelt") })
    }

    func testAppsScanFindsAppsInsideOtherApps() throws {
        // Xcode ships Simulator and Instruments inside its own bundle.
        guard FileManager.default.fileExists(atPath: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app") else {
            throw XCTSkip("Xcode isn't in /Applications")
        }
        let apps = AppsProvider.scan()
        let simulator = apps.first { $0.bundleID == "com.apple.iphonesimulator" }
        XCTAssertNotNil(simulator)
        XCTAssertTrue(simulator?.extraKeywords.contains("Xcode") == true)
        XCTAssertTrue(apps.contains { $0.name == "Instruments" })
        XCTAssertEqual(Set(apps.map(\.path)).count, apps.count, "no app listed twice")
    }

    func testFileSearchFindsIndexedFileAndSkipsIgnored() {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let hits = FileSearch().search("project.yml", scopes: [project.path], limit: 10)
        XCTAssertTrue(hits.contains { $0.path == project.appendingPathComponent("project.yml").path }, "\(hits.map(\.path))")
        let fs = FileSearch()
        XCTAssertTrue(fs.isExcluded(Sandbox.home + "/Library/Caches/x.txt", home: Sandbox.home))
        XCTAssertTrue(fs.isExcluded(Sandbox.home + "/code/app/node_modules/x/index.js", home: Sandbox.home))
        XCTAssertTrue(fs.isExcluded(Sandbox.home + "/.config/x", home: Sandbox.home))
        XCTAssertFalse(fs.isExcluded(Sandbox.home + "/Documents/report.pdf", home: Sandbox.home))
        let rules = FileSearch.IgnoreRules(patterns: ["*.log", "build/", "/docs/private"])
        XCTAssertTrue(rules.matches("logs/today.log"))
        XCTAssertTrue(rules.matches("build/out.o"))
        XCTAssertTrue(rules.matches("docs/private/a.md"))
        XCTAssertFalse(rules.matches("docs/public/a.md"))
    }
}
