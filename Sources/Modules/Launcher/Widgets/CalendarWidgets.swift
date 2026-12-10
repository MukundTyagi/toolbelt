import AppKit
import EventKit
import SwiftUI

/// Shared EventKit access. Uses whatever accounts are set up in macOS Calendar.
@MainActor
final class CalendarService: ObservableObject {
    static let shared = CalendarService()
    let store = EKEventStore()
    @Published private(set) var revision = 0

    private init() {
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.revision += 1 }
        }
    }

    var isAuthorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    var isDenied: Bool {
        let s = EKEventStore.authorizationStatus(for: .event)
        return s == .denied || s == .restricted
    }

    func requestAccess(completion: @escaping (Bool) -> Void) {
        if isDenied {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
            completion(false)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        store.requestFullAccessToEvents { granted, _ in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    func events(from start: Date, to end: Date) -> [EKEvent] {
        guard isAuthorized else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { $0.status != .canceled }
            .sorted { ($0.isAllDay ? 0 : 1, $0.startDate) < ($1.isAllDay ? 0 : 1, $1.startDate) }
    }

    /// Remaining events today, for the launcher's empty state.
    func todayItems() -> [SearchItem] {
        guard isAuthorized else { return [] }
        let now = Date()
        let end = Calendar.current.startOfDay(for: now).addingTimeInterval(86400)
        return events(from: now, to: end).filter { !$0.isAllDay }.prefix(4).map { e in
            SearchItem(id: "event:" + (e.eventIdentifier ?? UUID().uuidString), title: e.title ?? "Event",
                       subtitle: Self.timeRange(e), icon: .symbol("calendar", Color(nsColor: e.calendar.color)), kind: .event,
                       actions: Self.actions(for: e))
        }
    }

    static func timeRange(_ e: EKEvent) -> String {
        if e.isAllDay { return "All day" }
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return "\(f.string(from: e.startDate)) – \(f.string(from: e.endDate))"
    }

    static let meetingPattern = #"https?://[^\s<>"']*(zoom\.us|meet\.google\.com|teams\.microsoft\.com|teams\.live\.com|webex\.com|whereby\.com|facetime\.apple\.com|chime\.aws|gotomeeting\.com|meet\.jit\.si)[^\s<>"']*"#

    static func meetingURL(_ e: EKEvent) -> URL? {
        let haystack = [e.url?.absoluteString, e.location, e.notes].compactMap { $0 }.joined(separator: "\n")
        guard let m = haystack.firstMatch(meetingPattern) else { return nil }
        return URL(string: m[0])
    }

    static func open(_ e: EKEvent) {
        if let id = e.calendarItemExternalIdentifier?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "ical://ekevent/\(id)?method=show&options=more") {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
        }
    }

    static func actions(for e: EKEvent) -> [LauncherAction] {
        var list: [LauncherAction] = []
        if let url = meetingURL(e) {
            list.append(LauncherAction("Join Meeting", symbol: "video") { _ in NSWorkspace.shared.open(url) })
        }
        list.append(LauncherAction("Open in Calendar", symbol: "calendar", shortcut: list.isEmpty ? nil : .cmdReturn) { _ in open(e) })
        if let url = meetingURL(e) {
            list.append(LauncherAction("Copy Meeting Link", symbol: "link", shortcut: .cmdShift("c")) { c in c.copyToClipboard(url.absoluteString, label: "Meeting link") })
        }
        return list
    }

    /// "in 12 min", "now", "in 2 h 5 min", "tomorrow 9:00"
    static func relative(_ e: EKEvent, now: Date = Date()) -> String {
        if e.startDate <= now && e.endDate > now { return "Now" }
        let mins = Int(e.startDate.timeIntervalSince(now) / 60)
        if mins < 60 { return "in \(max(1, mins)) min" }
        if Calendar.current.isDate(e.startDate, inSameDayAs: now) {
            let h = mins / 60, m = mins % 60
            return m == 0 ? "in \(h) h" : "in \(h) h \(m) min"
        }
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInTomorrow(e.startDate) ? "'Tomorrow' j:mm" : "EEE j:mm"
        f.setLocalizedDateFormatFromTemplate(Calendar.current.isDateInTomorrow(e.startDate) ? "jmm" : "EEEjmm")
        return (Calendar.current.isDateInTomorrow(e.startDate) ? "Tomorrow " : "") + f.string(from: e.startDate)
    }
}

/// Upcoming events grouped by day.
final class ScheduleWidget: LauncherWidget {
    private var events: [EKEvent] = []

    init() { super.init(id: "schedule", title: "My Schedule", symbol: "calendar") }
    override var refreshInterval: TimeInterval { 60 }
    override var primaryTitle: String { CalendarService.shared.isAuthorized ? "Open Calendar" : "Allow Calendar Access" }

    override func refresh() async {
        let cal = CalendarService.shared
        guard cal.isAuthorized else {
            template = .empty(symbol: "calendar.badge.lock", message: "See your next events", hint: "Press ↵ to allow Calendar access")
            return
        }
        let now = Date()
        let end = Calendar.current.startOfDay(for: now).addingTimeInterval(2 * 86400)
        events = cal.events(from: now, to: end)
        guard !events.isEmpty else {
            template = .empty(symbol: "checkmark.circle", message: "Nothing scheduled", hint: "Today and tomorrow are clear")
            return
        }
        var items: [WItem] = []
        var lastDay: Date?
        for e in events {
            let day = Calendar.current.startOfDay(for: e.startDate < now ? now : e.startDate)
            if day != lastDay {
                items.append(WItem(id: "h\(day.timeIntervalSince1970)", title: Calendar.current.isDateInToday(day) ? "Today" : "Tomorrow", isHeader: true))
                lastDay = day
            }
            items.append(WItem(id: e.eventIdentifier ?? UUID().uuidString, title: e.title ?? "Event",
                               subtitle: CalendarService.timeRange(e), color: Color(nsColor: e.calendar.color)))
        }
        template = .list(items, tiles: false)
    }

    override func primary(_ c: LauncherController) {
        if CalendarService.shared.isAuthorized {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
        } else {
            c.stayOpen()
            CalendarService.shared.requestAccess { [weak self] _ in self?.refreshIfNeeded(force: true); c.show() }
        }
    }

    override func activateItem(_ index: Int, _ c: LauncherController) -> Bool {
        guard let e = events[safe: index] else { return false }
        CalendarService.open(e)
        return true
    }

    override func actions(_ c: LauncherController) -> [LauncherAction] {
        let joinable = events.first { CalendarService.meetingURL($0) != nil }
        var list: [LauncherAction] = []
        if let joinable, let url = CalendarService.meetingURL(joinable) {
            list.append(LauncherAction("Join \(joinable.title ?? "Meeting")", symbol: "video", shortcut: .cmd("j")) { _ in NSWorkspace.shared.open(url) })
        }
        list.append(LauncherAction("Refresh", symbol: "arrow.clockwise", shortcut: .cmd("r")) { [weak self] c in c.stayOpen(); self?.refreshIfNeeded(force: true) })
        return list
    }
}

/// The next event with a Join button when it has a meeting link.
final class NextEventWidget: LauncherWidget {
    private var event: EKEvent?

    init() { super.init(id: "next-event", title: "Next Event", symbol: "clock") }
    override var refreshInterval: TimeInterval { 30 }
    override var primaryTitle: String {
        if !CalendarService.shared.isAuthorized { return "Allow Calendar Access" }
        if let e = event, CalendarService.meetingURL(e) != nil { return "Join Meeting" }
        return "Open in Calendar"
    }

    override func refresh() async {
        let cal = CalendarService.shared
        guard cal.isAuthorized else {
            template = .empty(symbol: "calendar.badge.lock", message: "Your next meeting", hint: "Press ↵ to allow Calendar access")
            return
        }
        let now = Date()
        event = cal.events(from: now, to: now.addingTimeInterval(7 * 86400)).first { !$0.isAllDay }
        guard let e = event else {
            template = .empty(symbol: "sun.max", message: "No upcoming events", hint: "Nothing in the next 7 days")
            return
        }
        let join = CalendarService.meetingURL(e) != nil
        template = .status(WStatus(symbol: join ? "video.fill" : "calendar", color: Color(nsColor: e.calendar.color),
                                   headline: CalendarService.relative(e), title: e.title ?? "Event",
                                   subtitle: CalendarService.timeRange(e) + (join ? " · Join ↵" : "")))
    }

    override func primary(_ c: LauncherController) {
        guard CalendarService.shared.isAuthorized else {
            c.stayOpen()
            CalendarService.shared.requestAccess { [weak self] _ in self?.refreshIfNeeded(force: true); c.show() }
            return
        }
        guard let e = event else { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app")); return }
        if let url = CalendarService.meetingURL(e) { NSWorkspace.shared.open(url) } else { CalendarService.open(e) }
    }

    override func actions(_ c: LauncherController) -> [LauncherAction] {
        guard let e = event else { return [] }
        return CalendarService.actions(for: e).filter { $0.title != primaryTitle }
    }
}
