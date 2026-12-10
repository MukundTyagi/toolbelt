import AppKit
import SwiftUI

/// A widget fed by a script: the script prints one JSON object describing a card.
///
///     {"template": "list", "items": [{"title": "…", "subtitle": "…", "accessory": "…", "symbol": "star", "url": "https://…"}]}
///     {"template": "stats", "stats": [{"label": "CPU", "value": "42%", "fraction": 0.42, "color": "#34C759"}]}
///     {"template": "status", "symbol": "cloud.sun", "headline": "21°", "title": "Lisbon", "subtitle": "Clear"}
///     {"template": "chart", "title": "Visitors", "value": "1,204", "points": [3, 5, 4, 8]}
///     {"template": "empty", "message": "All done", "hint": "Nothing to review"}
///
/// Optional keys: "open" (URL for ↵), "tiles": true for list tiles.
final class ScriptWidget: LauncherWidget {
    let command: ScriptCommand
    private var urls: [String] = []
    private var openURL: String?
    private var lastError: String?

    init(_ cmd: ScriptCommand) {
        command = cmd
        super.init(id: "script:" + cmd.path, title: cmd.title, symbol: cmd.icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil ? $0 : nil } ?? "terminal")
    }

    override var refreshInterval: TimeInterval { command.refreshTime ?? 300 }
    override var primaryTitle: String { openURL != nil ? "Open" : "Refresh" }

    override func refresh() async {
        let cmd = command
        let result = await Task.detached(priority: .utility) { ScriptRunner.run(cmd, arguments: [], timeout: 20) }.value
        template = Self.parse(result.output, status: result.status, error: result.error, into: self)
    }

    static func parse(_ output: String, status: Int32, error: String, into w: ScriptWidget?) -> WidgetTemplate {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard status == 0 else {
            return .empty(symbol: "exclamationmark.triangle", message: "Script failed (\(status))", hint: String(error.prefix(80)))
        }
        guard let data = trimmed.data(using: .utf8), let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .empty(symbol: "curlybraces", message: "The script didn't print JSON", hint: String(trimmed.prefix(60)))
        }
        func color(_ v: Any?) -> Color? { (v as? String).flatMap(ColorParser.parse).map { Color(nsColor: $0) } }
        w?.openURL = obj["open"] as? String
        switch obj["template"] as? String ?? "list" {
        case "stats":
            let stats = (obj["stats"] as? [[String: Any]] ?? []).prefix(4).enumerated().map { i, s in
                WStat(id: "\(i)", label: s["label"] as? String ?? "", value: "\(s["value"] ?? "")",
                      fraction: (s["fraction"] as? Double) ?? (s["fraction"] as? Int).map(Double.init), color: color(s["color"]) ?? .accentColor)
            }
            return .stats(Array(stats))
        case "status":
            return .status(WStatus(symbol: obj["symbol"] as? String ?? "info.circle", color: color(obj["color"]) ?? .primary,
                                   headline: "\(obj["headline"] ?? "")", title: obj["title"] as? String ?? "", subtitle: obj["subtitle"] as? String ?? ""))
        case "chart":
            let points = (obj["points"] as? [Any] ?? []).prefix(120).compactMap { ($0 as? Double) ?? ($0 as? Int).map(Double.init) }
            return .chart(WChart(title: obj["title"] as? String ?? "", value: "\(obj["value"] ?? "")", points: points, color: color(obj["color"]) ?? .blue))
        case "empty":
            return .empty(symbol: obj["symbol"] as? String ?? "tray", message: obj["message"] as? String ?? "Nothing here", hint: obj["hint"] as? String)
        default:
            let items = (obj["items"] as? [[String: Any]] ?? []).prefix(12)
            w?.urls = items.map { $0["url"] as? String ?? "" }
            if items.isEmpty { return .empty(symbol: "tray", message: obj["message"] as? String ?? "Nothing here", hint: nil) }
            return .list(items.enumerated().map { i, it in
                WItem(id: "\(i)", title: it["title"] as? String ?? "", subtitle: it["subtitle"] as? String ?? "",
                      accessory: it["accessory"] as? String ?? "", color: color(it["color"]), symbol: it["symbol"] as? String,
                      isHeader: it["header"] as? Bool ?? false)
            }, tiles: obj["tiles"] as? Bool ?? false)
        }
    }

    override func primary(_ c: LauncherController) {
        if let s = openURL, let u = URL(string: s) { NSWorkspace.shared.open(u); c.hide() } else { refreshIfNeeded(force: true) }
    }

    override func activateItem(_ index: Int, _ c: LauncherController) -> Bool {
        guard let s = urls[safe: index], !s.isEmpty, let u = URL(string: s) else { return false }
        NSWorkspace.shared.open(u)
        c.hide()
        return true
    }

    override func actions(_ c: LauncherController) -> [LauncherAction] {
        [LauncherAction("Refresh", symbol: "arrow.clockwise", shortcut: .cmd("r")) { _ in self.refreshIfNeeded(force: true) },
         LauncherAction("Edit Script", symbol: "pencil", shortcut: .cmd("e")) { c in NSWorkspace.shared.open(URL(fileURLWithPath: self.command.path)); c.hide() }]
    }
}

/// What AI has cost this month, with a daily chart.
final class AIUsageWidget: LauncherWidget {
    init() { super.init(id: "ai-usage", title: "AI Usage", symbol: "chart.bar.xaxis") }
    override var refreshInterval: TimeInterval { 30 }
    override var primaryTitle: String { "Open AI Settings" }

    override func refresh() async {
        let cal = Calendar.current
        let month = AIUsage.totals(since: cal.date(from: cal.dateComponents([.year, .month], from: Date()))!)
        let today = AIUsage.totals(since: cal.startOfDay(for: Date()))
        if month.requests == 0 {
            template = .empty(symbol: "sparkles", message: "No AI requests this month", hint: "Tab asks AI from the launcher")
            return
        }
        let money: (Double) -> String = { v in v < 0.01 && v > 0 ? "<$0.01" : String(format: "$%.2f", v) }
        template = .chart(WChart(title: "\(money(today.cost)) today · \(month.requests) requests", value: money(month.cost) + " this month",
                                 points: AIUsage.daily(days: 14), color: .purple))
    }

    override func primary(_ c: LauncherController) { c.hooks.openSettings("launcher"); c.hide() }
}

/// Recent AI chats; ⌘1–3 reopens one.
final class AIChatsWidget: LauncherWidget {
    private var chats: [AIChat] = []
    init() { super.init(id: "ai-chats", title: "AI Chats", symbol: "bubble.left.and.bubble.right") }
    override var refreshInterval: TimeInterval { 10 }
    override var primaryTitle: String { "Open AI Chat" }

    override func refresh() async {
        chats = Array(ChatStore.chats(limit: 3))
        if chats.isEmpty {
            template = .empty(symbol: "bubble.left.and.bubble.right", message: "No chats yet", hint: "↵ to start one")
            return
        }
        template = .list(chats.enumerated().map { i, c in
            WItem(id: "\(c.id)", title: c.title, subtitle: c.updated.formatted(.relative(presentation: .named)), accessory: "⌘\(i + 1)",
                  symbol: c.pinned ? "pin.fill" : "bubble.left")
        }, tiles: false)
    }

    override func primary(_ c: LauncherController) { c.hide(); AIChatWindow.shared.open() }

    override func activateItem(_ index: Int, _ c: LauncherController) -> Bool {
        guard let chat = chats[safe: index] else { return false }
        c.hide(); AIChatWindow.shared.open(chat: chat.id)
        return true
    }

    override func actions(_ c: LauncherController) -> [LauncherAction] {
        [LauncherAction("New Chat", symbol: "square.and.pencil", shortcut: .cmd("n")) { c in
            c.hide(); AIChatWindow.shared.open(); AIChatWindow.shared.session.load(nil)
        }]
    }
}
