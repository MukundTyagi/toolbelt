import AppKit
import SwiftUI

/// One feature of Toolbelt. Modules are started/stopped by `ModuleHost`
/// according to the user's enable toggles and contribute a settings pane.
@MainActor
protocol ToolModule: AnyObject {
    var id: String { get }
    var title: String { get }
    var symbol: String { get }
    var summary: String { get }
    var isRunning: Bool { get }

    func start()
    func stop()
    func settingsView() -> AnyView
    /// Items appended to the Toolbelt status menu while the module runs.
    func menuItems() -> [NSMenuItem]
}

extension ToolModule {
    func menuItems() -> [NSMenuItem] { [] }
}

@MainActor
final class ModuleHost: ObservableObject {
    let modules: [ToolModule]
    @Published private(set) var revision = 0

    init(modules: [ToolModule]) {
        self.modules = modules
        UserDefaults.standard.register(defaults: Dictionary(uniqueKeysWithValues: modules.map { (Self.key($0.id), true) }))
    }

    private static func key(_ id: String) -> String { "module.\(id).enabled" }

    func isEnabled(_ module: ToolModule) -> Bool {
        UserDefaults.standard.bool(forKey: Self.key(module.id))
    }

    func setEnabled(_ enabled: Bool, for module: ToolModule) {
        UserDefaults.standard.set(enabled, forKey: Self.key(module.id))
        if enabled, !module.isRunning { module.start() }
        if !enabled, module.isRunning { module.stop() }
        revision += 1
    }

    func startEnabled() {
        for module in modules where isEnabled(module) { module.start() }
    }

    func module<T: ToolModule>(_ type: T.Type) -> T? {
        modules.first { $0 is T } as? T
    }
}
