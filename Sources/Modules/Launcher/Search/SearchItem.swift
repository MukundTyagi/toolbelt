import AppKit
import SwiftUI

/// A keyboard shortcut shown in the action panel and matched while the launcher is key.
struct KeyShortcut: Equatable {
    enum Key: Equatable { case char(String), returnKey, delete, tab, up, down, left, right, space }
    var key: Key
    var modifiers: NSEvent.ModifierFlags

    static func cmd(_ c: String) -> KeyShortcut { KeyShortcut(key: .char(c), modifiers: .command) }
    static func cmdShift(_ c: String) -> KeyShortcut { KeyShortcut(key: .char(c), modifiers: [.command, .shift]) }
    static func cmdOpt(_ c: String) -> KeyShortcut { KeyShortcut(key: .char(c), modifiers: [.command, .option]) }
    static let cmdReturn = KeyShortcut(key: .returnKey, modifiers: .command)
    static let optReturn = KeyShortcut(key: .returnKey, modifiers: .option)
    static let shiftReturn = KeyShortcut(key: .returnKey, modifiers: .shift)
    static let ctrlX = KeyShortcut(key: .char("x"), modifiers: .control)
    static let cmdDelete = KeyShortcut(key: .delete, modifiers: .command)

    var display: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        switch key {
        case .char(let c): s += c.uppercased()
        case .returnKey: s += "↵"
        case .delete: s += "⌫"
        case .tab: s += "⇥"
        case .up: s += "↑"
        case .down: s += "↓"
        case .left: s += "←"
        case .right: s += "→"
        case .space: s += "Space"
        }
        return s
    }

    func matches(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard mods == modifiers else { return false }
        switch key {
        case .returnKey: return event.keyCode == 36 || event.keyCode == 76
        case .delete: return event.keyCode == 51
        case .tab: return event.keyCode == 48
        case .up: return event.keyCode == 126
        case .down: return event.keyCode == 125
        case .left: return event.keyCode == 123
        case .right: return event.keyCode == 124
        case .space: return event.keyCode == 49
        case .char(let c): return event.charactersIgnoringModifiers?.lowercased() == c.lowercased()
        }
    }
}

/// Something the user can do with an item (the first is the primary action, ↵;
/// the second runs on ⌘↵).
struct LauncherAction: Identifiable {
    enum Style { case normal, destructive }
    let id: String
    var title: String
    var symbol: String
    var shortcut: KeyShortcut?
    var style: Style = .normal
    let run: @MainActor (LauncherController) -> Void

    init(_ title: String, symbol: String, id: String? = nil, shortcut: KeyShortcut? = nil, style: Style = .normal,
         run: @escaping @MainActor (LauncherController) -> Void) {
        self.id = id ?? title
        self.title = title
        self.symbol = symbol
        self.shortcut = shortcut
        self.style = style
        self.run = run
    }
}

enum ItemIcon {
    case symbol(String, Color)
    case file(String)          // any path: app bundles, files and folders get their Finder icon
    case image(NSImage)
    case text(String)          // an emoji or a short glyph
}

/// One row in the launcher.
struct SearchItem: Identifiable {
    enum Kind: String { case app = "Application", command = "Command", file = "File", folder = "Folder",
                        calculator = "Calculator", fallback = "Fallback", event = "Event", info = "", widget = "Widget",
                        quicklink = "Quicklink", script = "Script", snippet = "Snippet", clip = "Clipboard", emoji = "Emoji" }

    /// Stable id: "app:<bundle id or path>", "cmd:<name>", "file:<path>". Used by
    /// favorites, aliases, hotkeys and frecency.
    let id: String
    var title: String
    var subtitle: String = ""
    var icon: ItemIcon
    var kind: Kind
    var accessory: String? = nil
    var keywords: [String] = []
    var actions: [LauncherAction]
    /// For calculator rows: rendered as a two-sided card.
    var calculation: (input: String, output: String, detail: String)? = nil
    /// Filled by the ranker: character positions of the title that matched.
    var matched: [Int] = []
    /// Items that can be favorited, aliased and given a hotkey.
    var isPinnable: Bool { [.app, .command, .file, .folder, .quicklink, .script].contains(kind) }
    var filePath: String? { id.hasPrefix("file:") ? String(id.dropFirst(5)) : (kind == .app ? appPath : nil) }
    var appPath: String? = nil
    /// Shown in the preview pane on pages with a preview layout.
    var preview: ItemPreview? = nil
}

/// The right-hand pane on clipboard, snippet and script pages.
struct ItemPreview {
    enum Body {
        case text(String, monospaced: Bool)
        case image(path: String)
        case file(String)
        case color(NSColor, String)
        case none
    }
    var body: Body
    var metadata: [(String, String)] = []
}

struct SearchSection: Identifiable {
    var id: String { title }
    var title: String
    var items: [SearchItem]
}
