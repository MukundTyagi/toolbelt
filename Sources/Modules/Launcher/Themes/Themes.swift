import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A colour set for the launcher and Toolbelt's windows.
struct LauncherTheme: Codable, Equatable, Identifiable {
    var id: String { name }
    var name: String
    /// Hex; empty = the system accent colour.
    var accent: String
    /// Hex tint laid over the glass; empty = none.
    var tint: String
    var tintOpacity: Double
    /// "system", "light" or "dark".
    var appearance: String

    var accentColor: Color { accent.isEmpty ? .accentColor : Color(nsColor: ColorParser.parse(accent) ?? .controlAccentColor) }
    var tintColor: Color? { tint.isEmpty ? nil : ColorParser.parse(tint).map { Color(nsColor: $0) } }
    var nsAppearance: NSAppearance? {
        switch appearance { case "light": return NSAppearance(named: .aqua); case "dark": return NSAppearance(named: .darkAqua); default: return nil }
    }

    static let builtIns: [LauncherTheme] = [
        LauncherTheme(name: "System", accent: "", tint: "", tintOpacity: 0, appearance: "system"),
        LauncherTheme(name: "Graphite", accent: "#8E8E93", tint: "#3A3A3C", tintOpacity: 0.10, appearance: "system"),
        LauncherTheme(name: "Ocean", accent: "#0A84FF", tint: "#0B3D91", tintOpacity: 0.10, appearance: "system"),
        LauncherTheme(name: "Forest", accent: "#30A46C", tint: "#1B4332", tintOpacity: 0.10, appearance: "system"),
        LauncherTheme(name: "Sunset", accent: "#FF7A45", tint: "#7A2E0E", tintOpacity: 0.09, appearance: "system"),
        LauncherTheme(name: "Rose", accent: "#E5487D", tint: "#6B1E3A", tintOpacity: 0.08, appearance: "system"),
        LauncherTheme(name: "Lavender", accent: "#8E6CF0", tint: "#3B2A73", tintOpacity: 0.09, appearance: "system"),
        LauncherTheme(name: "Midnight", accent: "#5E9BFF", tint: "#0A1024", tintOpacity: 0.22, appearance: "dark"),
        LauncherTheme(name: "Paper", accent: "#1F6FEB", tint: "#FFFFFF", tintOpacity: 0.25, appearance: "light"),
    ]
}

@MainActor
final class ThemeStore: ObservableObject {
    static let shared = ThemeStore()
    @Published private(set) var current: LauncherTheme
    @Published private(set) var custom: [LauncherTheme]
    private static let currentKey = "launcher.theme", customKey = "launcher.theme.custom"

    init() {
        let d = UserDefaults.standard
        custom = d.data(forKey: Self.customKey).flatMap { try? JSONDecoder().decode([LauncherTheme].self, from: $0) } ?? []
        current = d.data(forKey: Self.currentKey).flatMap { try? JSONDecoder().decode(LauncherTheme.self, from: $0) } ?? LauncherTheme.builtIns[0]
    }

    var all: [LauncherTheme] { LauncherTheme.builtIns + custom.filter { c in !LauncherTheme.builtIns.contains { $0.name == c.name } } }

    func apply(_ t: LauncherTheme) {
        current = t
        UserDefaults.standard.set(try? JSONEncoder().encode(t), forKey: Self.currentKey)
        NotificationCenter.default.post(name: .launcherThemeChanged, object: nil)
    }

    func add(_ t: LauncherTheme) {
        custom.removeAll { $0.name == t.name }
        custom.append(t)
        UserDefaults.standard.set(try? JSONEncoder().encode(custom), forKey: Self.customKey)
    }

    func remove(_ name: String) {
        custom.removeAll { $0.name == name }
        UserDefaults.standard.set(try? JSONEncoder().encode(custom), forKey: Self.customKey)
    }

    func importTheme() -> LauncherTheme? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return nil }
        guard let t = try? JSONDecoder().decode(LauncherTheme.self, from: data) else {
            HUD.shared.failure("That file isn't a Toolbelt theme", detail: url.lastPathComponent)
            return nil
        }
        add(t)
        apply(t)
        return t
    }

    func exportTheme(_ t: LauncherTheme) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(t.name).toolbelt-theme.json"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(t).write(to: url)
        HUD.shared.success("Theme exported", reveal: [url])
    }
}

extension Notification.Name {
    static let launcherThemeChanged = Notification.Name("toolbelt.themeChanged")
}

extension Theme {
    /// The current theme's accent (the system accent by default).
    @MainActor static var accent: Color { ThemeStore.shared.current.accentColor }
}

extension LauncherController {
    func openThemes() {
        push(LauncherPage(title: "Themes", placeholder: "Search themes…", icon: .symbol("paintpalette", .pink), kind: .list({ q in
            await MainActor.run {
                let store = ThemeStore.shared
                let items = store.all.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) }.map { t in
                    let isCustom = !LauncherTheme.builtIns.contains { $0.name == t.name }
                    var actions = [
                        LauncherAction("Use Theme", symbol: "checkmark") { c in store.apply(t); c.refreshPage(); c.showToast("\(t.name) theme") },
                        LauncherAction("Export Theme…", symbol: "square.and.arrow.up", shortcut: .cmd("e")) { c in c.hide(); store.exportTheme(t) },
                        LauncherAction("Import Theme…", symbol: "square.and.arrow.down", shortcut: .cmd("i")) { c in c.hide(); _ = store.importTheme() },
                    ]
                    if isCustom {
                        actions.append(LauncherAction("Remove Theme", symbol: "trash", shortcut: .ctrlX, style: .destructive) { c in
                            store.remove(t.name)
                            if store.current.name == t.name { store.apply(LauncherTheme.builtIns[0]) }
                            c.refreshPage()
                        })
                    }
                    let accent = t.accent.isEmpty ? NSColor.controlAccentColor : (ColorParser.parse(t.accent) ?? .controlAccentColor)
                    return SearchItem(id: "theme:" + t.name, title: t.name,
                                      subtitle: t.appearance == "system" ? "Follows light and dark mode" : (t.appearance == "dark" ? "Always dark" : "Always light"),
                                      icon: .symbol("circle.fill", Color(nsColor: accent)), kind: .info,
                                      accessory: store.current.name == t.name ? "Current" : (isCustom ? "Imported" : nil), actions: actions)
                }
                return [SearchSection(title: "Themes", items: items)]
            }
        })))
    }
}
