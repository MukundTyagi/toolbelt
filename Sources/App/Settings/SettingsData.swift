import AppKit
import UniformTypeIdentifiers

/// Export, import and reset of every Toolbelt setting kept in UserDefaults.
@MainActor
enum SettingsData {
    static let prefixes = ["module.", "wheel.", "launcher.", "menubar.", "findertools.", "awake.", "shortcut.", "features.",
                           "notes.", "focus.config"]
    /// About this Mac's state, not preferences: never exported, imported or reset.
    static let excluded = ["launcher.sync.", "launcher.hyper.applied", "launcher.ai.commandsSeeded", "menubar.importedFromTuck",
                           "shortcut.migrated", "findertools.lastDestination"]
    private static let marker = "toolbelt.settingsVersion"

    static func belongs(_ key: String) -> Bool {
        prefixes.contains { key.hasPrefix($0) } && !excluded.contains { key.hasPrefix($0) }
    }

    /// The settings the user has changed (defaults aren't stored, so aren't included).
    static func snapshot(_ defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier) -> [String: Any] {
        let saved = domain.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        var out = saved.filter { belongs($0.key) }
        out[marker] = 1
        out["toolbelt.exportedFrom"] = AppVersion.display
        return out
    }

    /// Replaces the current settings with `values`.
    static func apply(_ values: [String: Any], to defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier) {
        clear(defaults, domain: domain)
        for (key, value) in values where belongs(key) { defaults.set(value, forKey: key) }
        defaults.set(true, forKey: "shortcut.migrated")
    }

    static func clear(_ defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier) {
        let saved = domain.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        for key in saved.keys where belongs(key) { defaults.removeObject(forKey: key) }
        defaults.set(true, forKey: "shortcut.migrated")
    }

    static func decode(_ data: Data) throws -> [String: Any] {
        guard let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              dict[marker] != nil else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "This isn't a Toolbelt settings file."])
        }
        return dict
    }

    // MARK: - UI

    static func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Toolbelt Settings.plist"
        panel.allowedContentTypes = [.propertyList]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: snapshot(), format: .xml, options: 0)
            try data.write(to: url, options: .atomic)
            HUD.shared.success("Settings exported", detail: url.lastPathComponent)
        } catch {
            HUD.shared.failure("Couldn't export settings", detail: error.localizedDescription)
        }
    }

    static func importFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.propertyList]
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let values = try decode(Data(contentsOf: url))
            let alert = NSAlert()
            alert.messageText = "Replace your settings with “\(url.deletingPathExtension().lastPathComponent)”?"
            alert.informativeText = "Your current settings and shortcuts are replaced, then Toolbelt restarts. Snippets, notes and clipboard history aren't touched."
            alert.addButton(withTitle: "Import and Restart")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            apply(values)
            relaunch()
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    static func resetAll() {
        let alert = NSAlert()
        alert.messageText = "Reset all Toolbelt settings?"
        alert.informativeText = "Every setting and shortcut goes back to how it came, then Toolbelt restarts. Snippets, notes, clipboard history, quicklinks and macOS permissions are kept. Export your settings first if you might want them back."
        alert.addButton(withTitle: "Reset and Restart")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        clear()
        relaunch()
    }

    static func relaunch() {
        UserDefaults.standard.synchronize()
        LauncherModule.handingOver = true
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
