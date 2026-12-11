import AppKit
import SwiftUI

/// Every shortcut in Toolbelt in one list.
struct ShortcutsPane: View {
    @ObservedObject var host: ModuleHost
    @ObservedObject private var shortcuts = Shortcuts.shared
    @ObservedObject private var wheel = FileWheelSettings.shared
    @State private var items: [LauncherStore.StoredHotkey] = []

    private static let order: [ShortcutGroup] = [.launcher, .filewheel, .findertools, .menubar, .awake, .general]

    var body: some View {
        Form {
            Section {
                Text("Click a shortcut, then press the keys you want. Esc cancels and ⌫ removes it. Shortcuts work in every app.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(Self.order) { group in
                Section {
                    ForEach(Shortcuts.actions.filter { $0.group == group }) { action in
                        SettingRow(title: action.title, detail: offNote(group)) {
                            ShortcutField(id: action.id)
                        }
                    }
                } header: {
                    Text(group.title)
                }
            }

            Section {
                if let launcher = host.module(LauncherModule.self) {
                    LauncherKeys(settings: launcher.settings)
                }
                Picker(selection: $wheel.trigger) {
                    ForEach(WheelTrigger.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text("Open the File Wheel")
                    Text(wheel.trigger.explanation)
                }
            } header: {
                Text("Keys")
            } footer: {
                Text("These are held or tapped on their own, so they're picked from a list rather than recorded.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                if items.isEmpty {
                    Text("None yet. In the launcher, select any app, command or quicklink, press ⌘K and choose Record Hotkey.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(items, id: \.id) { item in
                        let combo = KeyCombo(keyCode: item.keyCode, modifiers: NSEvent.ModifierFlags(rawValue: item.modifiers))
                        SettingRow(title: LauncherModule.itemTitles(item.id)) {
                            KeyRecorder(combo: combo, onRecord: { new in setItem(item.id, new) }, onClear: { setItem(item.id, nil) })
                        }
                    }
                }
            } header: {
                Text("Launcher Items")
            }

            Section {
                HStack {
                    Spacer()
                    Button("Restore Default Shortcuts…") { confirmReset() }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: reloadItems)
        .onReceive(NotificationCenter.default.publisher(for: .launcherHotkeysChanged)) { _ in reloadItems() }
    }

    /// Says why a shortcut won't fire while its module is off.
    private func offNote(_ group: ShortcutGroup) -> String? {
        guard group != .general, let module = host.modules.first(where: { $0.id == group.rawValue }),
              !host.isEnabled(module) else { return nil }
        return "\(module.title) is off"
    }

    private func reloadItems() {
        items = LauncherStore.shared.hotkeys().sorted { LauncherModule.itemTitles($0.id) < LauncherModule.itemTitles($1.id) }
    }

    private func setItem(_ id: String, _ combo: KeyCombo?) {
        if let combo, let other = shortcuts.conflict(for: combo, excluding: nil), other != LauncherModule.itemTitles(id) {
            let alert = NSAlert()
            alert.messageText = "\(combo.display) is already used for “\(other)”."
            alert.informativeText = "Pick a different shortcut."
            alert.runModal()
            return
        }
        LauncherStore.shared.setHotkey(combo.map {
            LauncherStore.StoredHotkey(id: id, keyCode: $0.keyCode, modifiers: $0.modifiers.rawValue, display: $0.display)
        }, for: id)
        NotificationCenter.default.post(name: .launcherHotkeysChanged, object: nil)
    }

    private func confirmReset() {
        let alert = NSAlert()
        alert.messageText = "Restore the default shortcuts?"
        alert.informativeText = "Every Toolbelt shortcut goes back to how it came. Launcher item hotkeys are kept."
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { shortcuts.resetAll() }
    }
}

/// The launcher's hold and double-tap keys.
private struct LauncherKeys: View {
    @ObservedObject var settings: LauncherSettings

    var body: some View {
        Picker(selection: $settings.doubleTapModifier) {
            Text("Off").tag("none"); Text("⌘ Command").tag("command"); Text("⌥ Option").tag("option")
            Text("⌃ Control").tag("control"); Text("⇧ Shift").tag("shift")
        } label: {
            Text("Double-tap to open the launcher")
        }
        Picker(selection: $settings.dictationHoldKey) {
            Text("Off").tag(0)
            Text("Right ⌥ Option").tag(61)
            Text("Right ⌘ Command").tag(54)
            Text("Right ⌃ Control").tag(62)
        } label: {
            Text("Hold to dictate")
            Text("Hold, speak, let go; the text is typed where your cursor is.")
        }
    }
}
