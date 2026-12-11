import AppKit
import Combine
import IOKit.pwr_mgt

final class AwakeSettings: ObservableObject {
    static let shared = AwakeSettings()
    private let d: UserDefaults

    /// Minutes for the default session; 0 means indefinitely.
    @Published var defaultMinutes: Int { didSet { d.set(defaultMinutes, forKey: "awake.defaultMinutes") } }
    @Published var allowDisplaySleep: Bool { didSet { d.set(allowDisplaySleep, forKey: "awake.allowDisplaySleep") } }
    @Published var batteryCutoffEnabled: Bool { didSet { d.set(batteryCutoffEnabled, forKey: "awake.battery.enabled") } }
    @Published var batteryCutoff: Int { didSet { d.set(batteryCutoff, forKey: "awake.battery.percent") } }
    @Published var startAtLaunch: Bool { didSet { d.set(startAtLaunch, forKey: "awake.startAtLaunch") } }
    @Published var notifyOnEnd: Bool { didSet { d.set(notifyOnEnd, forKey: "awake.notify") } }
    @Published var showIcon: Bool { didSet { d.set(showIcon, forKey: "awake.icon.show") } }
    @Published var showTimeInMenuBar: Bool { didSet { d.set(showTimeInMenuBar, forKey: "awake.icon.time") } }
    /// Clicking the icon starts or ends the default session; the menu is on right-click.
    @Published var clickToggles: Bool { didSet { d.set(clickToggles, forKey: "awake.icon.clickToggles") } }
    @Published var triggers: [AwakeTrigger] {
        didSet { d.set(try? JSONEncoder().encode(triggers), forKey: "awake.triggers") }
    }
    @Published var driveAliveEnabled: Bool { didSet { d.set(driveAliveEnabled, forKey: "awake.drive.enabled") } }
    /// Mount paths of the drives to keep spinning.
    @Published var driveAliveVolumes: [String] { didSet { d.set(driveAliveVolumes, forKey: "awake.drive.volumes") } }
    @Published var driveAliveSeconds: Int { didSet { d.set(driveAliveSeconds, forKey: "awake.drive.interval") } }
    @Published var driveAliveOnlyInSessions: Bool { didSet { d.set(driveAliveOnlyInSessions, forKey: "awake.drive.onlySessions") } }
    @Published var nudgeEnabled: Bool { didSet { d.set(nudgeEnabled, forKey: "awake.nudge.enabled") } }
    @Published var nudgeMinutes: Int { didSet { d.set(nudgeMinutes, forKey: "awake.nudge.minutes") } }

    init(defaults: UserDefaults = .standard) {
        d = defaults
        d.register(defaults: [
            "awake.defaultMinutes": 0, "awake.allowDisplaySleep": false,
            "awake.battery.enabled": true, "awake.battery.percent": 20,
            "awake.startAtLaunch": false, "awake.notify": true,
            "awake.icon.show": true, "awake.icon.time": false, "awake.icon.clickToggles": false,
            "awake.drive.enabled": false, "awake.drive.interval": 60, "awake.drive.onlySessions": true,
            "awake.nudge.enabled": false, "awake.nudge.minutes": 4,
        ])
        defaultMinutes = d.integer(forKey: "awake.defaultMinutes")
        allowDisplaySleep = d.bool(forKey: "awake.allowDisplaySleep")
        batteryCutoffEnabled = d.bool(forKey: "awake.battery.enabled")
        batteryCutoff = d.integer(forKey: "awake.battery.percent")
        startAtLaunch = d.bool(forKey: "awake.startAtLaunch")
        notifyOnEnd = d.bool(forKey: "awake.notify")
        showIcon = d.bool(forKey: "awake.icon.show")
        showTimeInMenuBar = d.bool(forKey: "awake.icon.time")
        clickToggles = d.bool(forKey: "awake.icon.clickToggles")
        triggers = d.data(forKey: "awake.triggers").flatMap { try? JSONDecoder().decode([AwakeTrigger].self, from: $0) } ?? []
        driveAliveEnabled = d.bool(forKey: "awake.drive.enabled")
        driveAliveVolumes = d.stringArray(forKey: "awake.drive.volumes") ?? []
        driveAliveSeconds = d.integer(forKey: "awake.drive.interval")
        driveAliveOnlyInSessions = d.bool(forKey: "awake.drive.onlySessions")
        nudgeEnabled = d.bool(forKey: "awake.nudge.enabled")
        nudgeMinutes = d.integer(forKey: "awake.nudge.minutes")
    }

    var defaultKind: AwakeSessionKind {
        defaultMinutes > 0 ? .duration(TimeInterval(defaultMinutes * 60)) : .indefinite
    }
}

/// Keeps the Mac awake with IOKit power assertions, the way `caffeinate` does,
/// and decides when sessions start and end.
@MainActor
final class AwakeEngine: ObservableObject {
    static let shared = AwakeEngine()

    @Published private(set) var session: AwakeSession?
    /// Bumped every second while a session runs, for countdowns.
    @Published private(set) var tick = Date()
    /// Why the last session ended, for the menu.
    @Published private(set) var lastEnd: String?
    private(set) var isRunning = false

    let settings: AwakeSettings
    private let sampler = AwakeSampler()
    private var assertions: [IOPMAssertionID] = []
    private var timer: Timer?
    private var driveTimer: Timer?
    private var bag = Set<AnyCancellable>()
    private var seconds = 0
    /// A trigger the user switched off by ending its session; it may start
    /// again once it has stopped matching.
    private var suppressed: Set<UUID> = []
    private var download: (size: Int64, changed: Date)?
    private var lastNudge = Date.distantPast
    var onChange: (() -> Void)?

    init(settings: AwakeSettings = .shared) {
        self.settings = settings
    }

    var isActive: Bool { session != nil }

    // MARK: - Lifecycle

    func startEngine() {
        guard !isRunning else { return }
        isRunning = true
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.everySecond() }
        }
        timer?.tolerance = 0.2
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didMountNotification,
                     NSWorkspace.didUnmountNotification, NSWorkspace.didActivateApplicationNotification] {
            center.publisher(for: name)
                .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.evaluate() } }
                .store(in: &bag)
        }
        settings.$triggers.dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.evaluate() } }
            .store(in: &bag)
        settings.objectWillChange
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.configureDriveAlive() } }
            .store(in: &bag)
        if settings.startAtLaunch { start(settings.defaultKind) }
        evaluate()
        configureDriveAlive()
    }

    func stopEngine() {
        isRunning = false
        timer?.invalidate(); timer = nil
        driveTimer?.invalidate(); driveTimer = nil
        bag.removeAll()
        end(reason: nil, notify: false)
    }

    // MARK: - Sessions

    func start(_ kind: AwakeSessionKind, allowDisplaySleep: Bool? = nil) {
        if case .whileApp(let id, let name) = kind, NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            HUD.shared.failure("\(name) isn't running")
            return
        }
        if let battery = batteryBlock() {
            HUD.shared.failure("Not keeping awake", detail: battery)
            return
        }
        if !kind.isTrigger, case .trigger(let id, _)? = session?.kind {
            suppressed.insert(id)   // a manual session takes over; don't let the trigger restart underneath
        }
        download = nil
        session = AwakeSession(kind: kind, started: Date(), allowDisplaySleep: allowDisplaySleep ?? settings.allowDisplaySleep)
        lastEnd = nil
        applyAssertions()
        configureDriveAlive()
        onChange?()
    }

    /// Starts the default session, or ends the current one.
    func toggle() {
        if isActive { endByUser() } else { start(settings.defaultKind) }
    }

    func endByUser() {
        if case .trigger(let id, _)? = session?.kind { suppressed.insert(id) }
        end(reason: nil, notify: false)
    }

    /// Switches display sleep for the running session.
    func setAllowDisplaySleep(_ allow: Bool) {
        guard var s = session else { settings.allowDisplaySleep = allow; return }
        s.allowDisplaySleep = allow
        session = s
        applyAssertions()
        onChange?()
    }

    private func end(reason: String?, notify: Bool) {
        guard session != nil else { return }
        session = nil
        lastEnd = reason
        releaseAssertions()
        configureDriveAlive()
        if notify, settings.notifyOnEnd, let reason { HUD.shared.success("Mac can sleep again", detail: reason) }
        onChange?()
    }

    // MARK: - Power assertions

    private func applyAssertions() {
        releaseAssertions()
        guard let session else { return }
        let types = session.allowDisplaySleep
            ? [kIOPMAssertionTypePreventUserIdleSystemSleep]
            : [kIOPMAssertionTypePreventUserIdleDisplaySleep, kIOPMAssertionTypePreventUserIdleSystemSleep]
        let name = "Toolbelt Keep Awake (\(session.summary()))" as CFString
        for type in types {
            var id: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), name, &id) == kIOReturnSuccess {
                assertions.append(id)
            }
        }
    }

    private func releaseAssertions() {
        for id in assertions { IOPMAssertionRelease(id) }
        assertions = []
    }

    /// Whether the system confirms it's holding our assertions (for diagnostics).
    var assertionCount: Int { assertions.count }

    // MARK: - Checks

    private func everySecond() {
        seconds += 1
        if let s = session {
            tick = Date()
            if let left = s.remaining(), left <= 0 {
                end(reason: s.kind == .indefinite ? nil : "The time you set is up.", notify: true)
            }
            onChange?()
        }
        if seconds % 5 == 0 { evaluate() }
    }

    /// The battery is too low to stay awake: why, or nil.
    func batteryBlock(_ power: (onAdapter: Bool, percent: Int?) = AwakeSampler.power()) -> String? {
        guard settings.batteryCutoffEnabled, !power.onAdapter, let p = power.percent, p <= settings.batteryCutoff else { return nil }
        return "Battery is at \(p)%."
    }

    func evaluate() {
        guard isRunning else { return }
        let needsWiFi = settings.triggers.contains { $0.enabled && $0.conditions.contains { if case .wifi = $0 { return true }; return false } }
        let needsCPU = settings.triggers.contains { $0.enabled && $0.conditions.contains { if case .cpuAbove = $0 { return true }; return false } }
        let context = sampler.sample(needsWiFi: needsWiFi, needsCPU: needsCPU)
        let matching = settings.triggers.filter { $0.matches(context) }
        suppressed = suppressed.filter { id in matching.contains { $0.id == id } }

        if let s = session {
            if let reason = batteryBlock((context.onPowerAdapter, context.batteryPercent)) {
                end(reason: reason, notify: true)
                return
            }
            switch s.kind {
            case .whileApp(let id, let name) where !context.runningApps.contains(id):
                end(reason: "\(name) quit.", notify: true)
            case .whileDownloading(let path):
                checkDownload(path)
            case .trigger(let id, let name) where !matching.contains(where: { $0.id == id }):
                end(reason: "“\(name)” no longer applies.", notify: false)
                evaluate()
            default:
                break
            }
            nudgeIfIdle()
            return
        }

        guard batteryBlock((context.onPowerAdapter, context.batteryPercent)) == nil,
              let trigger = matching.first(where: { !suppressed.contains($0.id) }) else { return }
        start(.trigger(id: trigger.id, name: trigger.name), allowDisplaySleep: trigger.allowDisplaySleep)
    }

    /// A download is finished when its file stops growing for a minute, or
    /// when the browser's temporary file is renamed away.
    private func checkDownload(_ path: String) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        guard let size = attrs?[.size] as? Int64 ?? (attrs?[.size] as? NSNumber)?.int64Value else {
            end(reason: "\((path as NSString).lastPathComponent) finished downloading.", notify: true)
            return
        }
        if download?.size != size { download = (size, Date()); return }
        if let d = download, Date().timeIntervalSince(d.changed) > 60 {
            end(reason: "\((path as NSString).lastPathComponent) stopped changing.", notify: true)
        }
    }

    /// Moves the pointer a pixel and back after a while without input, so
    /// chat apps don't mark you away.
    private func nudgeIfIdle() {
        guard settings.nudgeEnabled else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let interval = TimeInterval(max(1, settings.nudgeMinutes) * 60)
        guard idle >= interval, Date().timeIntervalSince(lastNudge) >= interval else { return }
        lastNudge = Date()
        let here = CGEvent(source: nil)?.location ?? .zero
        for p in [CGPoint(x: here.x + 1, y: here.y), here] {
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Drive Alive

    private func configureDriveAlive() {
        let wanted = isRunning && settings.driveAliveEnabled && !settings.driveAliveVolumes.isEmpty
            && (!settings.driveAliveOnlyInSessions || isActive)
        if !wanted { driveTimer?.invalidate(); driveTimer = nil; return }
        let interval = TimeInterval(max(15, settings.driveAliveSeconds))
        if let t = driveTimer, t.timeInterval == interval { return }
        driveTimer?.invalidate()
        driveTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.touchDrives() }
        }
        touchDrives()
    }

    /// Writes a few bytes to each chosen drive so it doesn't spin down.
    func touchDrives() {
        let volumes = settings.driveAliveVolumes
        DispatchQueue.global(qos: .utility).async {
            for volume in volumes where FileManager.default.fileExists(atPath: volume) {
                let url = URL(fileURLWithPath: volume).appendingPathComponent(".toolbelt-drive-alive")
                try? Data(Date().timeIntervalSince1970.description.utf8).write(to: url, options: .atomic)
            }
        }
    }
}
