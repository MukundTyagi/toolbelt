import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// Hover over a file in Finder or on the Desktop, hold fn, and a radial
/// "weapon wheel" of file actions opens under the pointer.
@MainActor
final class FileWheelModule: ToolModule {
    let id = "filewheel"
    let title = "File Wheel"
    let symbol = "circle.grid.cross"
    let summary = "Hold fn over a file for a wheel of convert, shrink and metadata actions."

    let settings = FileWheelSettings.shared
    private let monitor = ModifierKeyMonitor()
    private lazy var wheel = WheelController(settings: settings)
    private var bag = Set<AnyCancellable>()
    private var inspector: HoverInspector?
    private(set) var isRunning = false
    /// Hit test started the moment the key went down, so the wheel can open
    /// the instant the hold delay ends.
    private var prefetch: Task<FinderHitTester.Target?, Never>?
    private var prefetchPoint: CGPoint = .zero
    private var openToken = UUID()

    /// For diagnostics.
    var keyMonitor: ModifierKeyMonitor { monitor }
    private(set) var lastOpenLatencyMs: Int?
    private(set) var lastHitResult = "none yet"

    enum OpenTrigger { case hold, click }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        settings.$trigger.combineLatest(settings.$holdDelay)
            .receive(on: RunLoop.main)
            .sink { [weak self] trigger, delay in self?.configure(trigger: trigger, holdDelay: delay) }
            .store(in: &bag)
        settings.$showInspector
            .receive(on: RunLoop.main)
            .sink { [weak self] on in self?.setInspector(on) }
            .store(in: &bag)
        Shortcuts.shared.bind("filewheel.open") { [weak self] in
            guard let self else { return }
            if self.wheel.isOpen { self.wheel.close() } else { self.openWheelAtCursor(trigger: .click) }
        }
        Shortcuts.shared.bind("filewheel.selection") { [weak self] in
            DispatchQueue.global(qos: .userInitiated).async {
                let urls = FinderHitTester.finderSelection()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if urls.isEmpty { HUD.shared.failure("Nothing selected in Finder") }
                        else { self?.openWheel(for: urls, trigger: .click) }
                    }
                }
            }
        }
        Shortcuts.shared.bind("filewheel.undo") { ActionRunner.undoLast() }
        // Build the wheel's window now so the first open is as quick as later ones.
        DispatchQueue.main.async { [weak self] in self?.wheel.prewarm() }
    }

    func stop() {
        isRunning = false
        bag.removeAll()
        monitor.stop()
        for id in ["filewheel.open", "filewheel.selection", "filewheel.undo"] { Shortcuts.shared.unbind(id) }
        wheel.close(animated: false)
        setInspector(false)
    }

    private func configure(trigger: WheelTrigger, holdDelay: Double) {
        monitor.stop()
        monitor.holdDelay = holdDelay
        switch trigger {
        case .holdFn, .tapFn:
            monitor.key = .fn
        case .holdRightOption:
            monitor.key = .rightOption
        case .shortcut:
            return   // only the keyboard shortcuts open it
        }
        // Hold triggers only fire on hold; tap triggers only on tap.
        let hold = trigger.isHold
        monitor.onPress = { [weak self] in self?.startPrefetch() }
        monitor.onCancel = { [weak self] in self?.prefetch = nil }
        monitor.onHoldAborted = { [weak self] in
            self?.openToken = UUID() // a wheel still being looked up won't open
            self?.wheel.close()
        }
        wheel.triggerIsDown = hold ? { [weak self] in self.map { !$0.monitor.keyIsCertainlyUp() } ?? false } : nil
        monitor.onHoldStart = hold ? { [weak self] in self?.openWheelAtCursor(trigger: .hold) } : nil
        monitor.onHoldEnd = hold ? { [weak self] in self?.wheel.commit() } : nil
        monitor.onTap = hold ? nil : { [weak self] in
            guard let self else { return }
            if self.wheel.isOpen { self.wheel.close() } else { self.openWheelAtCursor(trigger: .click) }
        }
        monitor.start()
    }

    // MARK: - Opening

    private func startPrefetch() {
        let point = FinderHitTester.currentAXPoint()
        let useSelection = settings.useFinderSelection
        // Hold triggers only act on what's under the pointer: falling back to the
        // selection would pop the wheel up during an ordinary slow fn chord.
        let finderInFront = !settings.trigger.isHold
            && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == FinderHitTester.finderBundleID
        prefetchPoint = NSEvent.mouseLocation
        prefetch = Task.detached(priority: .userInitiated) {
            FinderHitTester.currentTarget(at: point, useSelection: useSelection, frontmostIsFinder: finderInFront)
        }
    }

    func openWheelAtCursor(trigger: OpenTrigger) {
        guard AXIsProcessTrusted() else {
            HUD.shared.failure("File Wheel needs Accessibility access",
                               detail: "Open Toolbelt Settings → Permissions and allow it.")
            return
        }
        let started = Date()
        let mouse = NSEvent.mouseLocation
        // Reuse the hit test begun at key-down unless the pointer has moved since.
        if prefetch == nil || hypot(mouse.x - prefetchPoint.x, mouse.y - prefetchPoint.y) > 6 { startPrefetch() }
        guard let lookup = prefetch else { return }
        prefetch = nil
        let token = UUID()
        openToken = token
        Task { @MainActor [weak self] in
            let target = await lookup.value
            guard let self, self.openToken == token else { return }
            // The key was let go while we were still looking: don't open a
            // hold-mode wheel nobody is holding.
            if trigger == .hold, !self.monitor.isHolding { return }
            guard let target else {
                self.lastHitResult = "no Finder file under pointer"
                if self.settings.rightClickElsewhere {
                    // Not over a file: act as a right-click, so fn opens any app's context menu.
                    Self.rightClick(at: mouse)
                    Log.wheel.notice("no file under pointer: right-clicked")
                    return
                }
                if trigger == .click {
                    HUD.shared.failure("No file under the pointer", detail: "Point at a file in Finder or on the Desktop.")
                }
                Log.wheel.notice("no Finder file under pointer")
                return
            }
            self.lastHitResult = target.urls.map(\.lastPathComponent).joined(separator: ", ")
            self.openWheel(for: target.urls, trigger: trigger, at: mouse)
            self.lastOpenLatencyMs = Int(Date().timeIntervalSince(started) * 1000)
            Log.wheel.notice("wheel opened \(self.lastOpenLatencyMs ?? 0, privacy: .public) ms after hold")
        }
    }

    func openWheel(for urls: [URL], trigger: OpenTrigger, at point: CGPoint? = nil) {
        // A first-time access panel outlives the fn hold, so open in click mode after one.
        var trigger = trigger
        if !urls.allSatisfy(FolderAccess.shared.covers) { trigger = .click }
        guard FolderAccess.shared.ensureAccess(to: urls, reason: FileWheelModule.accessReason) else {
            HUD.shared.failure("Toolbelt can't use that folder yet",
                               detail: "Allow access to it (or your home folder) to use the File Wheel there.")
            return
        }
        let urls = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        let actions = ActionRegistry.actions(for: urls, hidden: settings.hiddenActions)
        Log.wheel.info("open wheel for \(urls.count) file(s), \(actions.count) slices")
        wheel.open(urls: urls, actions: actions, at: point ?? NSEvent.mouseLocation, mode: trigger == .hold ? .hold : .click)
    }

    /// Posts a right-click (down and up) at a point in AppKit screen coordinates.
    /// The pointer hasn't moved since the key went down, so this is where the user is pointing.
    static func rightClick(at point: CGPoint) {
        // CoreGraphics measures from the top of the main screen, AppKit from the bottom.
        let height = NSScreen.screens.first?.frame.height ?? 0
        let location = CGPoint(x: point.x, y: height - point.y)
        let source = CGEventSource(stateID: .combinedSessionState)
        for type in [CGEventType.rightMouseDown, .rightMouseUp] {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: location, mouseButton: .right) else { continue }
            // fn is still physically down; don't let it ride along as a modifier.
            event.flags = []
            event.post(tap: .cghidEventTap)
        }
    }

    /// Debug: freeze the open wheel on a slice so it can be snapshotted.
    func debugHighlight(top: Int?, child: Int?) {
        wheel.debugFreeze(top: top, child: child)
    }

    /// Debug: act as if the highlighted slice was clicked.
    func debugPick() {
        wheel.pickFocused()
    }

    /// For testing without a Finder hover: pick files and open the wheel mid-screen.
    static let accessReason = "The File Wheel converts and edits files in place, so Toolbelt needs access to the folder they're in. Choose your home folder to use the wheel anywhere inside it."

    func pickFilesAndOpen() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let frame = NSScreen.main?.frame ?? .zero
        openWheel(for: panel.urls, trigger: .click, at: CGPoint(x: frame.midX, y: frame.midY))
    }

    // MARK: - Menu & settings

    func menuItems() -> [NSMenuItem] {
        let info = NSMenuItem(title: "File Wheel: \(settings.trigger.title) over a file", action: nil, keyEquivalent: "")
        info.isEnabled = false
        let pick = NSMenuItem(title: "Open File Wheel for Files…", action: #selector(MenuTarget.pick), keyEquivalent: "")
        pick.target = menuTarget
        var items = [info, pick]
        if !ActionRunner.lastChanges.isEmpty {
            let undo = NSMenuItem(title: "Undo \(ActionRunner.lastChangeTitle)", action: #selector(MenuTarget.undo), keyEquivalent: "")
            undo.target = menuTarget
            items.append(undo)
        }
        if !monitor.isListening, settings.trigger != .shortcut {
            let warn = NSMenuItem(title: "⚠︎ fn isn't being watched: check Permissions", action: #selector(MenuTarget.permissions), keyEquivalent: "")
            warn.target = menuTarget
            items.append(warn)
        }
        return items
    }

    private lazy var menuTarget = MenuTarget(pick: { [weak self] in self?.pickFilesAndOpen() })

    final class MenuTarget: NSObject {
        let pickAction: () -> Void
        init(pick: @escaping () -> Void) { self.pickAction = pick }
        @objc func pick() { pickAction() }
        @MainActor @objc func undo() { ActionRunner.undoLast() }
        @objc func permissions() {
            NSWorkspace.shared.open(URL(string: "toolbelt://settings?pane=permissions")!)
        }
    }

    /// A snapshot of everything that decides whether the wheel can work, for
    /// `toolbelt://diagnostics?out=…` and bug reports.
    func diagnostics() -> [String: Any] {
        [
            "accessibility": AXIsProcessTrusted(),
            "inputMonitoring": CGPreflightListenEventAccess(),
            "trigger": settings.trigger.rawValue,
            "holdDelayMs": Int(settings.holdDelay * 1000),
            "keyTapListening": monitor.isListening,
            "keyTapRecoveries": monitor.recoveries,
            "lastHitResult": lastHitResult,
            "lastOpenLatencyMs": lastOpenLatencyMs as Any? ?? NSNull(),
            "editInPlace": settings.editInPlace,
            "ffmpeg": FFmpegBridge.isAvailable,
            "frontmostApp": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-",
            "secureInput": IsSecureEventInputEnabled(),
            "globeKeyAction": GlobeKey.currentAction ?? "Do Nothing",
        ]
    }

    func settingsView() -> AnyView {
        AnyView(FileWheelSettingsView(settings: settings, permissions: .shared, openTest: { [weak self] in
            self?.pickFilesAndOpen()
        }))
    }

    // MARK: - Hover inspector (debug)

    private func setInspector(_ on: Bool) {
        if on, inspector == nil {
            inspector = HoverInspector()
            inspector?.start()
        } else if !on {
            inspector?.stop()
            inspector = nil
        }
    }
}

/// Debug overlay: a label that follows the pointer showing the detected file.
@MainActor
final class HoverInspector {
    private var timer: Timer?
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 22), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = NSColor.black.withAlphaComponent(0.75)
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        label.textColor = .white
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.lineBreakMode = .byTruncatingMiddle
        label.frame = NSRect(x: 6, y: 3, width: 408, height: 16)
        panel.contentView?.addSubview(label)
    }

    func start() {
        panel.orderFrontRegardless()
        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        panel.orderOut(nil)
    }

    private func tick() {
        let m = NSEvent.mouseLocation
        panel.setFrameOrigin(NSPoint(x: m.x + 18, y: m.y - 34))
        let path = FinderHitTester.fileUnderPointer()?.path ?? "—"
        label.stringValue = path
        Log.hit.debug("inspector: \(path, privacy: .public)")
    }
}

struct FileWheelSettingsView: View {
    @ObservedObject var settings: FileWheelSettings
    @ObservedObject var permissions: Permissions
    var openTest: () -> Void

    var body: some View {
        Form {
            if !permissions.accessibility || !permissions.inputMonitoring {
                Section {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("The wheel needs Accessibility and Input Monitoring permission.")
                        Spacer()
                        if !permissions.accessibility {
                            Button("Allow Accessibility…") { permissions.requestAccessibility() }
                        } else {
                            Button("Allow Input Monitoring…") { permissions.requestInputMonitoring() }
                        }
                    }
                }
            }

            Section("Trigger") {
                Picker("Open the wheel with", selection: $settings.trigger) {
                    ForEach(WheelTrigger.allCases) { Text($0.title).tag($0) }
                }
                Text(settings.trigger.explanation).font(.caption).foregroundStyle(.secondary)
                LabeledContent("Keyboard shortcut") { ShortcutField(id: "filewheel.open") }
                if settings.trigger == .holdFn || settings.trigger == .tapFn, let globe = GlobeKey.currentAction {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "globe").foregroundStyle(.orange)
                        Text("Your 🌐/fn key is also set to “\(globe)”, which can fire alongside the wheel. Set “Press 🌐 key to” to Do Nothing in Keyboard settings, or use right ⌥.")
                            .font(.caption)
                        Button("Open") { GlobeKey.openKeyboardSettings() }.controlSize(.small)
                    }
                }
                if settings.trigger.isHold {
                    LabeledContent("Hold for") {
                        HStack {
                            Slider(value: $settings.holdDelay, in: 0.1...0.8, step: 0.05).frame(width: 180)
                            Text("\(Int(settings.holdDelay * 1000)) ms").monospacedDigit().frame(width: 56, alignment: .trailing)
                        }
                    }
                }
                Toggle("Dim the screen behind the wheel", isOn: $settings.dimScreen)
                Toggle("Act on the whole Finder selection when the hovered file is selected", isOn: $settings.useFinderSelection)
                Toggle(isOn: $settings.rightClickElsewhere) {
                    VStack(alignment: .leading) {
                        Text("Right-click when not over a file")
                        Text("Hold the trigger anywhere else, in any app, to open that spot's right-click menu.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Toggle("Edit files in place", isOn: $settings.editInPlace)
                Toggle("Remove the original after converting to another format", isOn: $settings.removeOriginalsAfterConvert)
            } header: {
                Text("Results")
            } footer: {
                Text("Strip, shrink, resize, rotate and metadata edits change the file itself; turn this off to save a copy like “photo (small).jpg” instead. Conversions always make a new file. Either way the toast has an Undo button, and Toolbelt keeps a private backup for a day.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Slices") {
                ForEach(ActionRegistry.catalogue, id: \.id) { item in
                    Toggle(item.title, isOn: Binding(
                        get: { !settings.hiddenActions.contains(item.id) },
                        set: { on in
                            if on { settings.hiddenActions.remove(item.id) } else { settings.hiddenActions.insert(item.id) }
                        }))
                }
            }

            Section("Extras") {
                #if !APP_STORE
                LabeledContent("ffmpeg") {
                    if FFmpegBridge.isAvailable {
                        Label("Found — WebM, MKV, MP3 and size-targeted video enabled", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green).font(.caption)
                    } else {
                        Text("Not found. Install with `brew install ffmpeg` for WebM/MKV/MP3 and shrink-to-size video.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                #endif
                Toggle("Show hover inspector (debug: shows the detected file next to the pointer)", isOn: $settings.showInspector)
                Button("Open the wheel for chosen files…", action: openTest)
            }
        }
        .formStyle(.grouped)
    }
}
