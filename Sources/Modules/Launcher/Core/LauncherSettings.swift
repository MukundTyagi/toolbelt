import AppKit
import Carbon.HIToolbox

/// The launcher's preferences, persisted in UserDefaults.
@MainActor
final class LauncherSettings: ObservableObject {
    private let d = UserDefaults.standard

    @Published var hotkeyKeyCode: UInt32 { didSet { d.set(Int(hotkeyKeyCode), forKey: "launcher.hotkey.code") } }
    @Published var hotkeyModifiers: UInt { didSet { d.set(Int(hotkeyModifiers), forKey: "launcher.hotkey.mods") } }
    @Published var hotkeyDisplay: String { didSet { d.set(hotkeyDisplay, forKey: "launcher.hotkey.display") } }
    @Published var compactMode: Bool { didSet { d.set(compactMode, forKey: "launcher.compact") } }
    @Published var showWidgets: Bool { didSet { d.set(showWidgets, forKey: "launcher.widgets.show") } }
    @Published var filesInRoot: Bool { didSet { d.set(filesInRoot, forKey: "launcher.files.root") } }
    @Published var fileScopes: [String] { didSet { d.set(fileScopes, forKey: "launcher.files.scopes") } }
    /// Folders file search looks in. In the sandboxed build these are the
    /// folders the user has granted Toolbelt access to.
    var searchScopes: [String] {
        Sandbox.isActive ? FolderAccess.shared.folders.map(\.path) : fileScopes
    }
    @Published var respectIgnoreFiles: Bool { didSet { d.set(respectIgnoreFiles, forKey: "launcher.files.gitignore") } }
    /// Seconds after closing before the launcher goes back to an empty search.
    @Published var resetAfter: Double { didSet { d.set(resetAfter, forKey: "launcher.resetAfter") } }
    @Published var weatherCity: String { didSet { d.set(weatherCity, forKey: "launcher.weather.city") } }
    @Published var weatherUseLocation: Bool { didSet { d.set(weatherUseLocation, forKey: "launcher.weather.location") } }
    /// "auto", "c" or "f"
    @Published var temperatureUnit: String { didSet { d.set(temperatureUnit, forKey: "launcher.weather.unit") } }

    // Clipboard history
    @Published var clipboardEnabled: Bool { didSet { d.set(clipboardEnabled, forKey: "launcher.clip.enabled") } }
    /// Days to keep (0 = forever). Pinned entries are always kept.
    @Published var clipboardRetentionDays: Int { didSet { d.set(clipboardRetentionDays, forKey: "launcher.clip.days") } }
    @Published var clipboardIgnoredApps: [String] { didSet { d.set(clipboardIgnoredApps, forKey: "launcher.clip.ignored") } }
    @Published var clipboardOCR: Bool { didSet { d.set(clipboardOCR, forKey: "launcher.clip.ocr") } }

    // Snippets
    @Published var snippetsExpand: Bool { didSet { d.set(snippetsExpand, forKey: "launcher.snip.expand") } }
    @Published var snippetMode: String { didSet { d.set(snippetMode, forKey: "launcher.snip.mode") } }
    @Published var snippetWithinWords: Bool { didSet { d.set(snippetWithinWords, forKey: "launcher.snip.within") } }
    @Published var snippetExcludedApps: [String] { didSet { d.set(snippetExcludedApps, forKey: "launcher.snip.excluded") } }

    // Window management
    @Published var windowGap: Double { didSet { d.set(windowGap, forKey: "launcher.win.gap") } }
    @Published var windowCycle: Bool { didSet { d.set(windowCycle, forKey: "launcher.win.cycle") } }

    // Emoji
    @Published var emojiSkinTone: Int { didSet { d.set(emojiSkinTone, forKey: "launcher.emoji.tone") } }

    // Script commands
    @Published var scriptFolders: [String] { didSet { d.set(scriptFolders, forKey: "launcher.scripts.folders") } }

    // Keyboard
    /// "none", "command", "option", "control" or "shift".
    @Published var doubleTapModifier: String { didSet { d.set(doubleTapModifier, forKey: "launcher.doubletap") } }
    @Published var hyperKey: Bool { didSet { d.set(hyperKey, forKey: "launcher.hyper") } }
    @Published var hyperIncludesShift: Bool { didSet { d.set(hyperIncludesShift, forKey: "launcher.hyper.shift") } }
    /// What a quick press of the Hyper key does: "none", "escape" or "launcher".
    @Published var hyperQuickPress: String { didSet { d.set(hyperQuickPress, forKey: "launcher.hyper.quick") } }

    // AI
    /// "claude:<model id>" or "ollama:<model name>".
    @Published var aiModel: String { didSet { d.set(aiModel, forKey: "launcher.ai.model") } }
    @Published var aiQuickEffort: String { didSet { d.set(aiQuickEffort, forKey: "launcher.ai.quickEffort") } }
    @Published var aiChatEffort: String { didSet { d.set(aiChatEffort, forKey: "launcher.ai.chatEffort") } }
    @Published var ollamaURL: String { didSet { d.set(ollamaURL, forKey: "launcher.ai.ollamaURL") } }
    @Published var aiTabToAsk: Bool { didSet { d.set(aiTabToAsk, forKey: "launcher.ai.tab") } }

    // Dictation
    /// Key code of the right-hand modifier held to talk (61 ⌥, 54 ⌘, 62 ⌃), 0 = off.
    @Published var dictationHoldKey: Int { didSet { d.set(dictationHoldKey, forKey: "launcher.dictation.key") } }
    @Published var dictationLocale: String { didSet { d.set(dictationLocale, forKey: "launcher.dictation.locale") } }
    @Published var dictationCleanup: Bool { didSet { d.set(dictationCleanup, forKey: "launcher.dictation.cleanup") } }
    @Published var dictationVocabulary: String { didSet { d.set(dictationVocabulary, forKey: "launcher.dictation.vocab") } }
    // Translator
    @Published var translateTarget: String { didSet { d.set(translateTarget, forKey: "launcher.translate.target") } }

    init() {
        d.register(defaults: [
            "launcher.ai.model": "claude:claude-opus-5-5",
            "launcher.ai.quickEffort": "low",
            "launcher.ai.chatEffort": "medium",
            "launcher.ai.ollamaURL": "http://localhost:11434",
            "launcher.ai.tab": true,
            "launcher.dictation.key": 0,
            "launcher.dictation.cleanup": false,
            "launcher.hotkey.code": kVK_Space,
            // The sandboxed build can't tell whether Spotlight still holds ⌘Space,
            // so it starts on ⌥Space, which nothing claims by default.
            "launcher.hotkey.mods": Int(Self.defaultHotkeyModifiers.rawValue),
            "launcher.hotkey.display": Self.defaultHotkeyModifiers == .option ? "⌥Space" : "⌘Space",
            "launcher.compact": false,
            "launcher.widgets.show": true,
            "launcher.files.root": true,
            "launcher.files.scopes": [Sandbox.home],
            "launcher.files.gitignore": false,
            "launcher.resetAfter": 60.0,
            "launcher.weather.city": "",
            "launcher.weather.location": false,
            "launcher.weather.unit": "auto",
            "launcher.clip.enabled": true,
            "launcher.clip.days": 90,
            "launcher.clip.ignored": [String](),
            "launcher.clip.ocr": true,
            "launcher.snip.expand": true,
            "launcher.snip.mode": SnippetMatcher.Mode.delimiterKeep.rawValue,
            "launcher.snip.within": false,
            "launcher.snip.excluded": [String](),
            "launcher.win.gap": 0.0,
            "launcher.win.cycle": true,
            "launcher.emoji.tone": 0,
            "launcher.scripts.folders": [String](),
            "launcher.doubletap": "none",
            "launcher.hyper": false,
            "launcher.hyper.shift": false,
            "launcher.hyper.quick": "escape",
        ])
        aiModel = d.string(forKey: "launcher.ai.model") ?? "claude:claude-opus-5-5"
        aiQuickEffort = d.string(forKey: "launcher.ai.quickEffort") ?? "low"
        aiChatEffort = d.string(forKey: "launcher.ai.chatEffort") ?? "medium"
        ollamaURL = d.string(forKey: "launcher.ai.ollamaURL") ?? "http://localhost:11434"
        aiTabToAsk = d.bool(forKey: "launcher.ai.tab")
        dictationHoldKey = d.integer(forKey: "launcher.dictation.key")
        dictationLocale = d.string(forKey: "launcher.dictation.locale") ?? ""
        dictationCleanup = d.bool(forKey: "launcher.dictation.cleanup")
        dictationVocabulary = d.string(forKey: "launcher.dictation.vocab") ?? ""
        translateTarget = d.string(forKey: "launcher.translate.target") ?? ""
        hotkeyKeyCode = UInt32(d.integer(forKey: "launcher.hotkey.code"))
        hotkeyModifiers = UInt(d.integer(forKey: "launcher.hotkey.mods"))
        hotkeyDisplay = d.string(forKey: "launcher.hotkey.display") ?? "⌘Space"
        compactMode = d.bool(forKey: "launcher.compact")
        showWidgets = d.bool(forKey: "launcher.widgets.show")
        filesInRoot = d.bool(forKey: "launcher.files.root")
        fileScopes = d.stringArray(forKey: "launcher.files.scopes") ?? [Sandbox.home]
        respectIgnoreFiles = d.bool(forKey: "launcher.files.gitignore")
        resetAfter = d.double(forKey: "launcher.resetAfter")
        weatherCity = d.string(forKey: "launcher.weather.city") ?? ""
        weatherUseLocation = d.bool(forKey: "launcher.weather.location")
        temperatureUnit = d.string(forKey: "launcher.weather.unit") ?? "auto"
        clipboardEnabled = d.bool(forKey: "launcher.clip.enabled")
        clipboardRetentionDays = d.integer(forKey: "launcher.clip.days")
        clipboardIgnoredApps = d.stringArray(forKey: "launcher.clip.ignored") ?? []
        clipboardOCR = d.bool(forKey: "launcher.clip.ocr")
        snippetsExpand = d.bool(forKey: "launcher.snip.expand")
        snippetMode = d.string(forKey: "launcher.snip.mode") ?? SnippetMatcher.Mode.delimiterKeep.rawValue
        snippetWithinWords = d.bool(forKey: "launcher.snip.within")
        snippetExcludedApps = d.stringArray(forKey: "launcher.snip.excluded") ?? []
        windowGap = d.double(forKey: "launcher.win.gap")
        windowCycle = d.bool(forKey: "launcher.win.cycle")
        emojiSkinTone = d.integer(forKey: "launcher.emoji.tone")
        scriptFolders = d.stringArray(forKey: "launcher.scripts.folders") ?? []
        doubleTapModifier = d.string(forKey: "launcher.doubletap") ?? "none"
        #if APP_STORE
        hyperKey = false
        #else
        hyperKey = d.bool(forKey: "launcher.hyper")
        #endif
        hyperIncludesShift = d.bool(forKey: "launcher.hyper.shift")
        hyperQuickPress = d.string(forKey: "launcher.hyper.quick") ?? "escape"
    }

    var hotkeyFlags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: hotkeyModifiers) }

    var usesFahrenheit: Bool {
        switch temperatureUnit {
        case "f": return true
        case "c": return false
        default: return Locale.current.measurementSystem == .us
        }
    }

    /// ⌘Space normally; the store build can't check Spotlight's shortcut, so it starts on ⌥Space.
    nonisolated static var defaultHotkeyModifiers: NSEvent.ModifierFlags {
        #if APP_STORE
        .option
        #else
        .command
        #endif
    }

    /// Is Spotlight's own "Show Spotlight search" shortcut on and set to ⌘Space?
    static var spotlightOwnsCommandSpace: Bool {
        // Spotlight's settings live outside the sandbox: assume the user turned it off.
        if Sandbox.isActive { return false }
        guard let hotkeys = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys"),
              let entry = hotkeys["64"] as? [String: Any] else {
            return true   // never customised: on by default
        }
        let enabled = (entry["enabled"] as? Bool) ?? ((entry["enabled"] as? Int) == 1)
        guard enabled else { return false }
        let params = (entry["value"] as? [String: Any])?["parameters"] as? [Int] ?? []
        return params.count >= 3 && params[1] == kVK_Space && params[2] == 1_048_576
    }

    /// Launcher-style apps that commonly hold ⌘Space themselves.
    static var otherLaunchersRunning: [String] {
        let ids = ["com.raycast.macos": "Raycast", "com.runningwithcrayons.Alfred": "Alfred", "at.obdev.LaunchBar": "LaunchBar"]
        return NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier.flatMap { ids[$0] } }
    }

    /// Display text for a recorded shortcut.
    static func display(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags) -> String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        let special: [UInt16: String] = [49: "Space", 36: "↵", 48: "⇥", 51: "⌫", 53: "⎋", 123: "←", 124: "→", 125: "↓", 126: "↑",
                                         122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
                                         101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
                                         106: "F16", 64: "F17", 79: "F18", 80: "F19"]
        s += special[keyCode] ?? (characters ?? "?").uppercased()
        return s
    }
}

/// What the launcher asks the rest of Toolbelt to do.
@MainActor
struct LauncherHooks {
    var openSettings: (String?) -> Void = { _ in }
    var openFileWheel: ([URL]) -> Void = { _ in }
    var openFileWheelForFinderSelection: () -> Void = {}
    var undoLastFileChange: () -> Void = {}
}
