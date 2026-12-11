import AppKit
import ApplicationServices

/// Finds the file under the pointer in Finder windows and on the Desktop,
/// using the Accessibility API.
///
/// Approach adapted from FinderHover by KoukeNeko (MIT licence,
/// https://github.com/KoukeNeko/FinderHover): ask AX for the element at the
/// pointer, check it belongs to Finder, then read AXURL / AXFilename / title
/// from it or its ancestors and resolve names against the window's folder.
/// Changes here: the folder comes from the window the item is actually in
/// (not the focused one) and is never guessed; list view's expanded folders
/// and column view's parent columns are followed; names shown without
/// extensions are matched; Finder's sidebar is ignored.
enum FinderHitTester {
    static let finderBundleID = "com.apple.finder"

    struct Target {
        var urls: [URL]
        /// The single file that was under the pointer (nil when we fell back to the selection).
        var hovered: URL?
    }

    /// What the wheel should act on right now. Call on the main thread; for
    /// the background version use `currentTarget(at:useSelection:frontmostIsFinder:)`.
    static func currentTarget(useSelection: Bool) -> Target? {
        currentTarget(at: currentAXPoint(), useSelection: useSelection,
                      frontmostIsFinder: NSWorkspace.shared.frontmostApplication?.bundleIdentifier == finderBundleID)
    }

    /// Thread-safe: only Accessibility, the file system and (serialised) Apple Events.
    static func currentTarget(at point: CGPoint, useSelection: Bool, frontmostIsFinder: Bool) -> Target? {
        let started = Date()
        defer { Log.hit.info("hit test took \(Int(Date().timeIntervalSince(started) * 1000), privacy: .public) ms") }
        if let hit = hit(atAXPoint: point) {
            // Only ask Finder for its selection when the hovered item is part of
            // it (or AX can't tell): Apple Events are the slow part.
            if useSelection, hit.selected != false {
                let selection = finderSelection()
                if selection.count > 1, selection.contains(where: { $0.standardizedFileURL == hit.url.standardizedFileURL }) {
                    return Target(urls: selection, hovered: hit.url)
                }
            }
            return Target(urls: [hit.url], hovered: hit.url)
        }
        // Pointer isn't on a file, but Finder is in front with something selected.
        if useSelection, frontmostIsFinder {
            let selection = finderSelection()
            if !selection.isEmpty { return Target(urls: selection, hovered: nil) }
        }
        return nil
    }

    // MARK: - Hit test

    /// The pointer in AX/Quartz coordinates (top-left of the primary screen). Main thread.
    static func currentAXPoint() -> CGPoint {
        let mouse = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height ?? NSScreen.main?.frame.height ?? 0
        return CGPoint(x: mouse.x, y: primaryHeight - mouse.y)
    }

    static func fileUnderPointer() -> URL? {
        hit(atAXPoint: currentAXPoint())?.url
    }

    struct Hit {
        var url: URL
        /// Whether Finder shows the item as selected; nil when AX doesn't say.
        var selected: Bool?
    }

    static func file(atAXPoint point: CGPoint) -> URL? {
        hit(atAXPoint: point)?.url
    }

    static func hit(atAXPoint point: CGPoint) -> Hit? {
        var selected: Bool?
        guard let url = resolveHit(atAXPoint: point, selected: &selected) else { return nil }
        return Hit(url: url, selected: selected)
    }

    private static func resolveHit(atAXPoint point: CGPoint, selected: inout Bool?) -> URL? {
        let system = AXUIElementCreateSystemWide()
        // One slow Finder must never stall the gesture: every AX call gives up quickly.
        AXUIElementSetMessagingTimeout(system, 0.25)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, let element = hit else {
            return nil
        }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == finderBundleID else { return nil }

        let role = string(element, kAXRoleAttribute) ?? ""
        Log.hit.debug("hit role=\(role, privacy: .public)")
        if ignoredRoles.contains(role) { return nil }

        // One walk up the tree: gather names until a container, note the list
        // row (if any), and find the window and what kind of view it is.
        var names: [String] = []
        var row: AXUIElement?
        var window: AXUIElement?
        var inBrowser = false
        var current: AXUIElement? = element
        var collecting = true
        for _ in 0..<20 {
            guard let el = current else { break }
            let r = string(el, kAXRoleAttribute) ?? ""
            if r == "AXWindow" { window = el; break }
            if r == "AXBrowser" { inBrowser = true }
            if r == "AXRow", row == nil { row = el }
            if r == "AXOutline" || r == "AXList" || r == "AXScrollArea",
               let d = string(el, kAXDescriptionAttribute)?.lowercased(), d.contains("sidebar") {
                return nil // Finder's sidebar: those are places, not files here.
            }
            if collecting {
                if containerRoles.contains(r) {
                    collecting = false
                } else {
                    if selected == nil, let flag = value(el, kAXSelectedAttribute) as? Bool { selected = flag }
                    if let url = url(el, kAXURLAttribute) ?? url(el, kAXFilenameAttribute), url.isFileURL, exists(url) {
                        return url
                    }
                    for attr in [kAXFilenameAttribute, kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
                        if let s = string(el, attr), !s.isEmpty, !names.contains(s) { names.append(s) }
                    }
                }
            }
            current = parent(el)
        }

        // List view: the row knows the real name (even when the pointer is over
        // the Size or Date column) and which expanded folders it sits inside.
        var subpath: [String] = []
        if let row {
            if selected == nil, let flag = value(row, kAXSelectedAttribute) as? Bool { selected = flag }
            // The Name cell's text field carries the file's own URL: exact, and
            // right for every column and inside expanded folders.
            if let url = rowURL(row) { return url }
            if let name = rowName(row) {
                names.removeAll { $0 == name }
                names.insert(name, at: 0)
            }
            var parentRow = elementValue(row, "AXDisclosedByRow")
            for _ in 0..<32 {
                guard let pr = parentRow else { break }
                guard let name = rowName(pr) else { return nil } // can't tell where it lives: don't guess
                subpath.insert(name, at: 0)
                parentRow = elementValue(pr, "AXDisclosedByRow")
            }
        }
        guard !names.isEmpty else { return nil }

        // Where the name may live. Only the folder Finder is showing: guessing
        // in other folders could pick a different file with the same name.
        var folders: [URL] = []
        if let window {
            guard let doc = url(window, kAXDocumentAttribute) else { return nil } // Recents, Search…: no folder to resolve in
            var base = doc
            for part in subpath { base.appendPathComponent(part, isDirectory: true) }
            folders.append(base)
            if inBrowser {
                // Column view also shows the folders above the current one.
                var dir = doc
                for _ in 0..<12 {
                    let up = dir.deletingLastPathComponent()
                    if up.path == dir.path { break }
                    folders.append(up)
                    dir = up
                }
            }
        } else {
            // No window: the Desktop.
            folders.append(Sandbox.homeURL.appendingPathComponent("Desktop", isDirectory: true))
        }

        for name in names {
            if name.hasPrefix("/"), exists(URL(fileURLWithPath: name)) { return URL(fileURLWithPath: name) }
            if name.hasPrefix("file://"), let u = URL(string: name), exists(u) { return u }
            for folder in folders {
                if let match = resolve(name, in: folder) { return match }
            }
        }
        return nil
    }

    private static let kAXFilenameAttribute = "AXFilename"

    private static let ignoredRoles: Set<String> = [
        "AXButton", "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXToolbarButton", "AXToolbar",
        "AXWindow", "AXDialog", "AXSheet", "AXScrollBar", "AXSplitter", "AXMenuBar", "AXMenuBarItem",
        "AXMenu", "AXMenuItem", "AXPopUpButton", "AXSearchField", "AXTabGroup", "AXRadioButton",
    ]

    private static let containerRoles: Set<String> = [
        "AXOutline", "AXList", "AXBrowser", "AXTable", "AXScrollArea", "AXWindow", "AXSplitGroup", "AXApplication", "AXRow",
    ]

    /// The file URL Finder attaches to a row (on the row or its Name cell).
    private static func rowURL(_ row: AXUIElement) -> URL? {
        var queue: [(AXUIElement, Int)] = [(row, 0)]
        while !queue.isEmpty {
            let (el, depth) = queue.removeFirst()
            if let url = url(el, kAXURLAttribute), url.isFileURL, exists(url) { return url }
            guard depth < 3, let kids = value(el, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            queue.append(contentsOf: kids.prefix(4).map { ($0, depth + 1) })
        }
        return nil
    }

    /// The name shown in a list-view row (its first text cell is the Name column).
    private static func rowName(_ row: AXUIElement) -> String? {
        var queue: [(AXUIElement, Int)] = [(row, 0)]
        while !queue.isEmpty {
            let (el, depth) = queue.removeFirst()
            let r = string(el, kAXRoleAttribute) ?? ""
            if depth > 0, r == "AXTextField" || r == "AXStaticText", let v = string(el, kAXValueAttribute), !v.isEmpty {
                return v
            }
            guard depth < 3, let kids = value(el, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            queue.append(contentsOf: kids.prefix(4).map { ($0, depth + 1) })
        }
        return nil
    }

    private static func elementValue(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        guard let v = value(el, attr), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// Exact name first; then a unique match ignoring a hidden extension.
    private static func resolve(_ name: String, in folder: URL) -> URL? {
        let exact = folder.appendingPathComponent(name)
        if exists(exact) { return exact }
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        let matches = items.filter { ($0 as NSString).deletingPathExtension == name }
        return matches.count == 1 ? folder.appendingPathComponent(matches[0]) : nil
    }

    /// Debug: the element at a point and its ancestors, with the attributes the resolver reads.
    static func describeTree(atAXPoint point: CGPoint) -> [String] {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success, var el = hit else { return ["no element"] }
        var lines: [String] = []
        for depth in 0..<14 {
            var names: [String] = []
            var attrNames: CFArray?
            AXUIElementCopyAttributeNames(el, &attrNames)
            for a in (attrNames as? [String]) ?? [] where ["AXRole", "AXSubrole", "AXTitle", "AXValue", "AXDescription", "AXFilename", "AXURL", "AXDocument", "AXSelected", "AXIdentifier", "AXDisclosedByRow", "AXDisclosureLevel"].contains(a) {
                var v: CFTypeRef?
                AXUIElementCopyAttributeValue(el, a as CFString, &v)
                let text = v.map { CFGetTypeID($0) == AXUIElementGetTypeID() ? "<element>" : String(describing: $0) } ?? "nil"
                names.append("\(a)=\(text.prefix(80))")
            }
            lines.append(String(repeating: "  ", count: depth) + names.joined(separator: " "))
            guard let p = elementValue(el, kAXParentAttribute) else { break }
            el = p
        }
        return lines
    }

    // MARK: - Finder selection (Apple Events)

    /// NSAppleScript isn't safe to run concurrently.
    private static let scriptLock = NSLock()

    static func finderSelection() -> [URL] {
        scriptLock.lock()
        defer { scriptLock.unlock() }
        let source = """
        tell application "Finder"
            set out to ""
            repeat with f in (selection as alias list)
                set out to out & POSIX path of f & linefeed
            end repeat
            return out
        end tell
        """
        var error: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue else {
            if let error { Log.hit.info("selection unavailable: \(error, privacy: .public)") }
            return []
        }
        return result.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }.filter(exists)
    }

    // MARK: - AX helpers

    private static func value(_ el: AXUIElement, _ attr: String) -> CFTypeRef? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref
    }

    private static func string(_ el: AXUIElement, _ attr: String) -> String? {
        value(el, attr) as? String
    }

    private static func url(_ el: AXUIElement, _ attr: String) -> URL? {
        guard let v = value(el, attr) else { return nil }
        if let u = v as? URL {
            // Finder hands out file reference URLs (file:///.file/id=…): turn them into paths.
            return (u as NSURL).filePathURL ?? u
        }
        if let s = v as? String {
            if s.hasPrefix("file://") { return URL(string: s) }
            if s.hasPrefix("/") { return URL(fileURLWithPath: s) }
        }
        return nil
    }

    private static func parent(_ el: AXUIElement) -> AXUIElement? {
        guard let v = value(el, kAXParentAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    private static func exists(_ url: URL) -> Bool {
        if FileManager.default.fileExists(atPath: url.path) { return true }
        // The sandbox hides files outside the granted folders, so trust what
        // Finder reports; the wheel asks for access before acting on it.
        return Sandbox.isActive
    }
}
