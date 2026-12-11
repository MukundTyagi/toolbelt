import XCTest
@testable import Toolbelt

@MainActor
final class KeepAwakeTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "KeepAwakeTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func date(_ s: String) -> Date {
        let f = ISO8601DateFormatter()
        return f.date(from: s)!
    }

    // MARK: Parser

    func testDurations() {
        XCTAssertEqual(AwakeParser.duration("2h"), 7200)
        XCTAssertEqual(AwakeParser.duration("90 min"), 5400)
        XCTAssertEqual(AwakeParser.duration("1h30m"), 5400)
        XCTAssertEqual(AwakeParser.duration("1 hour 15 minutes"), 4500)
        XCTAssertEqual(AwakeParser.duration("1.5h"), 5400)
        XCTAssertEqual(AwakeParser.duration("45"), 2700)          // bare number = minutes
        XCTAssertEqual(AwakeParser.duration("30s"), 30)
        XCTAssertNil(AwakeParser.duration("soon"))
        XCTAssertNil(AwakeParser.duration("0"))
        XCTAssertNil(AwakeParser.duration("2x"))
    }

    func testParseKinds() {
        let now = date("2026-12-11T10:00:00Z")
        XCTAssertEqual(AwakeParser.parse("forever", now: now, calendar: calendar), .indefinite)
        XCTAssertEqual(AwakeParser.parse("for 2h", now: now, calendar: calendar), .duration(7200))
        XCTAssertEqual(AwakeParser.parse("until 5pm", now: now, calendar: calendar), .until(date("2026-12-11T17:00:00Z")))
        XCTAssertEqual(AwakeParser.parse("until 17:30", now: now, calendar: calendar), .until(date("2026-12-11T17:30:00Z")))
        // A time already past today means tomorrow.
        XCTAssertEqual(AwakeParser.parse("until 9am", now: now, calendar: calendar), .until(date("2026-12-12T09:00:00Z")))
        XCTAssertEqual(AwakeParser.parse("till midnight", now: now, calendar: calendar), .until(date("2026-12-12T00:00:00Z")))
        XCTAssertNil(AwakeParser.parse("until 25:00", now: now, calendar: calendar))
        XCTAssertNil(AwakeParser.parse("until 13pm", now: now, calendar: calendar))
    }

    func testFormatting() {
        XCTAssertEqual(AwakeFormat.duration(5400), "1 h 30 min")
        XCTAssertEqual(AwakeFormat.duration(3600), "1 h")
        XCTAssertEqual(AwakeFormat.duration(59), "59 s")
        XCTAssertEqual(AwakeFormat.clock(3909), "1:05:09")
        XCTAssertEqual(AwakeFormat.clock(299.2), "5:00")
        XCTAssertEqual(AwakeFormat.title(for: 1800), "30 minutes")
        XCTAssertEqual(AwakeFormat.title(for: 3600), "1 hour")
        XCTAssertEqual(AwakeFormat.title(for: 7200), "2 hours")
    }

    func testSessionRemaining() {
        let start = date("2026-12-11T10:00:00Z")
        let s = AwakeSession(kind: .duration(600), started: start, allowDisplaySleep: false)
        XCTAssertEqual(s.remaining(at: start.addingTimeInterval(60)), 540)
        XCTAssertEqual(s.remaining(at: start.addingTimeInterval(900)), 0)
        XCTAssertNil(AwakeSession(kind: .indefinite, started: start, allowDisplaySleep: false).remaining())
    }

    // MARK: Conditions

    func testConditions() {
        var c = AwakeContext()
        c.runningApps = ["com.apple.Safari"]
        c.frontmostApp = "com.apple.Music"
        c.onPowerAdapter = false
        c.batteryPercent = 40
        c.externalDisplays = 1
        c.wifiNetwork = "Home"
        c.mountedVolumes = ["Backup"]
        c.cpuPercent = 55

        XCTAssertTrue(AwakeCondition.appRunning(bundleID: "com.apple.Safari", name: "Safari").matches(c))
        XCTAssertFalse(AwakeCondition.appFrontmost(bundleID: "com.apple.Safari", name: "Safari").matches(c))
        XCTAssertTrue(AwakeCondition.powerAdapter(connected: false).matches(c))
        XCTAssertTrue(AwakeCondition.batteryAbove(percent: 30).matches(c))
        XCTAssertFalse(AwakeCondition.batteryAbove(percent: 40).matches(c))
        XCTAssertTrue(AwakeCondition.externalDisplay(connected: true).matches(c))
        XCTAssertTrue(AwakeCondition.wifi(network: "home").matches(c))
        XCTAssertTrue(AwakeCondition.driveMounted(name: "Backup").matches(c))
        XCTAssertTrue(AwakeCondition.cpuAbove(percent: 50).matches(c))
        XCTAssertFalse(AwakeCondition.cpuAbove(percent: 60).matches(c))
    }

    func testScheduleIncludingOvernight() {
        var c = AwakeContext()
        c.calendar = calendar
        // 2026-12-11 is a Friday (weekday 6).
        let workday = AwakeCondition.schedule(days: [2, 3, 4, 5, 6], start: 9 * 60, end: 17 * 60)
        c.now = date("2026-12-11T10:00:00Z"); XCTAssertTrue(workday.matches(c))
        c.now = date("2026-12-11T17:00:00Z"); XCTAssertFalse(workday.matches(c))
        c.now = date("2026-12-12T10:00:00Z"); XCTAssertFalse(workday.matches(c))     // Saturday

        let night = AwakeCondition.schedule(days: [6], start: 22 * 60, end: 6 * 60)  // Friday night
        c.now = date("2026-12-11T23:00:00Z"); XCTAssertTrue(night.matches(c))
        c.now = date("2026-12-12T05:00:00Z"); XCTAssertTrue(night.matches(c))         // Saturday morning, still Friday's
        c.now = date("2026-12-12T07:00:00Z"); XCTAssertFalse(night.matches(c))
        c.now = date("2026-12-11T05:00:00Z"); XCTAssertFalse(night.matches(c))        // Thursday's night isn't on
    }

    func testTriggerNeedsAllConditions() {
        var c = AwakeContext()
        c.runningApps = ["com.apple.Safari"]
        c.onPowerAdapter = true
        var t = AwakeTrigger(name: "T", conditions: [.appRunning(bundleID: "com.apple.Safari", name: "Safari"), .powerAdapter(connected: true)])
        XCTAssertTrue(t.matches(c))
        c.onPowerAdapter = false
        XCTAssertFalse(t.matches(c))
        c.onPowerAdapter = true
        t.enabled = false
        XCTAssertFalse(t.matches(c))
        XCTAssertFalse(AwakeTrigger(name: "Empty", conditions: []).matches(c))
    }

    // MARK: Settings and engine

    func testTriggersPersist() {
        let s = AwakeSettings(defaults: defaults)
        s.triggers = [AwakeTrigger(name: "Video", conditions: [.appRunning(bundleID: "a.b", name: "B"),
                                                               .schedule(days: [1, 7], start: 60, end: 120)])]
        let again = AwakeSettings(defaults: defaults)
        XCTAssertEqual(again.triggers, s.triggers)
        XCTAssertEqual(again.defaultKind, .indefinite)
        again.defaultMinutes = 30
        XCTAssertEqual(again.defaultKind, .duration(1800))
    }

    func testEngineStartEndAndBatteryBlock() {
        let settings = AwakeSettings(defaults: defaults)
        let engine = AwakeEngine(settings: settings)
        settings.batteryCutoffEnabled = false          // the Mac running the tests may itself be low on battery
        engine.start(.duration(600), allowDisplaySleep: false)
        XCTAssertTrue(engine.isActive)
        XCTAssertEqual(engine.assertionCount, 2)            // display + system
        engine.setAllowDisplaySleep(true)
        XCTAssertEqual(engine.assertionCount, 1)            // system only
        engine.endByUser()
        XCTAssertFalse(engine.isActive)
        XCTAssertEqual(engine.assertionCount, 0)

        settings.batteryCutoffEnabled = true
        settings.batteryCutoff = 20
        XCTAssertNotNil(engine.batteryBlock((onAdapter: false, percent: 15)))
        XCTAssertNil(engine.batteryBlock((onAdapter: true, percent: 15)))
        XCTAssertNil(engine.batteryBlock((onAdapter: false, percent: 50)))
        settings.batteryCutoffEnabled = false
        XCTAssertNil(engine.batteryBlock((onAdapter: false, percent: 5)))
    }

    func testKeepAwakeIsInSettingsAndShortcuts() {
        XCTAssertTrue(SettingsPane.modules.contains(.awake))
        XCTAssertNotNil(Shortcuts.actions.first { $0.id == "awake.toggle" && $0.group == .awake })
        XCTAssertTrue(SettingsData.prefixes.contains("awake."))
        XCTAssertFalse(SettingsIndex.search("amphetamine").isEmpty)
    }
}
