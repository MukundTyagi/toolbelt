import Foundation
import Combine

/// Settings for the menu bar hider (ported from Tuck). Keys are namespaced
/// under `menubar.` so they can't collide with other modules.
final class MenuBarPreferences: ObservableObject {
    private let defaults: UserDefaults

    private enum Key {
        static let autoCollapse = "menubar.autoCollapse"
        static let autoCollapseDelay = "menubar.autoCollapseDelay"
        static let alwaysHiddenEnabled = "menubar.alwaysHiddenEnabled"
        static let hotKeyEnabled = "menubar.hotKeyEnabled"
        static let showOnHover = "menubar.showOnHover"
        static let collapseOnLaunch = "menubar.collapseOnLaunch"
        static let importedFromTuck = "menubar.importedFromTuck"
    }

    @Published var autoCollapse: Bool { didSet { defaults.set(autoCollapse, forKey: Key.autoCollapse) } }
    /// Seconds before the hidden section tucks itself away again.
    @Published var autoCollapseDelay: Double { didSet { defaults.set(autoCollapseDelay, forKey: Key.autoCollapseDelay) } }
    @Published var alwaysHiddenEnabled: Bool { didSet { defaults.set(alwaysHiddenEnabled, forKey: Key.alwaysHiddenEnabled) } }
    @Published var hotKeyEnabled: Bool { didSet { defaults.set(hotKeyEnabled, forKey: Key.hotKeyEnabled) } }
    @Published var showOnHover: Bool { didSet { defaults.set(showOnHover, forKey: Key.showOnHover) } }
    @Published var collapseOnLaunch: Bool { didSet { defaults.set(collapseOnLaunch, forKey: Key.collapseOnLaunch) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        Self.importTuckSettingsOnce(into: defaults)
        defaults.register(defaults: [
            Key.autoCollapse: true,
            Key.autoCollapseDelay: 10.0,
            Key.alwaysHiddenEnabled: false,
            Key.hotKeyEnabled: true,
            Key.showOnHover: false,
            Key.collapseOnLaunch: true,
        ])
        autoCollapse = defaults.bool(forKey: Key.autoCollapse)
        autoCollapseDelay = defaults.double(forKey: Key.autoCollapseDelay)
        alwaysHiddenEnabled = defaults.bool(forKey: Key.alwaysHiddenEnabled)
        hotKeyEnabled = defaults.bool(forKey: Key.hotKeyEnabled)
        showOnHover = defaults.bool(forKey: Key.showOnHover)
        collapseOnLaunch = defaults.bool(forKey: Key.collapseOnLaunch)
    }

    /// Toolbelt replaces the standalone Tuck app: carry its choices over the
    /// first time, including where its status items sat in the menu bar.
    private static func importTuckSettingsOnce(into defaults: UserDefaults) {
        guard !defaults.bool(forKey: Key.importedFromTuck) else { return }
        defaults.set(true, forKey: Key.importedFromTuck)
        guard let tuck = UserDefaults(suiteName: "com.mukund.tuck") else { return }

        let mapping: [(String, String)] = [
            ("autoCollapse", Key.autoCollapse),
            ("autoCollapseDelay", Key.autoCollapseDelay),
            ("alwaysHiddenEnabled", Key.alwaysHiddenEnabled),
            ("hotKeyEnabled", Key.hotKeyEnabled),
            ("showOnHover", Key.showOnHover),
            ("collapseOnLaunch", Key.collapseOnLaunch),
        ]
        for (old, new) in mapping {
            if let value = tuck.object(forKey: old) { defaults.set(value, forKey: new) }
        }
        for name in ["toggle", "divider", "alwaysHidden"] {
            let oldKey = "NSStatusItem Preferred Position tuck.\(name)"
            let newKey = "NSStatusItem Preferred Position toolbelt.\(name)"
            if let pos = tuck.object(forKey: oldKey), defaults.object(forKey: newKey) == nil {
                defaults.set(pos, forKey: newKey)
            }
        }
    }
}
