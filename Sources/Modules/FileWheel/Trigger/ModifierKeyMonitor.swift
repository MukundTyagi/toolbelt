import AppKit
import CoreGraphics

/// Watches one modifier key (fn, or right Option) system-wide with a
/// listen-only CGEventTap, and turns it into press / hold / release / tap gestures.
///
/// fn never produces keyDown/keyUp, only `flagsChanged` with the secondary-fn
/// flag. Pressing any other key while it's down (fn+F-key, fn+arrow,
/// fn+Delete…) cancels the gesture so normal fn chords keep working.
///
/// Reliability measures:
/// - The tap runs on its own thread, so a busy main thread (a slow Finder, a
///   big file job) can't make macOS disable it for timing out.
/// - If the tap is disabled anyway, it is re-enabled at once and the key state
///   is re-read from the system, so a release that was missed can't leave the
///   wheel stuck open.
/// - While the key is down a watchdog polls the real key state.
/// - The tap is checked every few seconds and rebuilt after sleep/wake or a
///   user switch.
@MainActor
final class ModifierKeyMonitor {
    enum Key {
        case fn, rightOption

        /// Key codes that announce this key in `flagsChanged`. Some keyboards
        /// report the Globe key as 179 instead of 63.
        var keyCodes: Set<Int64> { self == .fn ? [63, 179] : [61] }

        func isDown(_ flags: CGEventFlags) -> Bool {
            switch self {
            case .fn: return flags.contains(.maskSecondaryFn)
            // NX_DEVICERALTKEYMASK: distinguishes right ⌥ from left.
            case .rightOption: return flags.rawValue & 0x40 != 0
            }
        }

        /// True only when the key is certainly up right now, from the system's
        /// own modifier state (used to catch missed releases).
        var isCertainlyUp: Bool {
            let flags = CGEventSource.flagsState(.combinedSessionState)
            switch self {
            case .fn: return !flags.contains(.maskSecondaryFn)
            case .rightOption: return !flags.contains(.maskAlternate)
            }
        }
    }

    var key: Key = .fn
    var holdDelay: TimeInterval = 0.25
    /// Taps longer than this aren't taps.
    var tapMaxDuration: TimeInterval = 0.35

    /// The key went down cleanly (no other modifiers): a hold or tap may follow.
    var onPress: (() -> Void)?
    var onHoldStart: (() -> Void)?
    var onHoldEnd: (() -> Void)?
    var onTap: (() -> Void)?
    /// The gesture was abandoned (chord, click) before it became a hold.
    var onCancel: (() -> Void)?
    /// A key was typed during a hold (a slow fn+arrow, fn+Delete…): the
    /// wheel should close without running anything.
    var onHoldAborted: (() -> Void)?

    private var tapThread: EventTapThread?
    private var retryTimer: Timer?
    private var healthTimer: Timer?
    private var watchdog: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []

    private var isDown = false
    private var downAt = Date.distantPast
    private var interrupted = false
    private var holdActive = false
    private var holdTimer: Timer?

    private(set) var isListening = false
    /// Whether the key is certainly up right now. Replaceable in tests.
    lazy var keyIsCertainlyUp: () -> Bool = { [unowned self] in self.key.isCertainlyUp }

    /// When the tap last had to be re-enabled or rebuilt (for diagnostics).
    private(set) var recoveries = 0
    /// Whether a hold is in progress right now.
    var isHolding: Bool { isDown && holdActive }
    /// Whether the key is physically down, per our own tracking.
    var isKeyDown: Bool { isDown }

    func start() {
        guard tapThread == nil, healthTimer == nil else { return }
        installOrRetry()
        healthTimer?.invalidate()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHealth() }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification,
                     NSWorkspace.screensDidWakeNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { self?.rebuild(reason: note.name.rawValue) }
            })
        }
    }

    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        healthTimer?.invalidate()
        healthTimer = nil
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers = []
        removeTap()
        reset()
    }

    private func removeTap() {
        tapThread?.shutdown()
        tapThread = nil
        isListening = false
    }

    private func installOrRetry() {
        guard !installTap() else { return }
        // No permission yet: keep trying quietly until the user grants it.
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                if self.installTap() { timer.invalidate(); self.retryTimer = nil }
            }
        }
    }

    private func installTap() -> Bool {
        let thread = EventTapThread { [weak self] event in
            // Called on the tap thread: hand over to the main actor.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(event) } }
        }
        guard thread.startAndWait() else { return false }
        tapThread = thread
        isListening = true
        Log.wheel.notice("key tap installed for \(String(describing: self.key), privacy: .public)")
        return true
    }

    private func rebuild(reason: String) {
        guard tapThread != nil || retryTimer == nil else { return }
        Log.wheel.notice("rebuilding key tap: \(reason, privacy: .public)")
        recoveries += 1
        removeTap()
        if isDown, keyIsCertainlyUp() { released() }
        installOrRetry()
    }

    private func checkHealth() {
        guard let thread = tapThread else { return }
        switch thread.health {
        case .ok: break
        case .disabled:
            recoveries += 1
            thread.enable()
            Log.wheel.notice("key tap was disabled; re-enabled")
            resync()
        case .dead:
            rebuild(reason: "tap invalidated")
        }
    }

    /// Re-reads the key from the system after events may have been lost.
    private func resync() {
        if isDown, keyIsCertainlyUp() { released() }
    }

    /// Internal (not private) so tests can feed synthetic events.
    func handle(_ event: EventTapThread.Event) {
        switch event.type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            recoveries += 1
            Log.wheel.notice("key tap disabled by system (\(event.type.rawValue)); re-enabled")
            resync()
        case .flagsChanged:
            let down = key.isDown(event.flags)
            if key.keyCodes.contains(event.keyCode) {
                if down, !isDown { pressed(flags: event.flags) } else if !down, isDown { released() }
            } else if isDown {
                if !down {
                    // Our key's flag vanished on another key's event: its release was missed.
                    released()
                } else {
                    // Another modifier joined in: it's a chord, not our gesture.
                    interrupt()
                }
            }
        case .keyDown:
            guard isDown else { break }
            if holdActive {
                holdActive = false
                interrupted = true
                onHoldAborted?()
            } else {
                interrupt()
            }
        case .leftMouseDown, .rightMouseDown:
            // While the wheel is open, clicks belong to the wheel.
            if isDown, !holdActive { interrupt() }
        default:
            break
        }
    }

    private func pressed(flags: CGEventFlags) {
        isDown = true
        downAt = Date()
        holdActive = false
        // Ignore when used as part of a shortcut with other modifiers already down.
        let others: CGEventFlags = [.maskCommand, .maskControl, .maskShift]
        interrupted = !flags.intersection(others).isEmpty || (key == .fn && flags.contains(.maskAlternate))
        holdTimer?.invalidate()
        startWatchdog()
        guard !interrupted else { return }
        onPress?()
        guard onHoldStart != nil else { return }
        let timer = Timer(timeInterval: holdDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isDown, !self.interrupted else { return }
                if self.keyIsCertainlyUp() { self.released(); return }
                self.holdActive = true
                self.onHoldStart?()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    private func released() {
        let duration = Date().timeIntervalSince(downAt)
        holdTimer?.invalidate()
        let wasHold = holdActive
        let wasInterrupted = interrupted
        reset()
        if wasHold {
            onHoldEnd?()
        } else if !wasInterrupted, duration <= tapMaxDuration {
            onTap?()
        } else {
            onCancel?()
        }
    }

    private func interrupt() {
        guard !interrupted else { return }
        interrupted = true
        holdTimer?.invalidate()
        onCancel?()
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.isDown else { timer.invalidate(); return }
                if self.keyIsCertainlyUp() {
                    Log.wheel.notice("missed key release caught by watchdog")
                    self.recoveries += 1
                    self.released()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func reset() {
        isDown = false
        holdActive = false
        interrupted = false
        watchdog?.invalidate()
        watchdog = nil
    }
}

/// Owns a listen-only CGEventTap on a dedicated thread with its own run loop.
final class EventTapThread: @unchecked Sendable {
    struct Event: Sendable {
        let type: CGEventType
        let keyCode: Int64
        let flags: CGEventFlags
    }

    enum Health { case ok, disabled, dead }

    private let deliver: @Sendable (Event) -> Void
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var thread: Thread?

    init(deliver: @escaping @Sendable (Event) -> Void) {
        self.deliver = deliver
    }

    /// Creates the tap on a new thread. False if macOS refused (no permission).
    func startAndWait() -> Bool {
        let ready = DispatchSemaphore(value: 0)
        let result = Box(false)
        let thread = Thread { [self] in
            let ok = self.createTap()
            result.value = ok
            ready.signal()
            guard ok else { return }
            CFRunLoopRun()
        }
        thread.name = "Toolbelt key tap"
        thread.qualityOfService = .userInteractive
        self.thread = thread
        thread.start()
        ready.wait()
        return result.value
    }

    private final class Box: @unchecked Sendable {
        var value: Bool
        init(_ value: Bool) { self.value = value }
    }

    private func createTap() -> Bool {
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.rightMouseDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: CGEventMask(mask),
                                          callback: { _, type, event, refcon in
                                              guard let refcon else { return Unmanaged.passUnretained(event) }
                                              let me = Unmanaged<EventTapThread>.fromOpaque(refcon).takeUnretainedValue()
                                              me.received(type: type, event: event)
                                              return Unmanaged.passUnretained(event)
                                          },
                                          userInfo: refcon) else {
            return false
        }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        let loop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(loop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        lock.lock()
        self.tap = tap
        self.runLoop = loop
        lock.unlock()
        return true
    }

    private func received(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Re-enable right here, before anything else can be missed.
            enable()
        }
        let keyCode = type == .flagsChanged || type == .keyDown ? event.getIntegerValueField(.keyboardEventKeycode) : 0
        deliver(Event(type: type, keyCode: keyCode, flags: event.flags))
    }

    var health: Health {
        lock.lock(); defer { lock.unlock() }
        guard let tap, CFMachPortIsValid(tap) else { return .dead }
        return CGEvent.tapIsEnabled(tap: tap) ? .ok : .disabled
    }

    func enable() {
        lock.lock(); defer { lock.unlock() }
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    func shutdown() {
        lock.lock()
        let tap = self.tap, loop = runLoop
        self.tap = nil
        runLoop = nil
        lock.unlock()
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let loop { CFRunLoopStop(loop) }
    }
}
