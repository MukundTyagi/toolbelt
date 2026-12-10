import AppKit
import SwiftUI
import Combine

struct FocusConfig: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable { case block, allow }
    enum AppAction: String, Codable, CaseIterable { case hide, quit }
    var mode: Mode = .block
    var apps: [String] = []
    var sites: [String] = ["x.com", "twitter.com", "facebook.com", "instagram.com", "reddit.com", "tiktok.com", "youtube.com", "news.ycombinator.com"]
    var appAction: AppAction = .hide
    var minutes: Int = 25

    static let key = "focus.config"
    static func load() -> FocusConfig {
        (UserDefaults.standard.data(forKey: key)).flatMap { try? JSONDecoder().decode(FocusConfig.self, from: $0) } ?? FocusConfig()
    }
    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }

    /// Apps that are never hidden in allow-list mode.
    static let alwaysAllowed: Set<String> = ["com.apple.finder", "com.apple.loginwindow", "com.apple.systempreferences",
                                             "com.apple.dock", "com.apple.Spotlight", "com.apple.controlcenter"]

    func blocks(app bundleID: String) -> Bool {
        if bundleID == Bundle.main.bundleIdentifier || Self.alwaysAllowed.contains(bundleID) { return false }
        switch mode {
        case .block: return apps.contains(bundleID)
        case .allow: return !apps.contains(bundleID)
        }
    }

    func blocks(host: String) -> Bool {
        let h = host.lowercased().hasPrefix("www.") ? String(host.lowercased().dropFirst(4)) : host.lowercased()
        let match = sites.contains { s in
            let s = s.lowercased().trimmingCharacters(in: .whitespaces)
            return !s.isEmpty && (h == s || h.hasSuffix("." + s))
        }
        return mode == .block ? match : !match && !sites.isEmpty
    }
}

struct FocusSessionState: Codable, Equatable {
    var goal: String
    var start: Date
    /// nil = until stopped.
    var end: Date?
    var snoozedUntil: Date?
    var config: FocusConfig
}

@MainActor
final class FocusManager: ObservableObject {
    static let shared = FocusManager()
    @Published private(set) var session: FocusSessionState?
    @Published private(set) var now = Date()
    private var tick: Timer?
    private var statusItem: NSStatusItem?
    private var activationObserver: Any?
    private var lastSiteCheck = Date.distantPast
    private var lastBlockedHUD = Date.distantPast
    private static let stateKey = "focus.session"

    init() {
        LauncherStore.shared.exec("""
        CREATE TABLE IF NOT EXISTS focus_sessions(id INTEGER PRIMARY KEY, goal TEXT NOT NULL, start REAL NOT NULL, end REAL NOT NULL, completed INTEGER NOT NULL)
        """)
    }

    /// Resumes a session that was running when Toolbelt quit.
    func restore() {
        guard let d = UserDefaults.standard.data(forKey: Self.stateKey),
              let s = try? JSONDecoder().decode(FocusSessionState.self, from: d) else { return }
        if let end = s.end, end < Date() { finish(completed: true, state: s); return }
        session = s
        begin()
    }

    var isActive: Bool { session != nil }
    var isSnoozed: Bool { (session?.snoozedUntil ?? .distantPast) > now }
    var remaining: TimeInterval? { session?.end.map { max(0, $0.timeIntervalSince(now)) } }
    var elapsed: TimeInterval { session.map { now.timeIntervalSince($0.start) } ?? 0 }
    var progress: Double? {
        guard let s = session, let end = s.end else { return nil }
        return min(1, elapsed / end.timeIntervalSince(s.start))
    }

    var clock: String {
        let t = Int(remaining ?? elapsed)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    func start(goal: String, minutes: Int?, config: FocusConfig = .load()) {
        if session != nil { finish(completed: false) }
        let g = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        session = FocusSessionState(goal: g.isEmpty ? "Focus" : g, start: Date(),
                                    end: minutes.map { Date().addingTimeInterval(Double($0) * 60) }, snoozedUntil: nil, config: config)
        persist()
        begin()
        HUD.shared.success("Focus started", detail: session!.goal + (minutes.map { " · \($0) min" } ?? ""))
        // Hide anything already open that the session blocks.
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let id = app.bundleIdentifier, config.blocks(app: id), config.mode == .block { enforce(app) }
        }
    }

    func snooze(minutes: Int = 5) {
        guard var s = session else { return }
        s.snoozedUntil = Date().addingTimeInterval(Double(minutes) * 60)
        session = s
        persist()
        HUD.shared.success("Focus snoozed", detail: "Blocking resumes in \(minutes) minutes")
    }

    func resume() {
        guard var s = session else { return }
        s.snoozedUntil = nil
        session = s
        persist()
    }

    func extend(minutes: Int) {
        guard var s = session else { return }
        s.end = (s.end ?? Date()).addingTimeInterval(Double(minutes) * 60)
        session = s
        persist()
    }

    func complete() { finish(completed: true) }
    func cancel() { finish(completed: false) }

    private func finish(completed: Bool, state: FocusSessionState? = nil) {
        guard let s = state ?? session else { return }
        let end = min(Date(), s.end ?? Date())
        if end.timeIntervalSince(s.start) > 30 {
            LauncherStore.shared.exec("INSERT INTO focus_sessions(goal, start, end, completed) VALUES(?,?,?,?)",
                                      [.text(s.goal), .real(s.start.timeIntervalSince1970), .real(end.timeIntervalSince1970), .int(completed ? 1 : 0)])
        }
        session = nil
        UserDefaults.standard.removeObject(forKey: Self.stateKey)
        tick?.invalidate(); tick = nil
        if let o = activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); activationObserver = nil }
        if let item = statusItem { NSStatusBar.system.removeStatusItem(item); statusItem = nil }
        if state == nil {
            let mins = Int(end.timeIntervalSince(s.start) / 60)
            if completed { HUD.shared.success("Focus complete", detail: "\(s.goal) · \(mins) min") }
            else { HUD.shared.success("Focus ended", detail: "\(mins) min") }
        }
    }

    /// Minutes focused today.
    func todayMinutes() -> Int {
        let start = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        let done = LauncherStore.shared.query("SELECT coalesce(sum(end - start), 0) FROM focus_sessions WHERE start >= ?", [.real(start)]).first?.first?.real ?? 0
        return Int((done + (session != nil ? elapsed : 0)) / 60)
    }

    func todayCount() -> Int {
        let start = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        return LauncherStore.shared.query("SELECT count(*) FROM focus_sessions WHERE start >= ? AND completed = 1", [.real(start)]).first?.first?.int ?? 0
    }

    private func persist() {
        if let s = session { UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: Self.stateKey) }
    }

    private func begin() {
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { FocusManager.shared.onTick() } }
        if activationObserver == nil {
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { n in
                let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                MainActor.assumeIsolated { if let app { FocusManager.shared.check(app) } }
            }
        }
        installStatusItem()
        onTick()
    }

    private func onTick() {
        now = Date()
        guard let s = session else { return }
        if let end = s.end, now >= end { finish(completed: true); NSSound(named: "Glass")?.play(); return }
        statusItem?.button?.title = " " + (isSnoozed ? "Snoozed" : clock)
        if !isSnoozed, now.timeIntervalSince(lastSiteCheck) >= 2, let front = NSWorkspace.shared.frontmostApplication {
            lastSiteCheck = now
            checkSite(front)
        }
    }

    private func check(_ app: NSRunningApplication) {
        guard let s = session, !isSnoozed, let id = app.bundleIdentifier, app.activationPolicy == .regular else { return }
        if s.config.blocks(app: id) { enforce(app) }
    }

    private func enforce(_ app: NSRunningApplication) {
        guard let s = session else { return }
        if s.config.appAction == .quit { app.terminate() } else { app.hide() }
        if Date().timeIntervalSince(lastBlockedHUD) > 3 {
            lastBlockedHUD = Date()
            HUD.shared.failure("\(app.localizedName ?? "That app") is blocked", detail: "Focusing on: \(s.goal)")
        }
    }

    private static let browsers: [String: (get: String, set: String)] = [
        "com.apple.Safari": ("return URL of front document", "set URL of front document to "),
        "com.google.Chrome": ("return URL of active tab of front window", "set URL of active tab of front window to "),
        "company.thebrowser.Browser": ("return URL of active tab of front window", "set URL of active tab of front window to "),
        "com.brave.Browser": ("return URL of active tab of front window", "set URL of active tab of front window to "),
        "com.microsoft.edgemac": ("return URL of active tab of front window", "set URL of active tab of front window to "),
    ]

    /// If the front browser tab is a blocked site, swaps it for a short "blocked" page.
    private func checkSite(_ app: NSRunningApplication) {
        guard let s = session, let id = app.bundleIdentifier, let b = Self.browsers[id], !s.config.sites.isEmpty else { return }
        var err: NSDictionary?
        guard let url = NSAppleScript(source: "tell application id \"\(id)\" to \(b.get)")?.executeAndReturnError(&err).stringValue,
              let host = URL(string: url)?.host, s.config.blocks(host: host) else { return }
        let page = Self.blockedPage(goal: s.goal, host: host)
        _ = NSAppleScript(source: "tell application id \"\(id)\" to \(b.set)\"\(page.absoluteString)\"")?.executeAndReturnError(&err)
    }

    private static func blockedPage(goal: String, host: String) -> URL {
        let esc = { (s: String) in s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
        let html = """
        <!doctype html><meta charset="utf-8"><title>Blocked during focus</title>
        <style>body{font:15px -apple-system,system-ui;display:grid;place-items:center;height:100vh;margin:0;color:#444;background:#f5f5f7}
        @media(prefers-color-scheme:dark){body{background:#1d1d1f;color:#ccc}}h1{font-size:22px;margin:0 0 6px}</style>
        <div><h1>\(esc(host)) is blocked</h1><p>You're focusing on: <b>\(esc(goal))</b></p></div>
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("toolbelt-focus-blocked.html")
        try? html.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func installStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "target", accessibilityDescription: "Focus")
        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        let menu = NSMenu()
        menu.delegate = FocusMenuDelegate.shared
        item.menu = menu
        statusItem = item
    }
}

/// Rebuilds the menu-bar timer's menu each time it opens.
final class FocusMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = FocusMenuDelegate()
    private var targets: [MenuTarget] = []

    func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            let f = FocusManager.shared
            menu.removeAllItems()
            targets = []
            func add(_ title: String, _ action: @escaping @MainActor () -> Void) {
                let t = MenuTarget(action)
                targets.append(t)
                let i = NSMenuItem(title: title, action: #selector(MenuTarget.fire), keyEquivalent: "")
                i.target = t
                menu.addItem(i)
            }
            let header = NSMenuItem(title: f.session?.goal ?? "Focus", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            let info = NSMenuItem(title: f.remaining != nil ? "\(f.clock) left" : "\(f.clock) so far", action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
            menu.addItem(.separator())
            if f.isSnoozed { add("Resume Blocking") { f.resume() } } else { add("Snooze for 5 Minutes") { f.snooze() } }
            if f.remaining != nil { add("Add 15 Minutes") { f.extend(minutes: 15) } }
            add("Complete Session") { f.complete() }
            add("Cancel Session") { f.cancel() }
        }
    }
}

extension LauncherController {
    func openStartFocus() {
        push(LauncherPage(title: "Start Focus Session", placeholder: "What are you focusing on?", icon: .symbol("target", .red), kind: .list({ q in
            let cfg = FocusConfig.load()
            let goal = q.trimmingCharacters(in: .whitespaces)
            let what = cfg.mode == .block ? "Blocks \(cfg.apps.count) app\(cfg.apps.count == 1 ? "" : "s") and \(cfg.sites.count) site\(cfg.sites.count == 1 ? "" : "s")"
                                          : "Only allows \(cfg.apps.count) app\(cfg.apps.count == 1 ? "" : "s") and \(cfg.sites.count) site\(cfg.sites.count == 1 ? "" : "s")"
            var durations = [cfg.minutes, 25, 50, 90].reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }
            durations.sort()
            let items = durations.map { m in
                SearchItem(id: "focus:\(m)", title: goal.isEmpty ? "Focus for \(m) minutes" : "\(goal) — \(m) minutes", subtitle: what,
                           icon: .symbol("timer", .red), kind: .info, accessory: m == cfg.minutes ? "Default" : nil,
                           actions: [LauncherAction("Start Focus", symbol: "play.fill") { c in FocusManager.shared.start(goal: goal, minutes: m); c.hide() }])
            } + [SearchItem(id: "focus:open", title: goal.isEmpty ? "Focus until I stop" : "\(goal) — until I stop", subtitle: what,
                            icon: .symbol("infinity", .red), kind: .info,
                            actions: [LauncherAction("Start Focus", symbol: "play.fill") { c in FocusManager.shared.start(goal: goal, minutes: nil); c.hide() }])]
            let edit = SearchItem(id: "focus:edit", title: "Edit Blocked Apps and Sites…", icon: .symbol("slider.horizontal.3", .gray), kind: .info,
                                  actions: [LauncherAction("Edit", symbol: "pencil") { c in c.editFocusConfig() }])
            return [SearchSection(title: "Duration", items: items), SearchSection(title: "", items: [edit])]
        })))
    }

    func editFocusConfig() {
        hide()
        EditorWindow.shared.open(title: "Focus Settings", size: NSSize(width: 520, height: 560)) { close in
            FocusConfigEditor(config: FocusConfig.load(), onSave: { $0.save(); close() }, onCancel: close)
        }
    }
}

struct FocusConfigEditor: View {
    @State var config: FocusConfig
    let onSave: (FocusConfig) -> Void
    let onCancel: () -> Void
    @State private var sitesText = ""

    var body: some View {
        Form {
            Picker("During focus", selection: $config.mode) {
                Text("Block these apps and sites").tag(FocusConfig.Mode.block)
                Text("Allow only these apps and sites").tag(FocusConfig.Mode.allow)
            }
            Picker("Blocked apps are", selection: $config.appAction) {
                Text("Hidden").tag(FocusConfig.AppAction.hide)
                Text("Quit").tag(FocusConfig.AppAction.quit)
            }
            Stepper("Default length: \(config.minutes) minutes", value: $config.minutes, in: 5...240, step: 5)
            AppListEditor(title: "Apps", apps: $config.apps)
            VStack(alignment: .leading, spacing: 4) {
                Text("Websites, one per line (subdomains included)")
                TextEditor(text: $sitesText)
                    .font(.system(size: 12, design: .monospaced)).frame(height: 120)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
                Text("Sites are checked in Safari, Chrome, Arc, Brave and Edge. Toolbelt asks once to control each browser.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { sitesText = config.sites.joined(separator: "\n") }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save") {
                    config.sites = sitesText.split(whereSeparator: \.isNewline).map { s in
                        var h = s.trimmingCharacters(in: .whitespaces).lowercased()
                        if let u = URL(string: h), let host = u.host { h = host }
                        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
                    }.filter { !$0.isEmpty }
                    onSave(config)
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
    }
}

final class FocusWidget: LauncherWidget {
    private var bag = Set<AnyCancellable>()

    init() {
        super.init(id: "focus", title: "Focus", symbol: "target")
        FocusManager.shared.$now.throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.render() } }
            .store(in: &bag)
    }
    override var refreshInterval: TimeInterval { 1 }
    override var primaryTitle: String { FocusManager.shared.isActive ? "Complete Session" : "Start Focus Session" }

    override func refresh() async { render() }

    private func render() {
        let f = FocusManager.shared
        guard let s = f.session else {
            let mins = f.todayMinutes()
            template = .status(WStatus(symbol: "target", color: .red, headline: mins > 0 ? "\(mins) min today" : "Ready",
                                       title: "Start a focus session", subtitle: "↵ to choose a goal and length"))
            return
        }
        template = .stats([
            WStat(id: "time", label: f.isSnoozed ? "Snoozed" : (f.remaining != nil ? "Left" : "Elapsed"), value: f.clock,
                  fraction: f.progress, color: f.isSnoozed ? .orange : .red),
            WStat(id: "goal", label: s.goal, value: "\(f.todayMinutes())m", fraction: nil, color: .secondary),
        ])
    }

    override func primary(_ c: LauncherController) {
        if FocusManager.shared.isActive { FocusManager.shared.complete(); render() } else { c.openStartFocus() }
    }

    override func actions(_ c: LauncherController) -> [LauncherAction] {
        let f = FocusManager.shared
        guard f.isActive else {
            return [LauncherAction("Edit Blocked Apps and Sites", symbol: "slider.horizontal.3", shortcut: .cmd("e")) { c in c.editFocusConfig() }]
        }
        return [
            f.isSnoozed ? LauncherAction("Resume Blocking", symbol: "play", shortcut: .cmd("s")) { _ in f.resume() }
                        : LauncherAction("Snooze 5 Minutes", symbol: "moon.zzz", shortcut: .cmd("s")) { _ in f.snooze() },
            LauncherAction("Add 15 Minutes", symbol: "plus", shortcut: .cmd("=")) { _ in f.extend(minutes: 15) },
            LauncherAction("Cancel Session", symbol: "xmark", shortcut: .ctrlX, style: .destructive) { _ in f.cancel() },
        ]
    }
}
