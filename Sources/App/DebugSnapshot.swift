import AppKit

/// Renders Toolbelt's own visible windows to PNGs (no Screen Recording
/// permission needed, since they're our own views). Used for automated checks.
@MainActor
enum DebugSnapshot {
    static func writeVisibleWindows(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (i, window) in NSApp.windows.enumerated() where window.isVisible {
            guard let view = window.contentView, view.bounds.width > 1 else { continue }
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let name = "\(i)-\(String(describing: type(of: window)))-\(window.title.isEmpty ? "untitled" : window.title)"
                .replacingOccurrences(of: "/", with: "-")
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: dir.appendingPathComponent(name).appendingPathExtension("png"))
            }
        }
    }
}
