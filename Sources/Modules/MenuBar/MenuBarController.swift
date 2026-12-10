import AppKit
import Combine

/// Owns the menu bar module's status items and the hide/show state machine.
///
/// Menu bar layout (left → right), once the user has ⌘-dragged icons into place:
///
///     [ ⋮ ] [always-hidden icons] [ | ] [hidden icons] [ ‹ ] [always-visible icons]
///      │                           │                    └ toggle (click to reveal/tuck)
///      │                           └ divider: icons left of it are tucked away
///      └ optional always-hidden divider: icons left of it only show on ⌥-click
///
/// Hiding works by stretching a divider's length far beyond the screen width,
/// which pushes every status item to its left off the menu bar.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    enum State: Equatable {
        case collapsed   // hidden + always-hidden sections tucked away
        case expanded    // hidden section shown
        case showAll     // both sections shown
    }

    private static let collapsedLength: CGFloat = 10_000
    private static let dividerLength: CGFloat = 14

    private let prefs: MenuBarPreferences
    private let appMenuItems: () -> [NSMenuItem]
    private let toggleItem: NSStatusItem
    private let dividerItem: NSStatusItem
    private let alwaysHiddenItem: NSStatusItem
    private var hotKey: HotKey?
    private var autoCollapseTimer: Timer?
    private var hoverTrackingArea: NSTrackingArea?
    private var cancellables = Set<AnyCancellable>()

    private(set) var state: State = .expanded {
        didSet { if oldValue != state { apply() } }
    }

    init(prefs: MenuBarPreferences, appMenuItems: @escaping () -> [NSMenuItem]) {
        self.prefs = prefs
        self.appMenuItems = appMenuItems
        Self.seedInitialPositions()

        let bar = NSStatusBar.system
        // New status items are inserted to the left of existing ones, so create
        // them right-to-left: toggle, then divider, then always-hidden divider.
        toggleItem = bar.statusItem(withLength: NSStatusItem.squareLength)
        toggleItem.autosaveName = "toolbelt.toggle"
        dividerItem = bar.statusItem(withLength: Self.dividerLength)
        dividerItem.autosaveName = "toolbelt.divider"
        alwaysHiddenItem = bar.statusItem(withLength: Self.dividerLength)
        alwaysHiddenItem.autosaveName = "toolbelt.alwaysHidden"

        super.init()

        configureButtons()
        bindPreferences()

        state = .expanded
        apply()
        // The status items' windows aren't laid out until the next run-loop
        // pass, so the divider-position safety check can't succeed yet.
        if prefs.collapseOnLaunch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.state = .collapsed
            }
        }
    }

    // MARK: - Public actions

    func toggle() {
        state = (state == .collapsed) ? .expanded : .collapsed
    }

    func showAll() {
        state = .showAll
    }

    func collapse() {
        state = .collapsed
    }

    /// Removes the status items; the controller is unusable afterwards.
    func teardown() {
        cancelAutoCollapse()
        cancellables.removeAll()
        hotKey = nil
        // Leave the divider at its normal width so macOS remembers sane positions.
        dividerItem.length = Self.dividerLength
        for item in [alwaysHiddenItem, dividerItem, toggleItem] {
            NSStatusBar.system.removeStatusItem(item)
        }
    }

    // MARK: - Setup

    /// On the very first launch put Tuck's items at the right end of the
    /// third-party area so the user only has to drag the icons they want hidden.
    private static func seedInitialPositions() {
        let d = UserDefaults.standard
        let seeds: [(String, Double)] = [("toolbelt.toggle", 0), ("toolbelt.divider", 1), ("toolbelt.alwaysHidden", 2)]
        for (name, pos) in seeds {
            let key = "NSStatusItem Preferred Position \(name)"
            if d.object(forKey: key) == nil { d.set(pos, forKey: key) }
        }
    }

    private func configureButtons() {
        if let button = toggleItem.button {
            button.target = self
            button.action = #selector(toggleClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "Toolbelt — click to show or hide icons\n⌥-click to show everything\nRight-click for options"
        }
        for item in [dividerItem, alwaysHiddenItem] {
            item.button?.target = self
            item.button?.action = #selector(dividerClicked(_:))
            item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
            item.button?.imagePosition = .imageOnly
        }
        dividerItem.button?.toolTip = "Divider — ⌘-drag icons to the left of this to hide them"
        alwaysHiddenItem.button?.toolTip = "Always-hidden divider — icons to the left of this only appear on ⌥-click"
    }

    private func bindPreferences() {
        prefs.$alwaysHiddenEnabled
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.apply() }
            .store(in: &cancellables)

        prefs.$hotKeyEnabled
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in self?.updateHotKey(enabled: enabled) }
            .store(in: &cancellables)

        prefs.$showOnHover
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled in self?.updateHoverTracking(enabled: enabled) }
            .store(in: &cancellables)

        Publishers.Merge(prefs.$autoCollapse.map { _ in () }, prefs.$autoCollapseDelay.map { _ in () })
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.scheduleAutoCollapse() }
            .store(in: &cancellables)
    }

    // MARK: - Applying state

    private func apply() {
        let alwaysHiddenOn = prefs.alwaysHiddenEnabled
        alwaysHiddenItem.isVisible = alwaysHiddenOn

        var effective = state
        // Never stretch a divider that's sitting to the right of the toggle:
        // that would shove the toggle itself off-screen and strand the user.
        if effective == .collapsed && !dividerIsLeftOfToggle() {
            effective = .expanded
            // Keep `state` truthful so the next click/shortcut acts as expected.
            // (This may re-enter apply() once via didSet; it then settles.)
            state = .expanded
        }

        switch effective {
        case .collapsed:
            dividerItem.length = Self.collapsedLength
            alwaysHiddenItem.length = Self.collapsedLength
        case .expanded:
            dividerItem.length = Self.dividerLength
            alwaysHiddenItem.length = alwaysHiddenOn ? Self.collapsedLength : Self.dividerLength
        case .showAll:
            dividerItem.length = Self.dividerLength
            alwaysHiddenItem.length = Self.dividerLength
        }

        // The always-hidden divider is only shown (as a dotted line) when its
        // section is revealed; in "expanded" it's stretched and pushes its icons
        // off-screen, so it never draws.
        dividerItem.button?.image = effective == .collapsed ? nil : MenuBarIcons.divider
        alwaysHiddenItem.button?.image = effective == .showAll ? MenuBarIcons.alwaysHiddenDivider : nil

        toggleItem.button?.image = effective == .collapsed ? MenuBarIcons.reveal : MenuBarIcons.tuck
        toggleItem.button?.setAccessibilityLabel(effective == .collapsed ? "Show hidden menu bar icons" : "Hide menu bar icons")

        if effective == .collapsed {
            cancelAutoCollapse()
        } else {
            scheduleAutoCollapse()
        }
    }

    private func dividerIsLeftOfToggle() -> Bool {
        guard let dividerX = dividerItem.button?.window?.frame.minX,
              let toggleX = toggleItem.button?.window?.frame.minX
        else { return true }
        return dividerX < toggleX
    }

    // MARK: - Clicks

    @objc private func toggleClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { toggle(); return }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showMenu(from: toggleItem)
        } else if event.modifierFlags.contains(.option) {
            state = (state == .showAll) ? .collapsed : .showAll
        } else {
            toggle()
        }
    }

    @objc private func dividerClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showMenu(from: sender === alwaysHiddenItem.button ? alwaysHiddenItem : dividerItem)
        } else {
            collapse()
        }
    }

    private func showMenu(from item: NSStatusItem) {
        let menu = NSMenu()
        menu.delegate = self

        let toggleTitle = state == .collapsed ? "Show Hidden Icons" : "Hide Icons"
        menu.addItem(withTitle: toggleTitle, action: #selector(menuToggle), keyEquivalent: "").target = self
        if prefs.alwaysHiddenEnabled {
            menu.addItem(withTitle: "Show All Icons", action: #selector(menuShowAll), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        for extra in appMenuItems() { menu.addItem(extra) }

        // Assign the menu just for this click so left-clicks keep calling our action.
        item.menu = menu
        item.button?.performClick(nil)
    }

    nonisolated func menuDidClose(_ menu: NSMenu) {
        MainActor.assumeIsolated { clearMenus() }
    }

    private func clearMenus() {
        toggleItem.menu = nil
        dividerItem.menu = nil
        alwaysHiddenItem.menu = nil
    }

    @objc private func menuToggle() { toggle() }
    @objc private func menuShowAll() { showAll() }

    // MARK: - Auto-collapse

    private func scheduleAutoCollapse() {
        cancelAutoCollapse()
        guard prefs.autoCollapse, state != .collapsed else { return }
        let delay = max(1, prefs.autoCollapseDelay)
        autoCollapseTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            // Don't yank icons away while the pointer is in the menu bar —
            // the user is probably about to click one of them.
            if Self.mouseIsInMenuBar() {
                self.scheduleAutoCollapse()
            } else {
                self.state = .collapsed
            }
        }
    }

    private func cancelAutoCollapse() {
        autoCollapseTimer?.invalidate()
        autoCollapseTimer = nil
    }

    private static func mouseIsInMenuBar() -> Bool {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) else { return false }
        let barHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness)
        return mouse.y >= screen.frame.maxY - barHeight - 1
    }

    // MARK: - Hover to reveal

    private func updateHoverTracking(enabled: Bool) {
        guard let button = toggleItem.button else { return }
        if let area = hoverTrackingArea {
            button.removeTrackingArea(area)
            hoverTrackingArea = nil
        }
        guard enabled else { return }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        button.addTrackingArea(area)
        hoverTrackingArea = area
    }

    @objc nonisolated func mouseEntered(with event: NSEvent) {
        MainActor.assumeIsolated { revealOnHover() }
    }

    private func revealOnHover() {
        if state == .collapsed { state = .expanded }
    }

    @objc nonisolated func mouseExited(with event: NSEvent) {}

    // MARK: - Hot key

    private func updateHotKey(enabled: Bool) {
        hotKey = nil
        guard enabled else { return }
        hotKey = HotKey(keyCode: HotKey.KeyCode.b, modifiers: [.command, .option]) { [weak self] in
            self?.toggle()
        }
    }
}

enum MenuBarIcons {
    static let reveal: NSImage = symbol("chevron.left.2", fallback: "chevron.left", description: "Show hidden icons")
    static let tuck: NSImage = symbol("chevron.right.2", fallback: "chevron.right", description: "Hide icons")

    static let divider: NSImage = line(dashed: false)
    static let alwaysHiddenDivider: NSImage = line(dashed: true)

    private static func symbol(_ name: String, fallback: String, description: String) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        let image = (NSImage(systemSymbolName: name, accessibilityDescription: description)
            ?? NSImage(systemSymbolName: fallback, accessibilityDescription: description)
            ?? NSImage())
            .withSymbolConfiguration(config) ?? NSImage()
        image.isTemplate = true
        return image
    }

    private static func line(dashed: Bool) -> NSImage {
        let size = NSSize(width: 4, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            if dashed {
                var y: CGFloat = 1
                while y < rect.height - 1 {
                    NSBezierPath(roundedRect: NSRect(x: 1.25, y: y, width: 1.5, height: 2), xRadius: 0.75, yRadius: 0.75).fill()
                    y += 3.5
                }
            } else {
                NSBezierPath(roundedRect: NSRect(x: 1.25, y: 1, width: 1.5, height: rect.height - 2), xRadius: 0.75, yRadius: 0.75).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
