import AppKit
import Combine
import SwiftUI

/// Keeps the Mac (and optionally its display and drives) awake: by hand, for
/// a while, until a time, while an app runs or a file downloads, or whenever
/// a trigger's conditions hold.
@MainActor
final class KeepAwakeModule: ToolModule {
    let id = "awake"
    let title = "Keep Awake"
    let symbol = "cup.and.saucer"
    let summary = "Stop your Mac from sleeping: for a while, until a time, while an app runs, or automatically with triggers."

    let engine = AwakeEngine.shared
    var settings: AwakeSettings { engine.settings }
    private(set) var isRunning = false
    private var item: NSStatusItem?
    private var bag = Set<AnyCancellable>()
    private let openSettings: () -> Void
    private lazy var menuTarget = MenuTarget { [weak self] in self?.engine.toggle() }

    init(openSettings: @escaping () -> Void) {
        self.openSettings = openSettings
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        engine.onChange = { [weak self] in self?.updateIcon() }
        engine.startEngine()
        Shortcuts.shared.bind("awake.toggle") { [weak self] in
            guard let self else { return }
            self.engine.toggle()
            HUD.shared.success(self.engine.isActive ? "Keeping your Mac awake" : "Mac can sleep again",
                               detail: self.engine.session?.summary() ?? "")
        }
        settings.$showIcon.combineLatest(settings.$showTimeInMenuBar)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in MainActor.assumeIsolated { self?.configureIcon() } }
            .store(in: &bag)
    }

    func stop() {
        isRunning = false
        bag.removeAll()
        Shortcuts.shared.unbind("awake.toggle")
        engine.stopEngine()
        engine.onChange = nil
        removeIcon()
    }

    func settingsView() -> AnyView {
        AnyView(KeepAwakeSettingsView(engine: engine, settings: settings))
    }

    func menuItems() -> [NSMenuItem] {
        let item = NSMenuItem(title: engine.isActive ? "Keep Awake: On (\(engine.session!.summary()))" : "Keep Awake: Off",
                              action: #selector(MenuTarget.fire), keyEquivalent: "")
        item.target = menuTarget
        item.state = engine.isActive ? .on : .off
        return [item]
    }

    // MARK: - Menu bar icon

    private func configureIcon() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.settings.showIcon { self.makeIcon() } else { self.removeIcon() }
            self.updateIcon()
        }
    }

    private func makeIcon() {
        guard item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "toolbelt.awake"
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.imagePosition = .imageLeading
        self.item = item
    }

    private func removeIcon() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    private func updateIcon() {
        guard let button = item?.button else { return }
        let on = engine.isActive
        let image = NSImage(systemSymbolName: on ? "cup.and.saucer.fill" : "cup.and.saucer",
                            accessibilityDescription: on ? "Keeping your Mac awake" : "Keep Awake is off")
        image?.isTemplate = true
        button.image = image?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        if on, settings.showTimeInMenuBar, let left = engine.session?.remaining() {
            button.title = " " + AwakeFormat.clock(left)
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        } else {
            button.title = ""
        }
        button.toolTip = on ? "Keeping your Mac awake: \(engine.session!.summary())" : "Keep Awake is off"
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        let secondary = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if settings.clickToggles, !secondary {
            engine.toggle()
            return
        }
        guard let item else { return }
        item.menu = buildMenu()
        item.button?.performClick(nil)
        item.menu = nil
    }

    // MARK: - Menu

    /// The icon's menu at the pointer: for when the icon is hidden (e.g. under the notch).
    func showMenuAtPointer() {
        NSApp.activate(ignoringOtherApps: true)
        buildMenu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let header = NSMenuItem(title: engine.session.map { "Awake · \($0.summary())" } ?? "Keep Awake is off", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if engine.isActive {
            menu.addItem(action("End Session") { $0.engine.endByUser() })
        } else if let last = engine.lastEnd {
            let note = NSMenuItem(title: last, action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
        }
        menu.addItem(.separator())

        menu.addItem(action("Indefinitely") { $0.engine.start(.indefinite) })

        let forMenu = NSMenu()
        for minutes in [5, 10, 15, 30, 60, 120, 180, 240, 360, 480] {
            forMenu.addItem(action(AwakeFormat.title(for: TimeInterval(minutes * 60))) { $0.engine.start(.duration(TimeInterval(minutes * 60))) })
        }
        forMenu.addItem(.separator())
        forMenu.addItem(action("Custom…") { $0.askCustom() })
        menu.addItem(submenu("For", forMenu))

        let untilMenu = NSMenu()
        let calendar = Calendar.current
        let nextHour = calendar.nextDate(after: Date(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? Date()
        for offset in 0..<6 {
            guard let date = calendar.date(byAdding: .hour, value: offset, to: nextHour) else { continue }
            untilMenu.addItem(action(date.formatted(date: .omitted, time: .shortened)) { $0.engine.start(.until(date)) })
        }
        untilMenu.addItem(.separator())
        untilMenu.addItem(action("Custom Time…") { $0.askCustom(prefill: "until ") })
        menu.addItem(submenu("Until", untilMenu))

        let appMenu = NSMenu()
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
        for app in apps {
            guard let bundleID = app.bundleIdentifier, let name = app.localizedName else { continue }
            let item = action(name) { $0.engine.start(.whileApp(bundleID: bundleID, name: name)) }
            item.image = app.icon.map { icon in
                let copy = icon.copy() as! NSImage
                copy.size = NSSize(width: 16, height: 16)
                return copy
            }
            appMenu.addItem(item)
        }
        menu.addItem(submenu("While App Is Running", appMenu))
        menu.addItem(action("While File Downloads…") { $0.chooseDownload() })

        menu.addItem(.separator())
        let displaySleep = action("Allow Display to Sleep") { m in
            m.engine.setAllowDisplaySleep(!(m.engine.session?.allowDisplaySleep ?? m.settings.allowDisplaySleep))
        }
        displaySleep.state = (engine.session?.allowDisplaySleep ?? settings.allowDisplaySleep) ? .on : .off
        menu.addItem(displaySleep)

        let triggers = NSMenu()
        for trigger in settings.triggers {
            let item = action(trigger.name) { m in
                if let i = m.settings.triggers.firstIndex(where: { $0.id == trigger.id }) { m.settings.triggers[i].enabled.toggle() }
            }
            item.state = trigger.enabled ? .on : .off
            triggers.addItem(item)
        }
        if !settings.triggers.isEmpty { triggers.addItem(.separator()) }
        triggers.addItem(action("Edit Triggers…") { $0.openSettings() })
        menu.addItem(submenu("Triggers", triggers))

        menu.addItem(.separator())
        menu.addItem(action("Keep Awake Settings…") { $0.openSettings() })
        return menu
    }

    private func action(_ title: String, _ run: @escaping @MainActor (KeepAwakeModule) -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title) { [weak self] in if let self { run(self) } }
        return item
    }

    private func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    /// "90 min", "2h", "until 6pm".
    func askCustom(prefill: String = "") {
        let alert = NSAlert()
        alert.messageText = "Keep your Mac awake for how long?"
        alert.informativeText = "Type a length like 45 min, 2h or 1h30m, or a time like until 6pm."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = prefill
        field.placeholderString = "2h, 90 min, until 6pm"
        alert.accessoryView = field
        alert.addButton(withTitle: "Start")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let kind = AwakeParser.parse(field.stringValue) {
            engine.start(kind)
        } else {
            HUD.shared.failure("Couldn't read “\(field.stringValue)”", detail: "Try 45 min, 2h or until 6pm.")
        }
    }

    func chooseDownload() {
        let panel = NSOpenPanel()
        panel.message = "Choose the file that's downloading. Your Mac stays awake until it stops changing."
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = "Keep Awake"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        engine.start(.whileDownloading(path: url.path))
    }
}

/// An NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("unused") }

    @objc private func fire() { MainActor.assumeIsolated { handler() } }
}
