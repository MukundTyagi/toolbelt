import AppKit
import QuickLookThumbnailing
import SwiftUI

/// A borderless panel that can take key status without activating Toolbelt,
/// so Escape and clicks reach the wheel while Finder stays in front.
final class WheelPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Shows the radial menu at the pointer and turns pointer movement into a
/// highlighted slice. Hold mode: releasing the trigger picks. Click mode:
/// click a slice (a group slice expands its sub-ring), Esc or click outside cancels.
@MainActor
final class WheelController {
    enum Mode { case hold, click }

    private let model = WheelModel()
    private var panel: WheelPanel?
    private var dimPanel: NSPanel?
    private var trackTimer: Timer?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var center: CGPoint = .zero      // screen coords (Cocoa, y up)
    private var urls: [URL] = []
    private var mode: Mode = .hold
    private var openedAt = Date.distantPast
    private var settings: FileWheelSettings
    private var opened = false

    /// Hold mode only: reports whether the trigger key is really still down.
    /// Checked while tracking, so a release macOS never told us about still
    /// closes the wheel.
    var triggerIsDown: (() -> Bool)?

    var isOpen: Bool { opened && panel?.isVisible == true }

    init(settings: FileWheelSettings) {
        self.settings = settings
    }

    // MARK: - Open / close

    func open(urls: [URL], actions: [WheelAction], at point: CGPoint, mode: Mode) {
        guard !actions.isEmpty else { return }
        if isOpen { close(animated: false) }
        self.urls = urls
        self.mode = mode
        openedAt = Date()

        model.actions = actions
        model.highlighted = nil
        model.expanded = nil
        model.highlightedChild = nil
        model.holdMode = mode == .hold
        describe(urls)

        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) ?? NSScreen.main
                ?? NSScreen.screens.first else { return }
        // Keep the whole wheel (with sub-ring) on screen.
        let half = WheelGeometry.panelSize / 2
        let f = screen.frame
        center = CGPoint(x: min(max(point.x, f.minX + half), f.maxX - half),
                         y: min(max(point.y, f.minY + half), f.maxY - half))
        if center != point {
            // Without this the pointer freezes for a quarter second after the warp.
            CGEventSource(stateID: .combinedSessionState)?.localEventsSuppressionInterval = 0
            CGWarpMouseCursorPosition(CGPoint(x: center.x, y: (NSScreen.screens.first?.frame.height ?? f.height) - center.y))
            CGAssociateMouseAndMouseCursorPosition(1)
        }

        if settings.dimScreen {
            let dim = dimPanel ?? makeDimPanel()
            dimPanel = dim
            dim.setFrame(screen.frame, display: false)
            dim.orderFrontRegardless()
        }

        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(NSRect(x: center.x - half, y: center.y - half, width: half * 2, height: half * 2), display: false)
        panel.orderFrontRegardless()
        // Click mode needs keys (Esc, Return, 1–8). Hold mode leaves the keyboard
        // with the app in front, so a fn+key chord still reaches it.
        if mode == .click { panel.makeKey() }
        opened = true

        // Flip to visible on the next turn so SwiftUI animates from the closed state.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.opened else { return }
            self.model.visible = true
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        startTracking()
    }

    func close(animated: Bool = true) {
        stopTracking()
        opened = false
        model.visible = false
        let panels = [panel, dimPanel].compactMap { $0 }
        if animated {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                guard let self, !self.opened else { return }
                panels.forEach { $0.orderOut(nil) }
            }
        } else {
            panels.forEach { $0.orderOut(nil) }
        }
    }

    /// Hold mode: the trigger was released.
    func commit() {
        guard isOpen, mode == .hold else { return }
        if let action = model.focusedAction, action.run != nil {
            close()
            ActionRunner.run(action, on: urls)
            return
        }
        if let i = model.highlighted, model.actions.indices.contains(i), model.actions[i].hasChildren {
            // Let go on a group (Convert, Shrink…) without picking an option:
            // keep the wheel up with the options fanned out, to be clicked.
            mode = .click
            model.holdMode = false
            model.expanded = i
            panel?.makeKey()
            return
        }
        // Let go in the middle: cancel.
        close()
    }

    /// Builds the panels and renders once off-screen, so the first real open
    /// doesn't pay for window and SwiftUI setup.
    func prewarm() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if dimPanel == nil { dimPanel = makeDimPanel() }
        panel.alphaValue = 0
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        panel.orderFrontRegardless()
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    /// Debug: stop following the pointer and show a fixed highlight.
    func debugFreeze(top: Int?, child: Int?) {
        guard isOpen else { return }
        trackTimer?.invalidate()
        trackTimer = nil
        let hasKids = top.map { model.actions.indices.contains($0) && model.actions[$0].hasChildren } ?? false
        set(highlight: top, expanded: hasKids ? top : nil, child: child)
    }

    // MARK: - Panels

    private func makePanel() -> WheelPanel {
        let size = WheelGeometry.panelSize
        let panel = WheelPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: WheelView(model: model))
        return panel
    }

    private func makeDimPanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: DimView(model: model))
        return panel
    }

    // MARK: - Tracking

    private func startTracking() {
        stopTracking()
        trackTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 90, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }
        RunLoop.main.add(trackTimer!, forMode: .common)
        track()

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.handleLocal(event) }
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                if self.mode == .click { self.close() }
            }
        }
    }

    private func stopTracking() {
        trackTimer?.invalidate()
        trackTimer = nil
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        localMonitor = nil
        globalMonitor = nil
    }

    private func handleLocal(_ event: NSEvent) -> NSEvent? {
        guard isOpen else { return event }
        switch event.type {
        case .keyDown:
            switch event.keyCode {
            case 53: // Escape
                close()
            case 36, 76: // Return / Enter
                pickFocused()
            case 49: // Space: Quick Look-ish "open"
                close()
                NSWorkspace.shared.open(urls[0])
            default:
                // Number keys pick slices 1…8.
                if let c = event.charactersIgnoringModifiers, let n = Int(c), (1...model.actions.count).contains(n) {
                    model.highlighted = n - 1
                    if model.actions[n - 1].hasChildren {
                        model.expanded = n - 1
                    } else {
                        pickFocused()
                    }
                }
            }
            return nil
        case .leftMouseDown:
            if event.window === panel {
                // Clicks only count once the wheel has been up a moment (avoids
                // the click that may have opened it).
                if Date().timeIntervalSince(openedAt) > 0.15 { pickFocused() }
            } else {
                close()
            }
            return nil
        case .rightMouseDown:
            close()
            return nil
        default:
            return nil
        }
    }

    func pickFocused() {
        guard let i = model.highlighted, model.actions.indices.contains(i) else { close(); return }
        let action = model.focusedAction
        if let action, action.run != nil {
            close()
            ActionRunner.run(action, on: urls)
        } else if model.actions[i].hasChildren {
            model.expanded = i
        }
    }

    private func track() {
        if mode == .hold, let triggerIsDown, !triggerIsDown() {
            Log.wheel.notice("trigger found up while wheel open: committing")
            commit()
            return
        }
        let mouse = NSEvent.mouseLocation
        let dx = mouse.x - center.x, dy = mouse.y - center.y
        let dist = hypot(dx, dy)
        let angle = WheelGeometry.angle(dx: dx, dy: dy)
        let n = model.actions.count
        guard n > 0 else { return }

        // Inside the hub: nothing selected (release here = cancel).
        if dist < WheelGeometry.hubRadius - 8 {
            set(highlight: nil, expanded: mode == .click ? model.expanded : nil, child: nil)
            return
        }

        // Out in the sub-ring band with a group open: pick among its children.
        if let e = model.expanded, dist > WheelGeometry.ringOuter + 2 {
            let children = model.actions[e].children
            let angles = WheelGeometry.childAngles(parentAngle: WheelGeometry.centerAngle(index: e, count: n), count: children.count)
            let step = WheelGeometry.childStep(count: children.count)
            var best: (Int, Double)?
            for (j, a) in angles.enumerated() {
                let d = WheelGeometry.angularDistance(angle, a)
                if d <= step / 2 + 4, d < (best?.1 ?? .infinity) { best = (j, d) }
            }
            if let best {
                set(highlight: e, expanded: e, child: best.0)
                return
            }
            // Pointer wandered outside the fan: fall through to the top ring.
            if dist > WheelGeometry.subOuter + 60 {
                set(highlight: e, expanded: e, child: nil)
                return
            }
        }

        var i = WheelGeometry.index(forAngle: angle, count: n)
        // A little stickiness at slice borders so the highlight doesn't flicker.
        if let h = model.highlighted, h != i, model.actions.indices.contains(h),
           WheelGeometry.angularDistance(angle, WheelGeometry.centerAngle(index: h, count: n)) <= 360 / Double(n) / 2 + 4 {
            i = h
        }
        let expanded = model.actions[i].hasChildren ? i : (mode == .click && dist > WheelGeometry.ringOuter ? model.expanded : nil)
        set(highlight: i, expanded: expanded, child: nil)
    }

    private func set(highlight: Int?, expanded: Int?, child: Int?) {
        if model.highlighted != highlight || model.highlightedChild != child {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        if model.highlighted != highlight { model.highlighted = highlight }
        if model.expanded != expanded { model.expanded = expanded }
        if model.highlightedChild != child { model.highlightedChild = child }
    }

    // MARK: - Centre info

    private func describe(_ urls: [URL]) {
        let first = urls[0]
        let kind = FileKind.of(first)
        model.kindSymbol = kind.symbol
        let total = urls.reduce(0) { $0 + OutputNamer.fileSize($1) }
        let size = ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
        if urls.count == 1 {
            model.title = first.lastPathComponent
            model.subtitle = size
            if kind == .image {
                // Reading the header can be slow (iCloud, network shares): fill it in when ready.
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    guard let px = ImageEngine.pixelSize(first) else { return }
                    DispatchQueue.main.async {
                        guard let self, self.urls.first == first else { return }
                        self.model.subtitle = "\(size) · \(Int(px.width))×\(Int(px.height))"
                    }
                }
            }
        } else {
            model.title = "\(urls.count) files"
            model.subtitle = size
        }
        model.thumbnail = NSWorkspace.shared.icon(forFile: first.path)
        let request = QLThumbnailGenerator.Request(fileAt: first, size: CGSize(width: 108, height: 92),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            guard let image = rep?.nsImage else { return }
            DispatchQueue.main.async {
                guard let self, self.urls.first == first else { return }
                self.model.thumbnail = image
            }
        }
    }
}
