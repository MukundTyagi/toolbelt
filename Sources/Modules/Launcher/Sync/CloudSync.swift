import AppKit
import SwiftUI

/// Keeps snippets, quicklinks, notes, AI commands and launcher settings in step across Macs
/// through iCloud Drive. Each Mac writes its own file and merges everyone else's, so no
/// file is ever written by two Macs. Nothing is deleted by a sync: notes follow their
/// newest edit (including being moved to Recently Deleted); other items are added when missing.
@MainActor
enum CloudSync {
    struct Payload: Codable {
        struct SnippetItem: Codable, Equatable { var name: String; var keyword: String?; var text: String }
        struct LinkItem: Codable, Equatable { var name: String; var link: String; var app: String?; var tags: [String] }
        struct NoteItem: Codable, Equatable { var created: Double; var updated: Double; var deleted: Double?; var body: String; var day: String? }
        struct CommandItem: Codable, Equatable { var name: String; var prompt: String; var output: String; var model: String; var icon: String }
        var version = 1
        var device: String
        var exported: Double
        var snippets: [SnippetItem]
        var quicklinks: [LinkItem]
        var notes: [NoteItem]
        var aiCommands: [CommandItem]
        var settingsChanged: Double
        var settings: [String: SettingValue]
    }

    /// A UserDefaults value that survives JSON.
    enum SettingValue: Codable, Equatable {
        case bool(Bool), int(Int), double(Double), string(String), strings([String]), data(Data)
        init?(_ any: Any) {
            switch any {
            case let v as Bool where type(of: any) == type(of: NSNumber(value: true)) || any is Bool: self = .bool(v)
            case let v as Int: self = .int(v)
            case let v as Double: self = .double(v)
            case let v as String: self = .string(v)
            case let v as [String]: self = .strings(v)
            case let v as Data: self = .data(v)
            default: return nil
            }
        }
        var any: Any {
            switch self { case .bool(let v): return v; case .int(let v): return v; case .double(let v): return v
            case .string(let v): return v; case .strings(let v): return v; case .data(let v): return v }
        }
    }

    #if APP_STORE
    /// The sandboxed build can't reach iCloud Drive's folder, so it syncs through
    /// Toolbelt's own iCloud container (resolved off the main thread at launch).
    nonisolated static var folder: URL {
        (UbiquityContainer.shared.url ?? Sandbox.homeURL).appendingPathComponent("Sync", isDirectory: true)
    }
    static var available: Bool { UbiquityContainer.shared.url != nil }
    #else
    nonisolated static let iCloudRoot = Sandbox.homeURL.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
    nonisolated static var folder: URL { iCloudRoot.appendingPathComponent("Toolbelt/Sync", isDirectory: true) }
    static var available: Bool { FileManager.default.fileExists(atPath: iCloudRoot.path) }
    #endif
    static var device: String {
        let name = Host.current().localizedName ?? "Mac"
        return name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "launcher.sync.enabled") }
        set { UserDefaults.standard.set(newValue, forKey: "launcher.sync.enabled") }
    }
    static var lastSync: Date? {
        let t = UserDefaults.standard.double(forKey: "launcher.sync.last")
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }
    /// Set while a merge writes settings, so it doesn't count as a local change.
    private(set) static var applying = false

    /// Settings that are about this Mac (paths, keyboard remaps) stay put.
    static func syncs(_ key: String) -> Bool {
        guard key.hasPrefix("launcher.") || key.hasPrefix("focus.config") || key.hasPrefix("notes.") else { return false }
        let local = ["launcher.files.scopes", "launcher.scripts.folders", "launcher.hyper", "launcher.sync.", "launcher.ai.commandsSeeded",
                     "launcher.dictation.key", "launcher.hotkey", "launcher.doubletap"]
        return !local.contains { key.hasPrefix($0) }
    }

    static func markSettingsChanged() {
        guard !applying else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "launcher.sync.settingsChanged")
    }

    static func makePayload() -> Payload {
        let store = LauncherStore.shared
        var settings: [String: SettingValue] = [:]
        for (k, v) in UserDefaults.standard.dictionaryRepresentation() where syncs(k) {
            if let sv = SettingValue(v) { settings[k] = sv }
        }
        let notes = LauncherStore.shared.query("SELECT created, updated, deleted, body, day FROM notes").map {
            Payload.NoteItem(created: $0[0].real ?? 0, updated: $0[1].real ?? 0, deleted: $0[2].real, body: $0[3].text ?? "", day: $0[4].text)
        }
        _ = NoteStore.all(search: "\u{0}") // makes sure the notes table exists
        return Payload(device: device, exported: Date().timeIntervalSince1970,
                       snippets: store.snippets().map { .init(name: $0.name, keyword: $0.keyword, text: $0.text) },
                       quicklinks: store.quicklinks().map { .init(name: $0.name, link: $0.link, app: $0.app, tags: $0.tags) },
                       notes: notes,
                       aiCommands: AICommandStore.all().map { .init(name: $0.name, prompt: $0.prompt, output: $0.output.rawValue, model: $0.model, icon: $0.icon) },
                       settingsChanged: UserDefaults.standard.double(forKey: "launcher.sync.settingsChanged"),
                       settings: settings)
    }

    struct Report: Equatable { var devices = 0, snippets = 0, quicklinks = 0, notes = 0, commands = 0, settings = false
        var summary: String {
            let parts = [snippets > 0 ? "\(snippets) snippet\(snippets == 1 ? "" : "s")" : nil,
                         quicklinks > 0 ? "\(quicklinks) quicklink\(quicklinks == 1 ? "" : "s")" : nil,
                         notes > 0 ? "\(notes) note\(notes == 1 ? "" : "s")" : nil,
                         commands > 0 ? "\(commands) AI command\(commands == 1 ? "" : "s")" : nil,
                         settings ? "settings" : nil].compactMap { $0 }
            if devices == 0 { return "No other Macs have synced yet" }
            return parts.isEmpty ? "Up to date with \(devices) other Mac\(devices == 1 ? "" : "s")" : "Updated " + parts.joined(separator: ", ")
        }
    }

    /// Merges another Mac's data into this one.
    static func merge(_ p: Payload, into report: inout Report) {
        let store = LauncherStore.shared
        let snippets = store.snippets()
        for s in p.snippets where !snippets.contains(where: { $0.name == s.name && ($0.keyword ?? "") == (s.keyword ?? "") }) {
            _ = store.saveSnippet(Snippet(id: 0, name: s.name, keyword: s.keyword, text: s.text, created: Date(), uses: 0))
            report.snippets += 1
        }
        let links = store.quicklinks()
        for l in p.quicklinks where !links.contains(where: { $0.name == l.name && $0.link == l.link }) {
            _ = store.saveQuicklink(Quicklink(id: 0, name: l.name, link: l.link, app: l.app, tags: l.tags))
            report.quicklinks += 1
        }
        let commands = AICommandStore.all()
        for c in p.aiCommands where !commands.contains(where: { $0.name == c.name }) {
            AICommandStore.save(AICommand(id: 0, name: c.name, prompt: c.prompt, output: AICommand.Output(rawValue: c.output) ?? .show, model: c.model, icon: c.icon))
            report.commands += 1
        }
        // Notes: the same note has the same creation time on every Mac; the newest edit wins.
        var local: [Int64: (id: Int, updated: Double)] = [:]
        for r in store.query("SELECT id, created, updated FROM notes") {
            local[Int64(((r[1].real ?? 0) * 1000).rounded())] = (r[0].int ?? 0, r[2].real ?? 0)
        }
        for n in p.notes {
            let key = Int64((n.created * 1000).rounded())
            if let l = local[key] {
                guard n.updated > l.updated + 0.001 else { continue }
                store.exec("UPDATE notes SET body = ?, updated = ?, deleted = ? WHERE id = ?",
                           [.text(n.body), .real(n.updated), n.deleted.map { .real($0) } ?? .null, .int(Int64(l.id))])
            } else {
                store.exec("INSERT INTO notes(body, created, updated, deleted, day) VALUES(?,?,?,?,?)",
                           [.text(n.body), .real(n.created), .real(n.updated), n.deleted.map { .real($0) } ?? .null, .opt(n.day)])
            }
            report.notes += 1
        }
        // Settings: the Mac where they changed most recently wins.
        let mine = UserDefaults.standard.double(forKey: "launcher.sync.settingsChanged")
        if p.settingsChanged > mine + 0.001 {
            applying = true
            for (k, v) in p.settings where syncs(k) { UserDefaults.standard.set(v.any, forKey: k) }
            UserDefaults.standard.set(p.settingsChanged, forKey: "launcher.sync.settingsChanged")
            applying = false
            report.settings = true
        }
    }

    /// Writes this Mac's file and merges every other Mac's. `folder` is for tests.
    @discardableResult
    static func sync(folder custom: URL? = nil) throws -> Report {
        let folder = custom ?? CloudSync.folder
        if custom == nil && !available {
            throw NSError(domain: "Sync", code: 1, userInfo: [NSLocalizedDescriptionKey: "iCloud Drive isn't turned on for this Mac. Turn it on in System Settings → Apple Account → iCloud → Drive."])
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var report = Report()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let mine = folder.appendingPathComponent(device + ".json")
        for url in files where url.pathExtension == "json" && url.lastPathComponent != mine.lastPathComponent {
            guard let data = try? Data(contentsOf: url), let p = try? JSONDecoder().decode(Payload.self, from: data) else { continue }
            report.devices += 1
            merge(p, into: &report)
        }
        // Also pick up iCloud placeholders that haven't downloaded yet (next sync merges them).
        for url in files where url.lastPathComponent.hasPrefix(".") && url.pathExtension == "icloud" {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try enc.encode(makePayload()).write(to: mine, options: .atomic)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "launcher.sync.last")
        NotificationCenter.default.post(name: .notesChanged, object: nil)
        return report
    }

    static func syncNow(quiet: Bool = false) {
        do {
            let r = try sync()
            if !quiet { HUD.shared.success("Synced with iCloud Drive", detail: r.summary) }
        } catch {
            if !quiet { HUD.shared.failure("Couldn't sync", detail: error.localizedDescription) }
        }
    }
}

struct SyncSettingsSection: View {
    @State private var enabled = CloudSync.enabled
    @State private var last = CloudSync.lastSync

    var body: some View {
        Section("Sync") {
            Toggle("Sync with iCloud Drive", isOn: $enabled)
                .onChange(of: enabled) { _, on in
                    CloudSync.enabled = on
                    if on { CloudSync.syncNow(); last = CloudSync.lastSync }
                }
                .disabled(!CloudSync.available && !enabled)
            HStack {
                Text(last.map { "Last synced \($0.formatted(.relative(presentation: .named)))" } ?? (CloudSync.available ? "Not synced yet" : "iCloud Drive is off on this Mac"))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Sync Now") { CloudSync.syncNow(); last = CloudSync.lastSync }.disabled(!CloudSync.available)
                Button("Show Folder") {
                    try? FileManager.default.createDirectory(at: CloudSync.folder, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(CloudSync.folder)
                }.disabled(!CloudSync.available)
            }
            Text("Snippets, quicklinks, notes, AI commands and launcher settings are copied to iCloud Drive → Toolbelt and merged on your other Macs every 15 minutes. Notes keep their newest edit; nothing else is deleted by syncing. File locations, keyboard remaps and your API key stay on this Mac.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

#if APP_STORE
/// Toolbelt's iCloud container. `url(forUbiquityContainerIdentifier:)` can block,
/// so it's looked up once in the background; nil means iCloud is off (or the
/// build has no iCloud entitlement).
final class UbiquityContainer: @unchecked Sendable {
    static let shared = UbiquityContainer()
    private let lock = NSLock()
    private var resolved: URL?

    var url: URL? { lock.lock(); defer { lock.unlock() }; return resolved }

    func resolve() {
        DispatchQueue.global(qos: .utility).async {
            let url = FileManager.default.url(forUbiquityContainerIdentifier: nil)
            self.lock.lock(); self.resolved = url; self.lock.unlock()
        }
    }
}
#endif
