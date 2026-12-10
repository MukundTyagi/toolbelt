import AppKit
import SwiftUI

/// "Edit Metadata…": strip what's there (optional) and write your own fields.
@MainActor
enum MetadataEditorWindow {
    private static var windows: [NSWindow] = []

    static func open(_ urls: [URL]) {
        let model = MetadataEditorModel(urls: urls)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 560),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = urls.count == 1 ? "Metadata — \(urls[0].lastPathComponent)" : "Metadata — \(urls.count) files"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: MetadataEditorView(model: model) { [weak window] in
            window?.close()
        })
        window.center()
        windows.append(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { note in
            MainActor.assumeIsolated { windows.removeAll { $0 === note.object as? NSWindow } }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        Task { await model.load() }
    }
}

@MainActor
final class MetadataEditorModel: ObservableObject {
    enum LocationChoice: String, CaseIterable, Identifiable {
        case keep, clear, set
        var id: String { rawValue }
        var title: String {
            switch self {
            case .keep: return "Keep"
            case .clear: return "Remove"
            case .set: return "Set"
            }
        }
    }

    let urls: [URL]
    let kind: FileKind
    @Published var title = ""
    @Published var author = ""
    @Published var copyright = ""
    @Published var description = ""
    @Published var keywords = ""
    @Published var setDate = false
    @Published var date = Date()
    @Published var location: LocationChoice = .clear
    @Published var latitude = ""
    @Published var longitude = ""
    @Published var stripFirst = true
    @Published var saveInPlace = FileWheelSettings.shared.editInPlace
    @Published var found: [String] = []
    @Published var saving = false

    init(urls: [URL]) {
        self.urls = urls
        kind = FileKind.of(urls[0])
    }

    var supportsKeywords: Bool { kind != .audio }
    var supportsLocation: Bool { kind == .image || kind == .video }

    func load() async {
        let url = urls[0]
        let fields: MetadataFields
        switch kind {
        case .image: fields = ImageEngine.readFields(url); found = ImageEngine.metadataSummary(url)
        case .pdf: fields = PDFEngine.readFields(url)
        case .video, .audio: fields = await MediaEngine.readFields(url)
        default: fields = MetadataFields()
        }
        title = fields.title
        author = fields.author
        copyright = fields.copyright
        description = fields.description
        keywords = fields.keywords.joined(separator: ", ")
        if let d = fields.date { date = d; setDate = true }
        if case let .set(lat, lon) = fields.location {
            latitude = String(format: "%.6f", lat)
            longitude = String(format: "%.6f", lon)
        }
    }

    var fields: MetadataFields {
        var f = MetadataFields()
        f.title = title.trimmingCharacters(in: .whitespaces)
        f.author = author.trimmingCharacters(in: .whitespaces)
        f.copyright = copyright.trimmingCharacters(in: .whitespaces)
        f.description = description.trimmingCharacters(in: .whitespacesAndNewlines)
        f.keywords = MetadataFields.keywordList(keywords)
        f.date = setDate ? date : nil
        switch location {
        case .keep: f.location = .keep
        case .clear: f.location = .clear
        case .set:
            if let la = Double(latitude), let lo = Double(longitude), abs(la) <= 90, abs(lo) <= 180 {
                f.location = .set(latitude: la, longitude: lo)
            } else {
                f.location = .keep
            }
        }
        return f
    }

    func save(close: @escaping () -> Void) {
        saving = true
        let fields = self.fields
        let urls = self.urls
        let kind = self.kind
        let strip = stripFirst
        let inPlace = saveInPlace
        let action = WheelAction.leaf("edit-meta.save", "Metadata", "tag", progress: "Writing metadata") { urls in
            var outs: [URL] = []
            for url in urls {
                switch kind {
                case .image: outs.append(try ImageEngine.writeMetadata(url, fields: fields, stripFirst: strip))
                case .pdf: outs.append(try PDFEngine.writeMetadata(url, fields: fields, stripFirst: strip))
                case .video, .audio: outs.append(try await MediaEngine.writeMetadata(url, fields: fields, stripFirst: strip))
                default: throw ActionError.unsupported("Can't write metadata to this kind of file.")
                }
            }
            return .files(outs, mode: .edit)
        }
        ActionRunner.run(action, on: urls, inPlace: inPlace)
        close()
    }
}

struct MetadataEditorView: View {
    @ObservedObject var model: MetadataEditorModel
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if !model.found.isEmpty {
                    Section {
                        Label("This file currently has: \(model.found.joined(separator: ", "))", systemImage: "info.circle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Toggle("Remove all existing metadata first", isOn: $model.stripFirst)
                } footer: {
                    Text(model.stripFirst ? "Camera, software, location and old tags are wiped; only what you enter below is written."
                                          : "Your fields are added on top of what's already in the file.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Fields") {
                    TextField("Title", text: $model.title)
                    TextField(model.kind == .audio ? "Artist" : "Author", text: $model.author)
                    TextField("Copyright", text: $model.copyright)
                    TextField("Description", text: $model.description, axis: .vertical).lineLimit(2...4)
                    if model.supportsKeywords {
                        TextField("Keywords (comma separated)", text: $model.keywords)
                    }
                    Toggle("Date", isOn: $model.setDate)
                    if model.setDate {
                        DatePicker("Taken / created", selection: $model.date)
                    }
                }
                if model.supportsLocation {
                    Section("Location") {
                        Picker("GPS", selection: $model.location) {
                            ForEach(MetadataEditorModel.LocationChoice.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        if model.location == .set {
                            HStack {
                                TextField("Latitude", text: $model.latitude)
                                TextField("Longitude", text: $model.longitude)
                            }
                        }
                    }
                }
                Section {
                    Toggle("Save into the original file (off: save a copy next to it)", isOn: $model.saveInPlace)
                }
            }
            .formStyle(.grouped)

            HStack {
                Text(model.urls.count == 1 ? model.urls[0].lastPathComponent : "\(model.urls.count) files")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Save") { model.save(close: close) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.saving)
            }
            .padding(14)
        }
        .frame(width: 480)
        .frame(minHeight: 520)
    }
}
