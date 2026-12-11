import Foundation
import Combine

/// Parts of the launcher that can be switched off on their own. Off features
/// drop out of search results; their data is kept.
enum LauncherFeature: String, CaseIterable, Identifiable {
    case calculator, ai, windows, quicklinks, scripts, notes, focus, translate, emoji, screenshots, dictation, system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .calculator: return "Calculator & Conversions"
        case .ai: return "AI"
        case .windows: return "Window Management"
        case .quicklinks: return "Quicklinks"
        case .scripts: return "Script Commands"
        case .notes: return "Notes"
        case .focus: return "Focus Sessions"
        case .translate: return "Translator"
        case .emoji: return "Emoji & Symbols"
        case .screenshots: return "Screenshot Search"
        case .dictation: return "Dictation"
        case .system: return "System Commands"
        }
    }

    var detail: String {
        switch self {
        case .calculator: return "Maths, units, currencies, time zones and dates as you type."
        case .ai: return "Ask AI, AI Chat and AI Commands."
        case .windows: return "Halves, thirds, maximize and moving windows between displays."
        case .quicklinks: return "Saved links and searches with arguments."
        case .scripts: return "Your scripts as launcher commands."
        case .notes: return "Quick notes and the daily note."
        case .focus: return "Timed focus sessions that block distracting apps."
        case .translate: return "Translation on this Mac."
        case .emoji: return "Searchable emoji and symbol picker."
        case .screenshots: return "Find screenshots by the text in them."
        case .dictation: return "Hold a key to talk; the text is typed for you."
        case .system: return "Lock, sleep, empty Trash, dark mode, volume and more."
        }
    }

    var symbol: String {
        switch self {
        case .calculator: return "function"
        case .ai: return "sparkles"
        case .windows: return "rectangle.split.2x1"
        case .quicklinks: return "link"
        case .scripts: return "terminal"
        case .notes: return "note.text"
        case .focus: return "timer"
        case .translate: return "character.bubble"
        case .emoji: return "face.smiling"
        case .screenshots: return "camera.viewfinder"
        case .dictation: return "mic"
        case .system: return "power"
        }
    }

    private static let commandOwners: [String: LauncherFeature] = {
        var map: [String: LauncherFeature] = [:]
        let groups: [LauncherFeature: [String]] = [
            .ai: ["ask-ai", "ai-chat", "new-ai-chat", "ai-commands", "ai-model"],
            .translate: ["translate"],
            .dictation: ["dictate"],
            .screenshots: ["search-screenshots"],
            .notes: ["notes", "create-note", "daily-note", "search-notes", "deleted-notes", "export-notes"],
            .focus: ["focus-complete", "focus-snooze", "focus-start", "focus-settings"],
            .calculator: ["calc-history"],
            .quicklinks: ["search-quicklinks", "create-quicklink"],
            .emoji: ["emoji"],
            .scripts: ["create-script", "script-folder", "reload-scripts"],
            .system: ["lock-screen", "sleep", "sleep-displays", "restart", "shut-down", "log-out", "empty-trash", "open-trash",
                      "toggle-dark-mode", "volume-up", "volume-down", "toggle-mute", "eject-all", "hide-all-apps",
                      "quit-all-apps", "toggle-wifi", "screen-saver"],
        ]
        for (feature, ids) in groups { for id in ids { map["cmd:" + id] = feature } }
        return map
    }()

    /// The feature a search item belongs to, if it can be switched off.
    static func owner(ofItem id: String) -> LauncherFeature? {
        if let f = commandOwners[id] { return f }
        if id.hasPrefix("cmd:window-") { return .windows }
        if id.hasPrefix("ai:") || id == "fallback:ai" { return .ai }
        if id.hasPrefix("ql:") { return .quicklinks }
        if id.hasPrefix("script:") { return .scripts }
        return nil
    }
}

/// The on/off state of `LauncherFeature`s.
final class FeatureFlags: ObservableObject {
    static let shared = FeatureFlags()

    private let defaults: UserDefaults
    private static let key = "features.off"

    @Published private(set) var off: Set<String>

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        off = Set(defaults.stringArray(forKey: Self.key) ?? [])
    }

    func isOn(_ feature: LauncherFeature) -> Bool { !off.contains(feature.rawValue) }

    func set(_ feature: LauncherFeature, on: Bool) {
        if on { off.remove(feature.rawValue) } else { off.insert(feature.rawValue) }
        defaults.set(Array(off).sorted(), forKey: Self.key)
    }

    /// Drops items whose feature is off.
    func allows(itemID id: String) -> Bool {
        guard let feature = LauncherFeature.owner(ofItem: id) else { return true }
        return isOn(feature)
    }
}
