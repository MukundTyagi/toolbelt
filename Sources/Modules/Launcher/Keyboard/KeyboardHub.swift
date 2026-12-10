import AppKit
import Carbon.HIToolbox

/// One system-wide keyboard event tap for the launcher's keyboard features:
/// snippet expansion (typed characters), double-tap-modifier hotkeys and the
/// Hyper key. Listen-only unless the Hyper key needs to rewrite events.
final class KeyboardHub: @unchecked Sendable {
    static let shared = KeyboardHub()

    /// Marks events Toolbelt posts itself so the tap ignores them.
    static let syntheticMarker: Int64 = 0x5442_4C54

    private let lock = NSLock()
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var thread: Thread?
    private var isActiveTap = false

    // Configuration (read on the tap thread under the lock).
    private var _hyperEnabled = false
    private var _hyperShift = false
    private var _doubleTapCodes: Set<Int64> = []
    private var _onQuickHyper: (@Sendable () -> Void)?
    private var _onDoubleTap: (@Sendable () -> Void)?
    private var _onTyped: (@Sendable (TypedKey) -> Void)?
    private var _holdCode: Int64?
    private var _onHold: (@Sendable (HoldEvent) -> Void)?
    private var holdIsDown = false

    /// A right-hand modifier held on its own (hold-to-talk).
    enum HoldEvent: Sendable { case down, up, interrupted }
    /// Right Option, Right Command, Right Control → their device-specific flag bits.
    static let holdMasks: [Int64: UInt64] = [61: 0x40, 54: 0x10, 62: 0x2000]

    // Tap-thread state.
    private var hyperDown = false
    private var hyperUsed = false
    private var hyperDownAt: TimeInterval = 0
    private var lastModifierTap: (code: Int64, time: TimeInterval)?
    private var otherKeySinceModifier = false
    private var modifierDownCode: Int64?

    enum TypedKey: Sendable {
        case text(String)
        case backspace
        case reset          // navigation, shortcuts, clicks: forget what was typed
    }

    static let hyperKeyCode: Int64 = 79   // F18, what Caps Lock is remapped to

    func configure(hyper: Bool, hyperShift: Bool, onQuickHyper: (@Sendable () -> Void)?,
                   doubleTapCodes: Set<Int64>, onDoubleTap: (@Sendable () -> Void)?,
                   onTyped: (@Sendable (TypedKey) -> Void)?) {
        lock.lock()
        _hyperEnabled = hyper
        _hyperShift = hyperShift
        _onQuickHyper = onQuickHyper
        _doubleTapCodes = doubleTapCodes
        _onDoubleTap = onDoubleTap
        _onTyped = onTyped
        let needsTap = hyper || !doubleTapCodes.isEmpty || onTyped != nil || _holdCode != nil
        let needsActive = hyper
        let restart = needsTap && (tap == nil || needsActive != isActiveTap)
        let stop = !needsTap && tap != nil
        lock.unlock()
        if restart || stop { self.stop() }
        if restart { start(active: needsActive) }
    }

    /// Sets (or clears) the hold-to-talk key, keeping the rest of the configuration.
    func configureHold(code: Int64?, onHold: (@Sendable (HoldEvent) -> Void)?) {
        lock.lock()
        _holdCode = code.flatMap { Self.holdMasks[$0] != nil ? $0 : nil }
        _onHold = onHold
        let h = _hyperEnabled, hs = _hyperShift, q = _onQuickHyper, d = _doubleTapCodes, od = _onDoubleTap, t = _onTyped
        lock.unlock()
        configure(hyper: h, hyperShift: hs, onQuickHyper: q, doubleTapCodes: d, onDoubleTap: od, onTyped: t)
    }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return tap != nil }

    private func start(active: Bool) {
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [self] in
            let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
                | (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.leftMouseDown.rawValue)
                | (1 << CGEventType.rightMouseDown.rawValue)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            let created = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                            options: active ? .defaultTap : .listenOnly,
                                            eventsOfInterest: CGEventMask(mask), callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let hub = Unmanaged<KeyboardHub>.fromOpaque(refcon).takeUnretainedValue()
                return hub.handle(type, event)
            }, userInfo: refcon)
            self.lock.lock()
            self.tap = created
            self.isActiveTap = active
            self.runLoop = CFRunLoopGetCurrent()
            self.lock.unlock()
            ready.signal()
            guard let created else { return }
            let source = CFMachPortCreateRunLoopSource(nil, created, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: created, enable: true)
            CFRunLoopRun()
        }
        t.name = "Toolbelt keyboard hub"
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
        ready.wait()
    }

    func stop() {
        lock.lock()
        let tap = self.tap, rl = runLoop
        self.tap = nil
        runLoop = nil
        lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let rl { CFRunLoopStop(rl) }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock(); let t = tap; lock.unlock()
            if let t { CGEvent.tapEnable(tap: t, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker {
            return Unmanaged.passUnretained(event)
        }
        lock.lock()
        let hyperOn = _hyperEnabled, hyperShift = _hyperShift
        let quick = _onQuickHyper, doubleCodes = _doubleTapCodes, onDouble = _onDoubleTap, onTyped = _onTyped
        let holdCode = _holdCode, onHold = _onHold
        lock.unlock()
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let now = ProcessInfo.processInfo.systemUptime

        switch type {
        case .leftMouseDown, .rightMouseDown:
            onTyped?(.reset)
            otherKeySinceModifier = true
            return Unmanaged.passUnretained(event)

        case .flagsChanged:
            handleDoubleTap(code: code, flags: event.flags, now: now, codes: doubleCodes, fire: onDouble)
            if let holdCode, let onHold, let mask = Self.holdMasks[holdCode] {
                let down = event.flags.rawValue & mask != 0
                if code == holdCode {
                    if down && !holdIsDown { holdIsDown = true; onHold(.down) }
                    else if !down && holdIsDown { holdIsDown = false; onHold(.up) }
                } else if holdIsDown {
                    holdIsDown = false; onHold(.interrupted)
                }
            }
            return Unmanaged.passUnretained(event)

        case .keyDown, .keyUp:
            // Another key while the talk key is held means it's being used as a modifier.
            if type == .keyDown, holdIsDown, let onHold {
                holdIsDown = false
                onHold(.interrupted)
            }
            // Hyper key.
            if hyperOn, code == Self.hyperKeyCode {
                if type == .keyDown {
                    if !hyperDown { hyperDown = true; hyperUsed = false; hyperDownAt = now }
                } else {
                    if hyperDown, !hyperUsed, now - hyperDownAt < 0.3 { quick?() }
                    hyperDown = false
                }
                return nil
            }
            if hyperOn, hyperDown {
                hyperUsed = true
                var flags = event.flags
                flags.insert([.maskCommand, .maskControl, .maskAlternate])
                if hyperShift { flags.insert(.maskShift) }
                event.flags = flags
                return Unmanaged.passUnretained(event)
            }
            guard type == .keyDown else { return Unmanaged.passUnretained(event) }
            otherKeySinceModifier = true
            guard let onTyped else { return Unmanaged.passUnretained(event) }
            let flags = event.flags
            if flags.contains(.maskCommand) || flags.contains(.maskControl) {
                onTyped(.reset)
                return Unmanaged.passUnretained(event)
            }
            switch Int(code) {
            case kVK_Delete: onTyped(.backspace)
            case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Escape, kVK_Home, kVK_End,
                 kVK_PageUp, kVK_PageDown, kVK_ForwardDelete:
                onTyped(.reset)
            case kVK_Return, kVK_ANSI_KeypadEnter: onTyped(.text("\n"))
            case kVK_Tab: onTyped(.text("\t"))
            default:
                var length = 0
                var chars = [UniChar](repeating: 0, count: 8)
                event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &length, unicodeString: &chars)
                if length > 0 { onTyped(.text(String(utf16CodeUnits: chars, count: length))) }
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// A modifier pressed and released twice quickly, with nothing else in between.
    private func handleDoubleTap(code: Int64, flags: CGEventFlags, now: TimeInterval, codes: Set<Int64>, fire: (@Sendable () -> Void)?) {
        guard let fire, codes.contains(code) else {
            lastModifierTap = nil
            modifierDownCode = nil
            return
        }
        let mask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        let active = flags.intersection(mask)
        let isDown = !active.isEmpty && modifierDownCode == nil
        if isDown {
            // Only this one modifier may be held.
            let single = [CGEventFlags.maskCommand, .maskAlternate, .maskControl, .maskShift].filter { active.contains($0) }.count == 1
            modifierDownCode = single ? code : -1
            otherKeySinceModifier = false
        } else if active.isEmpty, let down = modifierDownCode {
            modifierDownCode = nil
            guard down == code, !otherKeySinceModifier else { lastModifierTap = nil; return }
            if let last = lastModifierTap, last.code == code, now - last.time < 0.35 {
                lastModifierTap = nil
                fire()
            } else {
                lastModifierTap = (code, now)
            }
        }
    }

    // MARK: - Posting keys

    static func post(keyCode: CGKeyCode, flags: CGEventFlags = [], times: Int = 1) {
        let src = CGEventSource(stateID: .combinedSessionState)
        for _ in 0..<times {
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: down) else { continue }
                e.flags = flags
                e.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
                e.post(tap: .cgAnnotatedSessionEventTap)
            }
            if times > 1 { usleep(2500) }
        }
    }

    static func postPaste() { post(keyCode: CGKeyCode(kVK_ANSI_V), flags: .maskCommand) }
}

/// Inserts text into the frontmost app: temporarily puts it on the clipboard
/// (marked transient so clipboard history skips it), presses ⌘V, then puts the
/// previous clipboard back.
enum TextInserter {
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    static func insert(_ text: String, cursorOffsetFromEnd: Int = 0, deleteBefore: Int = 0, restoreClipboard: Bool = true) {
        DispatchQueue.global(qos: .userInteractive).async {
            if deleteBefore > 0 {
                KeyboardHub.post(keyCode: CGKeyCode(kVK_Delete), times: deleteBefore)
                usleep(15_000)
            }
            let saved = DispatchQueue.main.sync { restoreClipboard ? snapshot() : [] }
            DispatchQueue.main.sync {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                pb.setData(Data(), forType: transientType)
            }
            usleep(20_000)
            KeyboardHub.postPaste()
            if cursorOffsetFromEnd > 0 {
                usleep(60_000)
                KeyboardHub.post(keyCode: CGKeyCode(kVK_LeftArrow), times: cursorOffsetFromEnd)
            }
            guard restoreClipboard else { return }
            usleep(350_000)
            DispatchQueue.main.async { restore(saved) }
        }
    }

    /// Every item and type on the general pasteboard.
    static func snapshot() -> [[NSPasteboard.PasteboardType: Data]] {
        (NSPasteboard.general.pasteboardItems ?? []).map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let data = item.data(forType: t) { d[t] = data } }
            return d
        }
    }

    static func restore(_ items: [[NSPasteboard.PasteboardType: Data]]) {
        let pb = NSPasteboard.general
        pb.clearContents()
        guard !items.isEmpty else { return }
        let objects: [NSPasteboardItem] = items.map { dict in
            let item = NSPasteboardItem()
            for (t, data) in dict { item.setData(data, forType: t) }
            item.setData(Data(), forType: transientType)
            return item
        }
        pb.writeObjects(objects)
    }
}
