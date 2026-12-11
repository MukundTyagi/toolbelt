import SwiftUI

/// One place a search in Settings can take you.
struct SettingsHit: Identifiable, Hashable {
    let title: String
    let pane: SettingsPane
    var tab: LauncherSettingsTab? = nil
    var keywords: String = ""
    var id: String { "\(pane.rawValue)/\(tab?.rawValue ?? "")/\(title)" }

    var location: String {
        if let tab, tab != .general { return "\(pane.title) › \(tab.title)" }
        return pane.title
    }
}

enum SettingsIndex {
    static let entries: [SettingsHit] = {
        var out: [SettingsHit] = [
            SettingsHit(title: "Open at login", pane: .general, keywords: "launch startup start boot"),
            SettingsHit(title: "Turn modules on or off", pane: .general, keywords: "enable disable"),
            SettingsHit(title: "Export settings", pane: .general, keywords: "backup save file"),
            SettingsHit(title: "Import settings", pane: .general, keywords: "restore load file"),
            SettingsHit(title: "Reset all settings", pane: .general, keywords: "defaults factory"),
            SettingsHit(title: "Quit Toolbelt", pane: .general, keywords: "exit close"),
            SettingsHit(title: "Restore default shortcuts", pane: .shortcuts, keywords: "reset hotkeys keybinds"),
            SettingsHit(title: "Launcher item hotkeys", pane: .shortcuts, keywords: "app command quicklink keybind"),
            SettingsHit(title: "Double-tap a modifier key", pane: .shortcuts, keywords: "double tap command option"),
            SettingsHit(title: "Hold to dictate", pane: .shortcuts, keywords: "dictation voice speech key"),
            SettingsHit(title: "File Wheel trigger key", pane: .shortcuts, keywords: "fn globe right option hold tap"),
            SettingsHit(title: "Accessibility", pane: .permissions, keywords: "privacy permission allow"),
            SettingsHit(title: "Input Monitoring", pane: .permissions, keywords: "privacy permission keyboard fn"),
            SettingsHit(title: "Calendar access", pane: .permissions, keywords: "events schedule"),
            SettingsHit(title: "Location", pane: .permissions, keywords: "weather"),
            SettingsHit(title: "Version", pane: .about, keywords: "about update github privacy acknowledgements licence license"),
            // Menu Bar
            SettingsHit(title: "Hide icons when Toolbelt starts", pane: .menubar, keywords: "collapse launch"),
            SettingsHit(title: "Hide icons again automatically", pane: .menubar, keywords: "auto collapse delay"),
            SettingsHit(title: "Show icons on hover", pane: .menubar, keywords: "chevron reveal"),
            SettingsHit(title: "Always-hidden section", pane: .menubar, keywords: "divider dotted"),
            // File Wheel
            SettingsHit(title: "Wheel trigger", pane: .filewheel, keywords: "fn hold tap right option open"),
            SettingsHit(title: "Hold delay", pane: .filewheel, keywords: "milliseconds speed"),
            SettingsHit(title: "Dim the screen", pane: .filewheel, keywords: "darken background"),
            SettingsHit(title: "Right-click when not over a file", pane: .filewheel, keywords: "context menu fn"),
            SettingsHit(title: "Edit files in place", pane: .filewheel, keywords: "copy original undo"),
            SettingsHit(title: "Remove originals after converting", pane: .filewheel, keywords: "delete convert"),
            SettingsHit(title: "Wheel slices", pane: .filewheel, keywords: "actions convert shrink resize hide"),
            SettingsHit(title: "ffmpeg", pane: .filewheel, keywords: "webm mkv mp3 video"),
            // Finder Tools
            SettingsHit(title: "Keep Awake", pane: .awake, keywords: "amphetamine caffeine caffeinate sleep prevent insomnia"),
            SettingsHit(title: "Default session length", pane: .awake, keywords: "keep awake duration indefinitely"),
            SettingsHit(title: "Let the display sleep", pane: .awake, keywords: "keep awake screen off"),
            SettingsHit(title: "Keep Awake triggers", pane: .awake, keywords: "automatic app running power adapter wifi schedule display drive cpu"),
            SettingsHit(title: "End sessions on low battery", pane: .awake, keywords: "keep awake battery cutoff percent"),
            SettingsHit(title: "Drive Alive", pane: .awake, keywords: "external drive spin down sleep keep awake"),
            SettingsHit(title: "Keep me active", pane: .awake, keywords: "idle away status slack teams mouse jiggle nudge"),
            SettingsHit(title: "Keep Awake menu bar icon", pane: .awake, keywords: "cup coffee time left countdown"),
            SettingsHit(title: "Finder extension", pane: .findertools, keywords: "right click menu toolbar button"),
            SettingsHit(title: "Check copies", pane: .findertools, keywords: "verify checksum sha"),
            SettingsHit(title: "Terminal app", pane: .findertools, keywords: "iterm ghostty warp kitty"),
            SettingsHit(title: "New file name", pane: .findertools, keywords: "untitled"),
            // Launcher
            SettingsHit(title: "Launcher shortcut", pane: .launcher, tab: .general, keywords: "hotkey command space spotlight"),
            SettingsHit(title: "Files in search", pane: .launcher, tab: .general, keywords: "folders scope gitignore"),
            SettingsHit(title: "Compact mode", pane: .launcher, tab: .general, keywords: "small search bar"),
            SettingsHit(title: "Clear search after closing", pane: .launcher, tab: .general, keywords: "reset query"),
            SettingsHit(title: "Hyper key", pane: .launcher, tab: .general, keywords: "caps lock remap"),
            SettingsHit(title: "Clipboard history", pane: .launcher, tab: .clipboard, keywords: "copy paste pasteboard retention"),
            SettingsHit(title: "Ignore apps in clipboard history", pane: .launcher, tab: .clipboard, keywords: "privacy password"),
            SettingsHit(title: "Clear clipboard history", pane: .launcher, tab: .clipboard, keywords: "delete"),
            SettingsHit(title: "Snippet expansion", pane: .launcher, tab: .snippets, keywords: "text replacement keyword abbreviation"),
            SettingsHit(title: "Import snippets", pane: .launcher, tab: .snippets, keywords: "text replacements"),
            SettingsHit(title: "Widgets", pane: .launcher, tab: .widgets, keywords: "weather calendar music"),
            SettingsHit(title: "Weather city", pane: .launcher, tab: .widgets, keywords: "temperature celsius fahrenheit location"),
            SettingsHit(title: "AI model", pane: .launcher, tab: .ai, keywords: "claude ollama api key"),
            SettingsHit(title: "Dictation language", pane: .launcher, tab: .ai, keywords: "speech voice vocabulary"),
            SettingsHit(title: "Window gap", pane: .launcher, tab: .windows, keywords: "tiling halves cycle snap"),
            SettingsHit(title: "Script folders", pane: .launcher, tab: .scripts, keywords: "raycast commands"),
            SettingsHit(title: "iCloud sync", pane: .launcher, tab: .sync, keywords: "devices backup"),
            SettingsHit(title: "Reset search ranking", pane: .launcher, tab: .sync, keywords: "data calculator history"),
        ]
        out += Shortcuts.actions.map { SettingsHit(title: $0.title, pane: .shortcuts, keywords: "shortcut hotkey keybind \($0.group.title)") }
        out += LauncherFeature.allCases.map { SettingsHit(title: $0.title, pane: .features, keywords: "feature enable disable \($0.detail)") }
        return out
    }()

    static func search(_ query: String) -> [SettingsHit] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        let scored: [(SettingsHit, Int)] = entries.compactMap { hit in
            let title = hit.title.lowercased()
            let hay = "\(title) \(hit.keywords.lowercased()) \(hit.location.lowercased())"
            guard words.allSatisfy({ hay.contains($0) }) else { return nil }
            var score = 0
            if title.hasPrefix(words[0]) { score += 3 }
            if words.allSatisfy({ title.contains($0) }) { score += 2 }
            return (hit, score)
        }
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.title < $1.0.title }.map(\.0)
    }
}

struct SettingsSearchResults: View {
    let query: String
    let open: (SettingsHit) -> Void

    var body: some View {
        let hits = SettingsIndex.search(query)
        if hits.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            List {
                Section("Results") {
                    ForEach(hits) { hit in
                        Button { open(hit) } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(hit.title)
                                    Text(hit.location).font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: {
                                IconTile(symbol: hit.pane.symbol)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }
}
