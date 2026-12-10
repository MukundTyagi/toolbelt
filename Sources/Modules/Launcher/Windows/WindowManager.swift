import AppKit
import ApplicationServices

/// Moves and resizes the frontmost app's focused window through Accessibility.
@MainActor
final class WindowManager {
    static let shared = WindowManager()

    /// Frames before Toolbelt first moved a window (for Restore), keyed by pid + window number.
    private var original: [String: CGRect] = [:]

    // MARK: - Coordinates

    /// Accessibility uses a top-left origin on the primary screen; AppKit uses bottom-left.
    static func axRect(_ appKit: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: appKit.minX, y: primaryHeight - appKit.maxY, width: appKit.width, height: appKit.height)
    }

    static func screens() -> [(screen: NSScreen, visible: CGRect)] {
        NSScreen.screens.map { ($0, axRect($0.visibleFrame)) }
    }

    // MARK: - AX helpers

    func focusedWindow() -> (AXUIElement, pid_t)? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success, let v = value {
            return ((v as! AXUIElement), app.processIdentifier)
        }
        if AXUIElementCopyAttributeValue(axApp, kAXMainWindowAttribute as CFString, &value) == .success, let v = value {
            return ((v as! AXUIElement), app.processIdentifier)
        }
        return nil
    }

    static func frame(of w: AXUIElement) -> CGRect? {
        var pos: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &size) == .success else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pos as! AXValue, .cgPoint, &p)
        AXValueGetValue(size as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    /// Size, then position, then size again: apps clamp sizes that don't fit at the old position.
    static func setFrame(_ w: AXUIElement, _ r: CGRect) {
        var p = r.origin, s = r.size
        let pv = AXValueCreate(.cgPoint, &p)!, sv = AXValueCreate(.cgSize, &s)!
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv)
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv)
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv)
    }

    private func key(_ w: AXUIElement, pid: pid_t) -> String {
        var num: CFTypeRef?
        AXUIElementCopyAttributeValue(w, "AXWindowNumber" as CFString, &num)
        return "\(pid)-\((num as? Int) ?? Int(CFHash(w)))"
    }

    // MARK: - Commands

    /// Returns an error message, or nil on success.
    @discardableResult
    func perform(_ cmd: WindowCommand, gap: CGFloat, cycle: Bool) -> String? {
        guard AXIsProcessTrusted() else { return "Toolbelt needs Accessibility access to move windows" }
        guard let (w, pid) = focusedWindow(), let current = Self.frame(of: w) else { return "No window to move" }
        let screens = Self.screens()
        guard !screens.isEmpty else { return "No display" }
        let center = CGPoint(x: current.midX, y: current.midY)
        let idx = screens.firstIndex { $0.visible.contains(center) }
            ?? screens.enumerated().max { a, b in a.element.visible.intersection(current).area < b.element.visible.intersection(current).area }?.offset ?? 0
        let screen = screens[idx].visible
        let k = key(w, pid: pid)

        switch cmd {
        case .restore:
            guard let o = original[k] else { return "Nothing to restore" }
            Self.setFrame(w, o)
            original[k] = nil
            return nil
        case .toggleFullscreen:
            var v: CFTypeRef?
            AXUIElementCopyAttributeValue(w, "AXFullScreen" as CFString, &v)
            let on = (v as? Bool) ?? false
            AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, (!on) as CFBoolean)
            return nil
        case .nextDisplay, .previousDisplay:
            guard screens.count > 1 else { return "Only one display" }
            let to = (idx + (cmd == .nextDisplay ? 1 : -1) + screens.count) % screens.count
            if original[k] == nil { original[k] = current }
            Self.setFrame(w, WindowGeometry.move(current, from: screen, to: screens[to].visible))
            return nil
        default:
            let effective = cycle ? WindowGeometry.cycled(cmd, screen: screen, window: current, gap: gap) : cmd
            guard let target = WindowGeometry.frame(for: effective, screen: screen, window: current, gap: gap) else { return nil }
            if original[k] == nil { original[k] = current }
            Self.setFrame(w, target)
            return nil
        }
    }

    // MARK: - Layouts

    struct SavedWindow: Codable, Equatable {
        var bundleID: String
        var appPath: String
        var frame: CGRect      // AX coordinates
    }

    struct Layout: Codable, Equatable, Identifiable {
        var id: String { name }
        var name: String
        var windows: [SavedWindow]
    }

    static var layouts: [Layout] {
        get {
            guard let d = UserDefaults.standard.data(forKey: "launcher.win.layouts") else { return [] }
            return (try? JSONDecoder().decode([Layout].self, from: d)) ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "launcher.win.layouts") }
    }

    /// The front window of each visible app, front to back, up to 8.
    func captureLayout(name: String) -> Layout {
        var seen = Set<pid_t>()
        var out: [SavedWindow] = []
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        for info in list {
            guard out.count < 8, (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, !seen.contains(pid),
                  let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
                  let bid = app.bundleIdentifier, bid != Bundle.main.bundleIdentifier, let url = app.bundleURL else { continue }
            let axApp = AXUIElementCreateApplication(pid)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXMainWindowAttribute as CFString, &value) == .success
                    || AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success,
                  let v = value, let f = Self.frame(of: v as! AXUIElement) else { continue }
            seen.insert(pid)
            out.append(SavedWindow(bundleID: bid, appPath: url.path, frame: f))
        }
        return Layout(name: name, windows: out)
    }

    /// Opens apps that aren't running, then places each one's main window.
    func apply(_ layout: Layout) {
        for (i, saved) in layout.windows.enumerated() {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: saved.bundleID).first {
                place(app.processIdentifier, saved.frame, attempts: 1)
                if i == 0 { app.activate() }
            } else {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = false
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: saved.appPath), configuration: cfg) { app, _ in
                    guard let pid = app?.processIdentifier else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.place(pid, saved.frame, attempts: 12) } }
                }
            }
        }
    }

    /// New apps take a moment to show a window: retry a few times.
    private func place(_ pid: pid_t, _ frame: CGRect, attempts: Int) {
        let axApp = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXMainWindowAttribute as CFString, &value) == .success
            || AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &value) == .success, let v = value {
            Self.setFrame(v as! AXUIElement, frame)
        } else if attempts > 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.place(pid, frame, attempts: attempts - 1) }
        }
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

// MARK: - Commands in the launcher

@MainActor
enum WindowCommandsProvider {
    static func items() -> [SearchItem] {
        var out = WindowCommand.allCases.map { cmd in
            SearchItem(id: "cmd:window-\(cmd.rawValue)", title: cmd.title, subtitle: "Window Management",
                       icon: .symbol(cmd.symbol, .cyan), kind: .command,
                       keywords: ["window", "resize", "move", "snap", "tile"] + cmd.title.lowercased().split(separator: " ").map(String.init),
                       actions: [LauncherAction("Run Command", symbol: "macwindow") { c in
                c.hide()
                let s = c.settings
                if let err = WindowManager.shared.perform(cmd, gap: CGFloat(s.windowGap), cycle: s.windowCycle) { HUD.shared.failure(err) }
            }])
        }
        out.append(SearchItem(id: "cmd:window-save-layout", title: "Save Window Layout", subtitle: "Window Management",
                              icon: .symbol("rectangle.3.group", .cyan), kind: .command, keywords: ["window", "layout", "workspace"],
                              actions: [LauncherAction("Save Layout…", symbol: "square.and.arrow.down") { c in
            c.push(LauncherPage(title: "Save Window Layout", placeholder: "Name this layout, e.g. Coding", icon: .symbol("rectangle.3.group", .cyan),
                                kind: .input(hint: "Saves where the front window of each open app is (up to 8).") { name in
                guard !name.isEmpty else { return "Give the layout a name" }
                let layout = WindowManager.shared.captureLayout(name: name)
                guard !layout.windows.isEmpty else { return "No windows to save" }
                var all = WindowManager.layouts.filter { $0.name != name }
                all.append(layout)
                WindowManager.layouts = all
                c.reloadContext()
                return "Saved “\(name)” with \(layout.windows.count) window\(layout.windows.count == 1 ? "" : "s")"
            }))
        }]))
        for layout in WindowManager.layouts {
            let apps = layout.windows.map { FileManager.default.displayName(atPath: $0.appPath).replacingOccurrences(of: ".app", with: "") }
            out.append(SearchItem(id: "cmd:window-layout-\(layout.name)", title: "Layout: \(layout.name)",
                                  subtitle: apps.joined(separator: ", "), icon: .symbol("rectangle.3.group.fill", .cyan), kind: .command,
                                  keywords: ["window", "layout", "workspace"],
                                  actions: [
                                    LauncherAction("Apply Layout", symbol: "rectangle.3.group") { c in c.hide(); WindowManager.shared.apply(layout) },
                                    LauncherAction("Update with Current Windows", symbol: "arrow.triangle.2.circlepath") { c in
                                        let fresh = WindowManager.shared.captureLayout(name: layout.name)
                                        WindowManager.layouts = WindowManager.layouts.map { $0.name == layout.name ? fresh : $0 }
                                        c.reloadContext()
                                        HUD.shared.success("Layout updated", detail: layout.name)
                                    },
                                    LauncherAction("Delete Layout", symbol: "trash", shortcut: .ctrlX, style: .destructive) { c in
                                        WindowManager.layouts = WindowManager.layouts.filter { $0.name != layout.name }
                                        c.reloadContext()
                                        HUD.shared.success("Layout deleted")
                                    },
                                  ]))
        }
        return out
    }
}
