import AppKit
import Combine
import Foundation

/// How the wheel is summoned. Hold-style triggers pick the highlighted slice
/// on release (GTA style); tap-style triggers leave the wheel open for a click.
enum WheelTrigger: String, CaseIterable, Identifiable {
    case holdFn, tapFn, holdRightOption, shortcut

    var id: String { rawValue }

    var title: String {
        switch self {
        case .holdFn: return "Hold fn"
        case .tapFn: return "Tap fn"
        case .holdRightOption: return "Hold right ⌥"
        case .shortcut: return "Keyboard shortcut only"
        }
    }

    var explanation: String {
        switch self {
        case .holdFn: return "Hold fn over a file, point at a slice, let go to pick it. A quick tap still does its normal job."
        case .tapFn: return "Tap fn over a file to open the wheel, then click a slice. Set “Press 🌐 key to” to Do Nothing first."
        case .holdRightOption: return "Hold the right Option key over a file, point, and let go to pick."
        case .shortcut: return "No key is watched. Open the wheel with its shortcut (Settings → Shortcuts), then click a slice."
        }
    }

    /// Whether releasing the key picks the highlighted slice.
    var isHold: Bool { self == .holdFn || self == .holdRightOption }
}

final class FileWheelSettings: ObservableObject {
    static let shared = FileWheelSettings()

    private let defaults = UserDefaults.standard

    private enum Key {
        static let trigger = "wheel.trigger"
        static let holdDelay = "wheel.holdDelay"
        static let dimScreen = "wheel.dimScreen"
        static let editInPlace = "wheel.editInPlace"
        static let removeOriginalsAfterConvert = "wheel.removeOriginalsAfterConvert"
        static let hiddenActions = "wheel.hiddenActions"
        static let showInspector = "wheel.showInspector"
        static let finderSelection = "wheel.useFinderSelection"
        static let rightClickElsewhere = "wheel.rightClickElsewhere"
    }

    @Published var trigger: WheelTrigger { didSet { defaults.set(trigger.rawValue, forKey: Key.trigger) } }
    /// Seconds fn must be held before the wheel appears.
    @Published var holdDelay: Double { didSet { defaults.set(holdDelay, forKey: Key.holdDelay) } }
    @Published var dimScreen: Bool { didSet { defaults.set(dimScreen, forKey: Key.dimScreen) } }
    /// Edits (strip, shrink, resize, rotate, metadata) change the file itself
    /// instead of saving a copy next to it.
    @Published var editInPlace: Bool { didSet { defaults.set(editInPlace, forKey: Key.editInPlace) } }
    /// After converting to another format, put the original aside (Undo brings it back).
    @Published var removeOriginalsAfterConvert: Bool {
        didSet { defaults.set(removeOriginalsAfterConvert, forKey: Key.removeOriginalsAfterConvert) }
    }
    @Published var hiddenActions: Set<String> { didSet { defaults.set(Array(hiddenActions), forKey: Key.hiddenActions) } }
    /// Debug aid: a small label following the pointer showing the detected file.
    @Published var showInspector: Bool { didSet { defaults.set(showInspector, forKey: Key.showInspector) } }
    /// If the hovered file is part of Finder's selection, act on the whole selection.
    @Published var useFinderSelection: Bool { didSet { defaults.set(useFinderSelection, forKey: Key.finderSelection) } }
    /// Over anything that isn't a Finder file, the trigger right-clicks at the pointer instead.
    @Published var rightClickElsewhere: Bool { didSet { defaults.set(rightClickElsewhere, forKey: Key.rightClickElsewhere) } }

    init() {
        defaults.register(defaults: [
            Key.trigger: WheelTrigger.holdFn.rawValue,
            Key.holdDelay: 0.25,
            Key.dimScreen: true,
            Key.editInPlace: true,
            Key.removeOriginalsAfterConvert: false,
            Key.showInspector: false,
            Key.finderSelection: true,
            Key.rightClickElsewhere: true,
        ])
        trigger = WheelTrigger(rawValue: defaults.string(forKey: Key.trigger) ?? "") ?? .holdFn
        holdDelay = defaults.double(forKey: Key.holdDelay)
        dimScreen = defaults.bool(forKey: Key.dimScreen)
        editInPlace = defaults.bool(forKey: Key.editInPlace)
        removeOriginalsAfterConvert = defaults.bool(forKey: Key.removeOriginalsAfterConvert)
        hiddenActions = Set(defaults.stringArray(forKey: Key.hiddenActions) ?? [])
        showInspector = defaults.bool(forKey: Key.showInspector)
        useFinderSelection = defaults.bool(forKey: Key.finderSelection)
        rightClickElsewhere = defaults.bool(forKey: Key.rightClickElsewhere)
    }
}

/// What macOS does when the 🌐/fn key is pressed on its own (Keyboard settings).
enum GlobeKey {
    /// nil when it's set to Do Nothing.
    static var currentAction: String? {
        let value = UserDefaults(suiteName: "com.apple.HIToolbox")?.object(forKey: "AppleFnUsageType") as? Int ?? 1
        switch value {
        case 0: return nil
        case 1: return "Change Input Source"
        case 2: return "Show Emoji & Symbols"
        case 3: return "Start Dictation"
        default: return "another action"
        }
    }

    static func openKeyboardSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }
}
