import AppKit
import SwiftUI

/// A plain monochrome symbol in a fixed-width slot, so labels line up.
struct IconTile: View {
    let symbol: String
    var size: CGFloat = 16

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.85, weight: .regular))
            .foregroundStyle(.secondary)
            .frame(width: size + 4, height: size)
    }
}

/// A title with an optional explanation; the trailing control is up to the caller.
struct SettingRow<Trailing: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}

// MARK: - Shortcut recording

/// Click, then press keys. Esc cancels; ⌫ clears.
struct KeyRecorder: View {
    let combo: KeyCombo?
    var placeholder = "Record Shortcut"
    let onRecord: (KeyCombo) -> Void
    var onClear: (() -> Void)?

    @State private var recording = false
    @State private var monitor: Any?
    @State private var live: NSEvent.ModifierFlags = []
    @State private var hint: String?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if recording {
                    if live.isEmpty {
                        Text(hint ?? "Type shortcut…").foregroundStyle(hint == nil ? Color.accentColor : .orange)
                    } else {
                        keycaps(KeyCombo.symbols(for: live)[...])
                    }
                } else if let combo {
                    keycaps(combo.keycaps[...])
                } else {
                    Text(placeholder).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            if recording {
                Image(systemName: "record.circle").foregroundStyle(Color.accentColor).symbolEffect(.pulse)
            } else if combo != nil, let onClear, hovering {
                Button(action: onClear) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .help("Remove shortcut")
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 8)
        .frame(width: 168, height: 24)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(recording ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: recording ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture { recording ? stop() : start() }
        .onHover { hovering = $0 }
        .onDisappear { stop() }
        .help(recording ? "Press the new shortcut. Esc cancels, ⌫ removes it." : "Click to record a new shortcut")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(combo.map { "Shortcut \($0.display)" } ?? placeholder)
        .accessibilityAddTraits(.isButton)
    }

    private func keycaps(_ caps: ArraySlice<String>) -> some View {
        HStack(spacing: 3) {
            ForEach(Array(caps.enumerated()), id: \.offset) { _, cap in
                Text(cap)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .padding(.horizontal, cap.count > 1 ? 5 : 0)
                    .frame(minWidth: 18, minHeight: 17)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
            }
        }
    }

    private func start() {
        recording = true
        hint = nil
        live = []
        Shortcuts.shared.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown]) { event in
            switch event.type {
            case .flagsChanged:
                live = event.modifierFlags.intersection(KeyCombo.relevant)
                return nil
            case .leftMouseDown:
                stop()
                return event
            default:
                let mods = event.modifierFlags.intersection(KeyCombo.relevant)
                if mods.isEmpty, event.keyCode == 53 { stop(); return nil }
                if mods.isEmpty, event.keyCode == 51 || event.keyCode == 117 { onClear?(); stop(); return nil }
                let combo = KeyCombo(keyCode: UInt32(event.keyCode), modifiers: mods)
                guard combo.isValidGlobal else {
                    NSSound.beep()
                    hint = "Add ⌃, ⌥ or ⌘"
                    return nil
                }
                stop()
                onRecord(combo)
                return nil
            }
        }
    }

    private func stop() {
        guard recording || monitor != nil else { return }
        recording = false
        live = []
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        Shortcuts.shared.resume()
    }
}

/// The recorder for one of Toolbelt's own shortcuts, with reset and status.
struct ShortcutField: View {
    let id: String
    @ObservedObject private var shortcuts = Shortcuts.shared
    @State private var note: String?

    init(id: String) { self.id = id }

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            HStack(spacing: 6) {
                if !shortcuts.isDefault(id) {
                    Button {
                        shortcuts.reset(id)
                        note = nil
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                    }
                    .buttonStyle(.borderless)
                    .help("Restore the default (\(Shortcuts.action(id)?.defaultCombo?.display ?? "none"))")
                }
                KeyRecorder(combo: shortcuts.combo(id), onRecord: record, onClear: {
                    shortcuts.set(nil, for: id)
                    note = nil
                })
            }
            if shortcuts.status(id) == .taken {
                Label("Another app is using this shortcut", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            } else if let note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func record(_ combo: KeyCombo) {
        if let item = shortcuts.externalUses().first(where: { $0.combo == combo }) {
            NSSound.beep()
            note = "\(combo.display) already opens “\(item.title)”"
            return
        }
        if let displaced = shortcuts.set(combo, for: id) {
            note = "Removed from “\(displaced)”"
        } else {
            note = nil
        }
    }
}
