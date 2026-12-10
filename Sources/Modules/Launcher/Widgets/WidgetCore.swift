import AppKit
import SwiftUI

/// Content a widget card can show. Built-in widgets and (later) script widgets
/// all describe themselves with these templates, so every card looks alike.
enum WidgetTemplate {
    case loading
    case empty(symbol: String, message: String, hint: String?)
    case status(WStatus)
    case list([WItem], tiles: Bool)
    case stats([WStat])
    case media(WMedia)
    case chart(WChart)
}

struct WTile: Identifiable { var id: String; var label: String; var symbol: String?; var value: String }

struct WStatus {
    var symbol: String
    var color: Color = .white
    var headline: String
    var title: String
    var subtitle: String = ""
    var tiles: [WTile] = []
}

struct WItem: Identifiable {
    var id: String
    var title: String
    var subtitle: String = ""
    var accessory: String = ""
    var color: Color? = nil
    var symbol: String? = nil
    /// A group heading row ("Today").
    var isHeader = false
}

struct WStat: Identifiable {
    var id: String
    var label: String
    var value: String
    var fraction: Double?
    var color: Color = .white
}

struct WMedia {
    var title: String
    var artist: String
    var app: String
    var appPath: String?
    var isPlaying: Bool
}

struct WChart {
    var title: String
    var value: String
    var points: [Double]
    var color: Color = .blue
}

/// A live card in the widget row. Subclasses fill `template` in `refresh()`.
@MainActor
class LauncherWidget: ObservableObject, Identifiable {
    let id: String
    let title: String
    let symbol: String
    @Published var template: WidgetTemplate = .loading
    @Published var lastRefresh: Date?
    private var refreshing = false

    init(id: String, title: String, symbol: String) {
        self.id = id
        self.title = title
        self.symbol = symbol
    }

    /// How often to refresh while the launcher is open.
    var refreshInterval: TimeInterval { 60 }
    /// What it does with ↵.
    var primaryTitle: String { "Open" }

    func refresh() async {}
    func primary(_ c: LauncherController) {}
    func actions(_ c: LauncherController) -> [LauncherAction] { [] }
    /// ⌘1–9 opens the nth item on the card.
    func activateItem(_ index: Int, _ c: LauncherController) -> Bool { false }
    /// Space on a focused card (media play/pause). Return true if handled.
    func space(_ c: LauncherController) -> Bool { false }
    /// One line for diagnostics.
    var summary: String { String(describing: template).prefix(160).description }

    func refreshIfNeeded(force: Bool = false) {
        guard !refreshing else { return }
        if !force, let last = lastRefresh, Date().timeIntervalSince(last) < refreshInterval { return }
        refreshing = true
        Task { @MainActor in
            await self.refresh()
            self.lastRefresh = Date()
            self.refreshing = false
        }
    }
}

/// Owns every available widget and the row's layout.
@MainActor
final class WidgetHost: ObservableObject {
    @Published private(set) var all: [LauncherWidget]
    @Published private(set) var layout: WidgetLayout { didSet { save() } }
    private var timer: Timer?
    private static let key = "launcher.widgets.layout"

    init(all: [LauncherWidget], defaultIDs: [String]) {
        self.all = all
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(WidgetLayout.self, from: data) {
            let known = Set(all.map(\.id))
            let ids = saved.ids.filter(known.contains)
            layout = WidgetLayout(ids: ids, spans: ids == saved.ids ? saved.spans : nil)
        } else {
            layout = WidgetLayout(ids: defaultIDs)
        }
    }

    var active: [LauncherWidget] { layout.ids.compactMap { id in all.first { $0.id == id } } }
    var inactive: [LauncherWidget] { all.filter { !layout.ids.contains($0.id) } }
    func widget(_ id: String) -> LauncherWidget? { all.first { $0.id == id } }

    private func save() {
        if let data = try? JSONEncoder().encode(layout) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    func add(_ id: String) -> Bool {
        var l = layout
        let ok = l.add(id)
        layout = l
        widget(id)?.refreshIfNeeded(force: true)
        return ok
    }
    func remove(_ id: String) { var l = layout; l.remove(id); layout = l }
    /// Swaps in the current script widgets, keeping existing cards (and their state) where the script is unchanged.
    func setScriptWidgets(_ widgets: [LauncherWidget]) {
        let old = Dictionary(all.filter { $0.id.hasPrefix("script:") }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let merged = widgets.map { old[$0.id] ?? $0 }
        all = all.filter { !$0.id.hasPrefix("script:") } + merged
        let known = Set(all.map(\.id))
        for id in layout.ids where !known.contains(id) { remove(id) }
    }

    func move(at i: Int, by o: Int) { var l = layout; l.move(at: i, by: o); layout = l }
    @discardableResult func resize(at i: Int, grow: Bool) -> Bool { var l = layout; let ok = l.resize(at: i, grow: grow); layout = l; return ok }

    /// Refresh stale cards now and keep ticking while the launcher is open.
    func startLive() {
        active.forEach { $0.refreshIfNeeded() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.active.forEach { $0.refreshIfNeeded() } }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func stopLive() {
        timer?.invalidate()
        timer = nil
    }
}
