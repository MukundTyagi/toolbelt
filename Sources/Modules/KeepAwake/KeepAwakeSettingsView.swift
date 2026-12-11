import AppKit
import CoreWLAN
import SwiftUI

struct KeepAwakeSettingsView: View {
    @ObservedObject var engine: AwakeEngine
    @ObservedObject var settings: AwakeSettings
    @State private var editing: AwakeTrigger?
    @State private var volumes: [URL] = []
    @ObservedObject private var permissions = Permissions.shared

    var body: some View {
        Form {
            statusSection
            Section("Sessions") {
                Picker("Default session", selection: $settings.defaultMinutes) {
                    Text("Indefinitely").tag(0)
                    ForEach([15, 30, 60, 120, 240, 480], id: \.self) { Text(AwakeFormat.title(for: TimeInterval($0 * 60))).tag($0) }
                }
                Toggle(isOn: $settings.allowDisplaySleep) {
                    Text("Let the display sleep")
                    Text("Your Mac stays awake but the screen turns off as usual.")
                }
                Toggle("Start a session when Toolbelt opens", isOn: $settings.startAtLaunch)
                Toggle("Tell me when a session ends", isOn: $settings.notifyOnEnd)
                LabeledContent("Shortcut to start or end") { ShortcutField(id: "awake.toggle") }
            }
            Section {
                Toggle("End sessions when the battery runs low", isOn: $settings.batteryCutoffEnabled)
                if settings.batteryCutoffEnabled {
                    LabeledContent("At") {
                        HStack {
                            Slider(value: Binding(get: { Double(settings.batteryCutoff) }, set: { settings.batteryCutoff = Int($0) }),
                                   in: 5...80, step: 5).frame(width: 180)
                            Text("\(settings.batteryCutoff)%").monospacedDigit().frame(width: 40, alignment: .trailing)
                        }
                    }
                }
            } header: {
                Text("Battery")
            } footer: {
                Text("Only on battery power. Triggers won't start a session below this level either.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            triggersSection
            driveSection
            Section {
                Toggle(isOn: $settings.nudgeEnabled) {
                    Text("Keep me “active” in other apps")
                    Text("During a session, moves the pointer by one pixel after a while without input, so chat and meeting apps don't mark you away.")
                }
                if settings.nudgeEnabled, !permissions.accessibility {
                    HStack {
                        Text("Moving the pointer needs Accessibility access.").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("Allow…") { permissions.requestAccessibility() }
                    }
                }
                if settings.nudgeEnabled {
                    Picker("After", selection: $settings.nudgeMinutes) {
                        ForEach([1, 2, 4, 5, 10], id: \.self) { Text("\($0) min without input").tag($0) }
                    }
                }
            } header: {
                Text("Idle")
            }
            Section {
                Toggle("Show in the menu bar", isOn: $settings.showIcon)
                Toggle("Show time left next to the icon", isOn: $settings.showTimeInMenuBar)
                    .disabled(!settings.showIcon)
                Picker("Clicking the icon", selection: $settings.clickToggles) {
                    Text("Shows the menu").tag(false)
                    Text("Starts or ends a session").tag(true)
                }
                .disabled(!settings.showIcon)
            } header: {
                Text("Menu Bar")
            } footer: {
                Text("With “Starts or ends a session”, right-click the icon for the menu. A MacBook with its lid closed still sleeps unless it's on power with an external display connected; that's up to macOS.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { trigger in
            TriggerEditor(trigger: trigger) { saved in
                if let saved {
                    if let i = settings.triggers.firstIndex(where: { $0.id == saved.id }) { settings.triggers[i] = saved }
                    else { settings.triggers.append(saved) }
                }
                editing = nil
            }
        }
        .onAppear(perform: loadVolumes)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in loadVolumes() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in loadVolumes() }
    }

    // MARK: Status

    private var statusSection: some View {
        Section("Now") {
            HStack {
                Image(systemName: engine.isActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                    .font(.title2).foregroundStyle(.secondary).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(engine.isActive ? "Keeping your Mac awake" : "Your Mac sleeps as usual")
                    let _ = engine.tick
                    Text(engine.session.map { s in
                        s.summary() + (s.allowDisplaySleep ? " · display can sleep" : "")
                    } ?? (engine.lastEnd ?? "No session running"))
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if engine.isActive {
                    Button("End Session") { engine.endByUser() }
                } else {
                    Button("Start") { engine.start(settings.defaultKind) }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    // MARK: Triggers

    private var triggersSection: some View {
        Section {
            if settings.triggers.isEmpty {
                Text("Triggers keep your Mac awake by themselves, e.g. while a video app is open on power, or on weekday afternoons.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach($settings.triggers) { $trigger in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(trigger.name)
                            if case .trigger(let id, _)? = engine.session?.kind, id == trigger.id {
                                Text("Active").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().strokeBorder(Color.secondary.opacity(0.5)))
                            }
                        }
                        Text(trigger.conditions.map(\.title).joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Button("Edit…") { editing = trigger }.buttonStyle(.borderless)
                    Button { settings.triggers.removeAll { $0.id == trigger.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).help("Delete trigger")
                    Toggle("", isOn: $trigger.enabled).toggleStyle(.switch).labelsHidden()
                }
            }
            HStack {
                Spacer()
                Button("Add Trigger…") {
                    editing = AwakeTrigger(name: "New Trigger", conditions: [.powerAdapter(connected: true)])
                }
            }
        } header: {
            Text("Triggers")
        } footer: {
            Text("A trigger keeps your Mac awake while all of its conditions are true. Ending its session by hand pauses it until its conditions change.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Drive Alive

    private var driveSection: some View {
        Section {
            Toggle(isOn: $settings.driveAliveEnabled) {
                Text("Keep external drives spinning")
                Text("Writes a tiny hidden file to each chosen drive so it doesn't go to sleep mid-job.")
            }
            if settings.driveAliveEnabled {
                if volumes.isEmpty {
                    Text("No external drives are connected.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(volumes, id: \.path) { volume in
                    Toggle(isOn: Binding(get: { settings.driveAliveVolumes.contains(volume.path) }, set: { on in
                        if on {
                            guard FolderAccess.shared.ensureAccess(to: [volume], reason: "Keep Awake writes a small hidden file to this drive to stop it sleeping. Choose the drive to allow that.") else { return }
                            settings.driveAliveVolumes.append(volume.path)
                        } else {
                            settings.driveAliveVolumes.removeAll { $0 == volume.path }
                        }
                    })) {
                        Label(FileManager.default.displayName(atPath: volume.path), systemImage: "externaldrive")
                    }
                }
                Picker("Every", selection: $settings.driveAliveSeconds) {
                    Text("30 seconds").tag(30); Text("1 minute").tag(60); Text("2 minutes").tag(120); Text("5 minutes").tag(300)
                }
                Toggle("Only during a session", isOn: $settings.driveAliveOnlyInSessions)
            }
        } header: {
            Text("Drive Alive")
        }
    }

    private func loadVolumes() {
        volumes = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsInternalKey],
                                                         options: [.skipHiddenVolumes]) ?? [])
            .filter { url in
                url.path != "/" && (try? url.resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal) != true
            }
    }
}

// MARK: - Trigger editor

private struct TriggerEditor: View {
    @State var trigger: AwakeTrigger
    let done: (AwakeTrigger?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $trigger.name)
                    Toggle("Let the display sleep", isOn: $trigger.allowDisplaySleep)
                }
                Section {
                    ForEach(trigger.conditions.indices, id: \.self) { i in
                        ConditionRow(condition: $trigger.conditions[i]) {
                            trigger.conditions.remove(at: i)
                        }
                    }
                    HStack {
                        Spacer()
                        addMenu
                    }
                } header: {
                    Text("Keep awake while all of these are true")
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Save") { done(trigger) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trigger.conditions.isEmpty || trigger.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(14)
        }
        .frame(width: 520, height: 480)
    }

    private var addMenu: some View {
        Menu("Add Condition") {
            Button("App Is Running…") { if let app = pickApp() { trigger.conditions.append(.appRunning(bundleID: app.0, name: app.1)) } }
            Button("App Is in Front…") { if let app = pickApp() { trigger.conditions.append(.appFrontmost(bundleID: app.0, name: app.1)) } }
            Divider()
            Button("On Power Adapter") { trigger.conditions.append(.powerAdapter(connected: true)) }
            Button("On Battery") { trigger.conditions.append(.powerAdapter(connected: false)) }
            Button("Battery Above…") { trigger.conditions.append(.batteryAbove(percent: 50)) }
            Divider()
            Button("External Display Connected") { trigger.conditions.append(.externalDisplay(connected: true)) }
            Button("Drive Connected") {
                let name = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes])?
                    .first { $0.path != "/" }.map { FileManager.default.displayName(atPath: $0.path) } ?? "Backup"
                trigger.conditions.append(.driveMounted(name: name))
            }
            Button("Wi-Fi Network") {
                trigger.conditions.append(.wifi(network: CWWiFiClient.shared().interface()?.ssid() ?? ""))
            }
            Divider()
            Button("Schedule") { trigger.conditions.append(.schedule(days: [2, 3, 4, 5, 6], start: 9 * 60, end: 17 * 60)) }
            Button("CPU Is Busy") { trigger.conditions.append(.cpuAbove(percent: 30)) }
        }
        .fixedSize()
    }

    private func pickApp() -> (String, String)? {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return nil }
        return (id, FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
    }
}

/// One condition, with its settings editable in place.
private struct ConditionRow: View {
    @Binding var condition: AwakeCondition
    @ObservedObject private var permissions = Permissions.shared
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: condition.symbol).foregroundStyle(.secondary).frame(width: 18)
            editor
            Spacer()
            Button(action: remove) { Image(systemName: "minus.circle") }.buttonStyle(.borderless).help("Remove")
        }
    }

    @ViewBuilder private var editor: some View {
        switch condition {
        case .appRunning, .appFrontmost, .powerAdapter, .externalDisplay:
            Text(condition.title)
        case .batteryAbove(let p):
            Stepper("Battery above \(p)%", value: Binding(get: { p }, set: { condition = .batteryAbove(percent: $0) }), in: 5...95, step: 5)
        case .cpuAbove(let p):
            Stepper("CPU busier than \(p)%", value: Binding(get: { p }, set: { condition = .cpuAbove(percent: $0) }), in: 5...95, step: 5)
        case .wifi(let network):
            VStack(alignment: .leading, spacing: 4) {
                TextField("Wi-Fi network", text: Binding(get: { network }, set: { condition = .wifi(network: $0) }))
                if !permissions.location {
                    HStack {
                        Text("macOS only shares the Wi-Fi name with apps that have Location access.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Allow…") { permissions.requestLocation() }.controlSize(.small)
                    }
                }
            }
        case .driveMounted(let name):
            TextField("Drive name", text: Binding(get: { name }, set: { condition = .driveMounted(name: $0) }))
        case .schedule(let days, let start, let end):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    ForEach(1...7, id: \.self) { day in
                        let on = days.contains(day)
                        Button(String(Calendar.current.veryShortWeekdaySymbols[day - 1])) {
                            var d = days
                            if on { d.remove(day) } else { d.insert(day) }
                            condition = .schedule(days: d, start: start, end: end)
                        }
                        .buttonStyle(.bordered)
                        .tint(on ? .accentColor : nil)
                        .controlSize(.small)
                    }
                }
                HStack {
                    DatePicker("From", selection: minutes(start) { condition = .schedule(days: days, start: $0, end: end) },
                               displayedComponents: .hourAndMinute)
                    DatePicker("to", selection: minutes(end) { condition = .schedule(days: days, start: start, end: $0) },
                               displayedComponents: .hourAndMinute)
                }
                .labelsHidden()
                Text("\(AwakeCondition.clock(start)) to \(AwakeCondition.clock(end))").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func minutes(_ value: Int, set: @escaping (Int) -> Void) -> Binding<Date> {
        Binding(get: {
            Calendar.current.date(bySettingHour: value / 60, minute: value % 60, second: 0, of: Date()) ?? Date()
        }, set: { date in
            let c = Calendar.current.dateComponents([.hour, .minute], from: date)
            set((c.hour ?? 0) * 60 + (c.minute ?? 0))
        })
    }
}
