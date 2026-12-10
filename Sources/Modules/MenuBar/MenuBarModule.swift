import AppKit
import SwiftUI

/// The Bartender-style menu bar hider (formerly the standalone Tuck app).
@MainActor
final class MenuBarModule: ToolModule {
    let id = "menubar"
    let title = "Menu Bar"
    let symbol = "menubar.rectangle"
    let summary = "Hide menu bar icons behind a divider; click the chevron to reveal them."

    let prefs = MenuBarPreferences()
    private(set) var controller: MenuBarController?
    private let appMenuItems: () -> [NSMenuItem]

    init(appMenuItems: @escaping () -> [NSMenuItem]) {
        self.appMenuItems = appMenuItems
    }

    var isRunning: Bool { controller != nil }

    func start() {
        guard controller == nil else { return }
        controller = MenuBarController(prefs: prefs, appMenuItems: appMenuItems)
    }

    func stop() {
        controller?.teardown()
        controller = nil
    }

    /// Called when the settings window opens so icons can be ⌘-dragged.
    func revealAllForArranging() {
        controller?.showAll()
    }

    func settingsView() -> AnyView {
        AnyView(MenuBarSettingsView(prefs: prefs))
    }
}

struct MenuBarSettingsView: View {
    @ObservedObject var prefs: MenuBarPreferences

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        Text("Hold **⌘** and drag menu bar icons to the **left of the │ divider** to hide them. Icons to the right of the chevron always stay visible.")
                    } icon: {
                        Image(systemName: "hand.draw")
                    }
                    Label {
                        Text("Click the chevron to show or hide them. Right-click it for options.")
                    } icon: {
                        Image(systemName: "chevron.left.2")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            } header: {
                Text("How it works")
            }

            Section("Behaviour") {
                Toggle("Hide icons when Toolbelt starts", isOn: $prefs.collapseOnLaunch)
                Toggle("Hide icons again automatically", isOn: $prefs.autoCollapse)
                if prefs.autoCollapse {
                    LabeledContent("After") {
                        HStack {
                            Slider(value: $prefs.autoCollapseDelay, in: 2...60, step: 1)
                                .frame(width: 180)
                            Text("\(Int(prefs.autoCollapseDelay)) s")
                                .monospacedDigit()
                                .frame(width: 36, alignment: .trailing)
                        }
                    }
                }
                Toggle("Show icons when hovering over the chevron", isOn: $prefs.showOnHover)
            }

            Section("Shortcut") {
                Toggle("Global shortcut ⌥⌘B to show or hide icons", isOn: $prefs.hotKeyEnabled)
            }

            Section {
                Toggle("Enable always-hidden section", isOn: $prefs.alwaysHiddenEnabled)
                Text("Adds a second, dotted divider. Icons to its left stay hidden even when you click the chevron. ⌥-click the chevron to see them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Always hidden")
            }
        }
        .formStyle(.grouped)
    }
}
