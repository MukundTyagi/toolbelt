import AppKit
import FinderSync
import SwiftUI

/// Every feature Toolbelt has, each with its own switch.
struct FeaturesPane: View {
    @ObservedObject var host: ModuleHost

    var body: some View {
        Form {
            Section {
                Text("Turn off whatever you don't use. Switching a feature off hides it everywhere (search, menus and shortcuts) and keeps its data for when you turn it back on.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let launcher = host.module(LauncherModule.self) {
                LauncherFeatures(host: host, module: launcher, settings: launcher.settings)
            }
            if let wheel = host.module(FileWheelModule.self) {
                WheelFeatures(host: host, module: wheel, settings: wheel.settings)
            }
            if let finder = host.module(FinderToolsModule.self) {
                FinderFeatures(host: host, module: finder, settings: .shared)
            }
            if let menuBar = host.module(MenuBarModule.self) {
                MenuBarFeatures(host: host, module: menuBar, prefs: menuBar.prefs)
            }
            if let awake = host.module(KeepAwakeModule.self) {
                AwakeFeatures(host: host, module: awake, settings: awake.settings)
            }
        }
        .formStyle(.grouped)
    }
}

/// The module's own switch as the section's first row; the rest dim when it's off.
private struct ModuleSection<Content: View>: View {
    @ObservedObject var host: ModuleHost
    let module: ToolModule
    @ViewBuilder var content: Content

    private var pane: SettingsPane { SettingsPane(rawValue: module.id) ?? .general }

    var body: some View {
        Section {
            SettingRow(title: "Turn on \(module.title)", detail: module.summary) {
                Toggle("", isOn: Binding(get: { host.isEnabled(module) }, set: { host.setEnabled($0, for: module) }))
                    .toggleStyle(.switch).labelsHidden()
            }
            Group { content }
                .disabled(!host.isEnabled(module))
                .opacity(host.isEnabled(module) ? 1 : 0.5)
        } header: {
            HStack {
                Text(module.title)
                Spacer()
                Button("Settings…") { SettingsNavigation.shared.go(pane) }
                    .buttonStyle(.link).font(.caption)
            }
        }
    }
}

private struct FeatureToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        SettingRow(title: title, detail: detail) {
            Toggle("", isOn: $isOn).toggleStyle(.switch).labelsHidden()
        }
    }
}

private struct LauncherFeatures: View {
    @ObservedObject var host: ModuleHost
    let module: LauncherModule
    @ObservedObject var settings: LauncherSettings
    @ObservedObject private var flags = FeatureFlags.shared

    var body: some View {
        ModuleSection(host: host, module: module) {
            FeatureToggle(title: "Clipboard History",
                          detail: "Everything you copy, searchable.", isOn: $settings.clipboardEnabled)
            FeatureToggle(title: "Snippet Expansion",
                          detail: "Type a keyword anywhere and it becomes the snippet.", isOn: $settings.snippetsExpand)
            FeatureToggle(title: "Widgets",
                          detail: "Weather, calendar, music and more above the results.", isOn: $settings.showWidgets)
            FeatureToggle(title: "Files in Search",
                          detail: "Matching files appear alongside apps and commands.", isOn: $settings.filesInRoot)
            ForEach(LauncherFeature.allCases) { feature in
                FeatureToggle(title: feature.title, detail: feature.detail,
                              isOn: Binding(get: { flags.isOn(feature) }, set: { flags.set(feature, on: $0) }))
            }
        }
    }
}

private struct WheelFeatures: View {
    @ObservedObject var host: ModuleHost
    let module: FileWheelModule
    @ObservedObject var settings: FileWheelSettings

    var body: some View {
        ModuleSection(host: host, module: module) {
            FeatureToggle(title: "Right-Click Anywhere Else",
                          detail: "Holding the trigger over anything that isn't a file right-clicks there.",
                          isOn: $settings.rightClickElsewhere)
            FeatureToggle(title: "Whole Finder Selection",
                          detail: "Act on every selected file when you hover one of them.",
                          isOn: $settings.useFinderSelection)
            FeatureToggle(title: "Edit Files in Place",
                          detail: "Shrink, resize and strip change the file itself (with Undo).",
                          isOn: $settings.editInPlace)
            FeatureToggle(title: "Dim the Screen",
                          detail: "Darken everything behind the wheel.", isOn: $settings.dimScreen)
            SettingRow(title: "Slices",
                       detail: "\(ActionRegistry.catalogue.count - settings.hiddenActions.count) of \(ActionRegistry.catalogue.count) shown") {
                Button("Choose…") { SettingsNavigation.shared.go(.filewheel) }
            }
            }
    }
}

private struct FinderFeatures: View {
    @ObservedObject var host: ModuleHost
    let module: FinderToolsModule
    @ObservedObject var settings: FinderToolsSettings
    @State private var extensionOn = FIFinderSyncController.isExtensionEnabled

    var body: some View {
        ModuleSection(host: host, module: module) {
            SettingRow(title: "Finder Menu & Toolbar Button",
                       detail: extensionOn ? "On. Change it in System Settings." : "Off. macOS asks you to allow Finder extensions.") {
                Button(extensionOn ? "Manage…" : "Turn On…") { FIFinderSyncController.showExtensionManagementInterface() }
            }
                .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
                extensionOn = FIFinderSyncController.isExtensionEnabled
            }
            FeatureToggle(title: "Checked Copies",
                          detail: "Read every copy back and compare checksums.", isOn: $settings.verifyCopies)
        }
    }
}

private struct MenuBarFeatures: View {
    @ObservedObject var host: ModuleHost
    let module: MenuBarModule
    @ObservedObject var prefs: MenuBarPreferences

    var body: some View {
        ModuleSection(host: host, module: module) {
            FeatureToggle(title: "Hide Again Automatically",
                          detail: "Icons tuck away \(Int(prefs.autoCollapseDelay)) s after you reveal them.", isOn: $prefs.autoCollapse)
            FeatureToggle(title: "Reveal on Hover",
                          detail: "Point at the chevron to show hidden icons.", isOn: $prefs.showOnHover)
            FeatureToggle(title: "Always-Hidden Section",
                          detail: "A second divider for icons you never want to see; ⌥-click shows them.",
                          isOn: $prefs.alwaysHiddenEnabled)
        }
    }
}

private struct AwakeFeatures: View {
    @ObservedObject var host: ModuleHost
    let module: KeepAwakeModule
    @ObservedObject var settings: AwakeSettings

    var body: some View {
        ModuleSection(host: host, module: module) {
            FeatureToggle(title: "Menu Bar Icon",
                          detail: "A cup in the menu bar that starts sessions and shows when one is running.", isOn: $settings.showIcon)
            FeatureToggle(title: "Triggers",
                          detail: "Your triggers keep the Mac awake by themselves.",
                          isOn: Binding(get: { settings.triggers.contains(where: \.enabled) || settings.triggers.isEmpty },
                                        set: { on in for i in settings.triggers.indices { settings.triggers[i].enabled = on } }))
                .disabled(settings.triggers.isEmpty)
            FeatureToggle(title: "Low-Battery Cutoff",
                          detail: "Ends sessions when the battery falls to \(settings.batteryCutoff)%.", isOn: $settings.batteryCutoffEnabled)
            FeatureToggle(title: "Drive Alive",
                          detail: "Keeps chosen external drives from spinning down.", isOn: $settings.driveAliveEnabled)
            FeatureToggle(title: "Keep Me Active",
                          detail: "Nudges the pointer during sessions so other apps don't mark you away.", isOn: $settings.nudgeEnabled)
        }
    }
}

