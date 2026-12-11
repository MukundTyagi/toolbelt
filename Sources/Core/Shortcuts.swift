import AppKit
import Carbon.HIToolbox
import Combine

/// A key plus modifiers, as used for a global shortcut.
struct KeyCombo: Equatable, Hashable, Sendable {
    var keyCode: UInt32
    var modifiers: NSEvent.ModifierFlags

    static let relevant: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    init(keyCode: UInt32, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(Self.relevant)
    }

    static func == (a: KeyCombo, b: KeyCombo) -> Bool { a.keyCode == b.keyCode && a.modifiers == b.modifiers }
    func hash(into h: inout Hasher) { h.combine(keyCode); h.combine(modifiers.rawValue) }

    /// "49:1048576", the form stored in UserDefaults.
    var storage: String { "\(keyCode):\(modifiers.rawValue)" }

    init?(storage: String) {
        let parts = storage.split(separator: ":")
        guard parts.count == 2, let k = UInt32(parts[0]), let m = UInt(parts[1]) else { return nil }
        self.init(keyCode: k, modifiers: NSEvent.ModifierFlags(rawValue: m))
    }

    /// One string per key, in macOS order: ⌃ ⌥ ⇧ ⌘ then the key.
    var keycaps: [String] { Self.symbols(for: modifiers) + [Self.keyName(keyCode)] }

    static func symbols(for modifiers: NSEvent.ModifierFlags) -> [String] {
        var caps: [String] = []
        if modifiers.contains(.control) { caps.append("⌃") }
        if modifiers.contains(.option) { caps.append("⌥") }
        if modifiers.contains(.shift) { caps.append("⇧") }
        if modifiers.contains(.command) { caps.append("⌘") }
        return caps
    }

    var display: String { keycaps.joined() }

    /// Function keys work on their own; everything else needs ⌃, ⌥ or ⌘.
    var isValidGlobal: Bool {
        Self.functionKeys.contains(keyCode) || !modifiers.subtracting(.shift).isEmpty
    }

    static let functionKeys: Set<UInt32> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80]

    private static let special: [UInt32: String] = [
        49: "Space", 36: "↩", 76: "⌤", 48: "⇥", 51: "⌫", 117: "⌦", 53: "⎋", 123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
        106: "F16", 64: "F17", 79: "F18", 80: "F19",
    ]

    /// The key's label on the current keyboard layout (so ⌃⌥Z shows Z on a German keyboard too).
    static func keyName(_ code: UInt32) -> String {
        if let s = special[code] { return s }
        if let s = layoutCharacter(code), !s.trimmingCharacters(in: .whitespaces).isEmpty { return s.uppercased() }
        return "Key \(code)"
    }

    private static func layoutCharacter(_ code: UInt32) -> String? {
        guard code <= UInt32(UInt16.max), let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length)
    }
}

/// Which part of Toolbelt a shortcut belongs to; matches the module ids.
enum ShortcutGroup: String, CaseIterable, Identifiable, Sendable {
    case general, launcher, filewheel, findertools, menubar, awake
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "Toolbelt"
        case .launcher: return "Launcher"
        case .filewheel: return "File Wheel"
        case .findertools: return "Finder Tools"
        case .menubar: return "Menu Bar"
        case .awake: return "Keep Awake"
        }
    }
}

/// Something a global shortcut can do.
struct ShortcutAction: Identifiable, Sendable {
    let id: String
    let title: String
    let group: ShortcutGroup
    let symbol: String
    let defaultCombo: KeyCombo?
}

/// Every global shortcut in Toolbelt: what it does, what it's set to, and
/// whether macOS let us have it. Modules `bind` a handler while they run.
@MainActor
final class Shortcuts: ObservableObject {
    static let shared = Shortcuts()

    enum Status: Equatable {
        /// No keys assigned.
        case unassigned
        /// Assigned, but the feature it belongs to is off.
        case inactive
        case ready
        /// macOS refused it: another app holds this combination.
        case taken
    }

    nonisolated static let actions: [ShortcutAction] = {
        func c(_ key: Int, _ mods: NSEvent.ModifierFlags) -> KeyCombo { KeyCombo(keyCode: UInt32(key), modifiers: mods) }
        return [
            ShortcutAction(id: "launcher.open", title: "Open Launcher", group: .launcher, symbol: "magnifyingglass",
                           defaultCombo: c(kVK_Space, LauncherSettings.defaultHotkeyModifiers)),
            ShortcutAction(id: "launcher.clipboard", title: "Clipboard History", group: .launcher, symbol: "doc.on.clipboard", defaultCombo: nil),
            ShortcutAction(id: "launcher.files", title: "Search Files", group: .launcher, symbol: "doc.text.magnifyingglass", defaultCombo: nil),
            ShortcutAction(id: "launcher.snippets", title: "Search Snippets", group: .launcher, symbol: "text.quote", defaultCombo: nil),
            ShortcutAction(id: "launcher.emoji", title: "Emoji & Symbols", group: .launcher, symbol: "face.smiling", defaultCombo: nil),
            ShortcutAction(id: "launcher.ai-chat", title: "AI Chat", group: .launcher, symbol: "bubble.left.and.bubble.right", defaultCombo: nil),
            ShortcutAction(id: "launcher.dictation", title: "Start or Stop Dictation", group: .launcher, symbol: "mic", defaultCombo: nil),
            ShortcutAction(id: "filewheel.open", title: "Open File Wheel at the Pointer", group: .filewheel, symbol: "circle.dashed",
                           defaultCombo: c(kVK_ANSI_W, [.control, .option])),
            ShortcutAction(id: "filewheel.selection", title: "File Wheel for Finder Selection", group: .filewheel, symbol: "filemenu.and.selection", defaultCombo: nil),
            ShortcutAction(id: "filewheel.undo", title: "Undo Last File Change", group: .filewheel, symbol: "arrow.uturn.backward", defaultCombo: nil),
            ShortcutAction(id: "findertools.copy-to", title: "Copy Finder Selection To…", group: .findertools, symbol: "doc.on.doc", defaultCombo: nil),
            ShortcutAction(id: "findertools.move-to", title: "Move Finder Selection To…", group: .findertools, symbol: "folder", defaultCombo: nil),
            ShortcutAction(id: "findertools.copy-path", title: "Copy Path of Finder Selection", group: .findertools, symbol: "link", defaultCombo: nil),
            ShortcutAction(id: "findertools.compress", title: "Compress Finder Selection", group: .findertools, symbol: "doc.zipper", defaultCombo: nil),
            ShortcutAction(id: "findertools.transfers", title: "Show Transfers", group: .findertools, symbol: "arrow.left.arrow.right", defaultCombo: nil),
            ShortcutAction(id: "menubar.toggle", title: "Show or Hide Menu Bar Icons", group: .menubar, symbol: "menubar.rectangle",
                           defaultCombo: c(kVK_ANSI_B, [.command, .option])),
            ShortcutAction(id: "awake.toggle", title: "Start or End Keep Awake", group: .awake, symbol: "cup.and.saucer", defaultCombo: nil),
            ShortcutAction(id: "general.settings", title: "Open Toolbelt Settings", group: .general, symbol: "gearshape", defaultCombo: nil),
        ]
    }()

    @Published private(set) var revision = 0

    private let defaults: UserDefaults
    private let domain: String?
    private var handlers: [String: () -> Void] = [:]
    private var hotKeys: [String: HotKey] = [:]
    private var refused: Set<String> = []
    /// Other shortcuts Toolbelt owns (launcher items), so conflicts can name them.
    var externalUses: @MainActor () -> [(title: String, combo: KeyCombo)] = { [] }
    /// True while a recorder is listening, so pressing a shortcut records it instead of running it.
    private(set) var isPaused = false

    init(defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier) {
        self.defaults = defaults
        self.domain = domain
        migrateOldSettings()
    }

    nonisolated static func action(_ id: String) -> ShortcutAction? { actions.first { $0.id == id } }

    private func key(_ id: String) -> String { "shortcut.\(id)" }

    func combo(_ id: String) -> KeyCombo? {
        if let s = defaults.string(forKey: key(id)) { return s == "none" ? nil : KeyCombo(storage: s) }
        return Self.action(id)?.defaultCombo
    }

    func display(_ id: String) -> String { combo(id)?.display ?? "None" }

    func isDefault(_ id: String) -> Bool { defaults.object(forKey: key(id)) == nil }

    /// Assigns keys (nil clears them). Returns the title of the action that
    /// lost them, if they were in use elsewhere in Toolbelt.
    @discardableResult
    func set(_ combo: KeyCombo?, for id: String) -> String? {
        var displaced: String?
        if let combo {
            for other in Self.actions where other.id != id && self.combo(other.id) == combo {
                defaults.set("none", forKey: key(other.id))
                reregister(other.id)
                displaced = other.title
            }
        }
        defaults.set(combo?.storage ?? "none", forKey: key(id))
        reregister(id)
        revision += 1
        return displaced
    }

    func reset(_ id: String) {
        defaults.removeObject(forKey: key(id))
        // The default may collide with something the user assigned since.
        if let combo = combo(id) {
            for other in Self.actions where other.id != id && !isDefault(other.id) && self.combo(other.id) == combo {
                defaults.set("none", forKey: key(id))
            }
        }
        reregister(id)
        revision += 1
    }

    func resetAll() {
        for action in Self.actions { defaults.removeObject(forKey: key(action.id)) }
        for action in Self.actions { reregister(action.id) }
        revision += 1
    }

    /// The Toolbelt action (or launcher item) already using these keys.
    func conflict(for combo: KeyCombo, excluding id: String?) -> String? {
        if let hit = Self.actions.first(where: { $0.id != id && self.combo($0.id) == combo }) { return hit.title }
        return externalUses().first { $0.combo == combo }?.title
    }

    // MARK: - Registration

    func bind(_ id: String, _ handler: @escaping @MainActor () -> Void) {
        handlers[id] = { MainActor.assumeIsolated { handler() } }
        reregister(id)
        revision += 1
    }

    func unbind(_ id: String) {
        handlers[id] = nil
        hotKeys[id] = nil
        refused.remove(id)
        revision += 1
    }

    func status(_ id: String) -> Status {
        guard combo(id) != nil else { return .unassigned }
        guard handlers[id] != nil else { return .inactive }
        return refused.contains(id) ? .taken : .ready
    }

    /// Re-registers everything, e.g. after the keyboard layout changes.
    func reregisterAll() {
        for id in handlers.keys { reregister(id) }
        revision += 1
    }

    /// Lets go of every shortcut while one is being recorded.
    func pause() {
        guard !isPaused else { return }
        isPaused = true
        hotKeys.removeAll()
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        reregisterAll()
    }

    private func reregister(_ id: String) {
        hotKeys[id] = nil   // unregisters the old combination
        refused.remove(id)
        guard !isPaused else { return }
        guard let handler = handlers[id], let combo = combo(id) else { return }
        if let hotKey = HotKey(keyCode: combo.keyCode, modifiers: combo.modifiers, handler: handler) {
            hotKeys[id] = hotKey
        } else {
            refused.insert(id)
        }
    }

    // MARK: - Old settings

    /// Before 0.2 the launcher kept its own hotkey and the menu bar shortcut
    /// was a fixed ⌥⌘B with an on/off switch.
    private func migrateOldSettings() {
        guard !defaults.bool(forKey: "shortcut.migrated") else { return }
        defaults.set(true, forKey: "shortcut.migrated")
        let saved = domain.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        if let code = saved["launcher.hotkey.code"] as? Int, let mods = saved["launcher.hotkey.mods"] as? Int {
            let combo = KeyCombo(keyCode: UInt32(code), modifiers: NSEvent.ModifierFlags(rawValue: UInt(mods)))
            if combo != Self.action("launcher.open")?.defaultCombo { defaults.set(combo.storage, forKey: key("launcher.open")) }
        }
        if let enabled = saved["menubar.hotKeyEnabled"] as? Bool, !enabled {
            defaults.set("none", forKey: key("menubar.toggle"))
        }
    }
}
