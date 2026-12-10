import CoreGraphics
import XCTest
@testable import Toolbelt

/// Drives the fn gesture state machine with synthetic events.
@MainActor
final class TriggerTests: XCTestCase {
    private var monitor: ModifierKeyMonitor!
    private var physicallyDown = false
    private var log: [String] = []

    override func setUp() async throws {
        monitor = ModifierKeyMonitor()
        monitor.holdDelay = 0.05
        monitor.keyIsCertainlyUp = { [unowned self] in !self.physicallyDown }
        monitor.onPress = { [unowned self] in log.append("press") }
        monitor.onHoldStart = { [unowned self] in log.append("hold") }
        monitor.onHoldEnd = { [unowned self] in log.append("end") }
        monitor.onTap = { [unowned self] in log.append("tap") }
        monitor.onCancel = { [unowned self] in log.append("cancel") }
        monitor.onHoldAborted = { [unowned self] in log.append("abort") }
        log = []
        physicallyDown = false
    }

    private func fn(_ down: Bool, keyCode: Int64 = 63) {
        physicallyDown = down
        monitor.handle(.init(type: .flagsChanged, keyCode: keyCode, flags: down ? .maskSecondaryFn : []))
    }

    private func wait(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func testHoldThenRelease() async {
        fn(true)
        await wait(0.12)
        XCTAssertTrue(monitor.isHolding)
        fn(false)
        XCTAssertEqual(log, ["press", "hold", "end"])
    }

    func testQuickTap() async {
        fn(true)
        fn(false)
        XCTAssertEqual(log, ["press", "tap"])
    }

    func testGlobeKeyCode179() async {
        fn(true, keyCode: 179)
        await wait(0.12)
        fn(false, keyCode: 179)
        XCTAssertEqual(log, ["press", "hold", "end"])
    }

    func testChordBeforeHoldCancels() async {
        fn(true)
        monitor.handle(.init(type: .keyDown, keyCode: 123, flags: .maskSecondaryFn)) // fn+←
        await wait(0.12)
        fn(false)
        XCTAssertEqual(log.first, "press")
        XCTAssertTrue(log.contains("cancel"))
        XCTAssertFalse(log.contains("hold"))
        XCTAssertFalse(log.contains("tap"))
    }

    func testKeyDuringHoldAbortsWithoutCommit() async {
        fn(true)
        await wait(0.12)
        monitor.handle(.init(type: .keyDown, keyCode: 51, flags: .maskSecondaryFn)) // fn+Delete
        fn(false)
        XCTAssertTrue(log.contains("abort"))
        XCTAssertFalse(log.contains("end"), "a chord must never run a slice")
    }

    func testMissedReleaseIsCaughtByWatchdog() async {
        fn(true)
        await wait(0.12)
        XCTAssertTrue(monitor.isHolding)
        // The key goes up but macOS never delivers the event.
        physicallyDown = false
        await wait(0.25)
        XCTAssertFalse(monitor.isKeyDown)
        XCTAssertEqual(log.last, "end")
    }

    func testReleaseSeenOnAnotherModifiersEvent() async {
        fn(true)
        await wait(0.12)
        // fn's own key-up was lost; the next shift event shows fn's flag gone.
        physicallyDown = true // keep the watchdog out of it
        monitor.handle(.init(type: .flagsChanged, keyCode: 56, flags: .maskShift))
        XCTAssertFalse(monitor.isKeyDown)
        XCTAssertEqual(log, ["press", "hold", "end"])
    }

    func testTapDisabledResyncsState() async {
        fn(true)
        await wait(0.12)
        physicallyDown = false
        monitor.handle(.init(type: .tapDisabledByTimeout, keyCode: 0, flags: []))
        XCTAssertFalse(monitor.isKeyDown)
        XCTAssertGreaterThan(monitor.recoveries, 0)
    }

    func testWithOtherModifiersIsIgnored() async {
        physicallyDown = true
        monitor.handle(.init(type: .flagsChanged, keyCode: 63, flags: [.maskSecondaryFn, .maskCommand]))
        await wait(0.12)
        XCTAssertFalse(log.contains("hold"))
        XCTAssertFalse(log.contains("press"))
    }
}
