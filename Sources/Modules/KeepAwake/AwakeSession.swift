import Foundation

/// What a keep-awake session lasts for.
enum AwakeSessionKind: Codable, Equatable {
    case indefinite
    case duration(TimeInterval)
    case until(Date)
    case whileApp(bundleID: String, name: String)
    case whileDownloading(path: String)
    /// Started by a trigger; ends when the trigger stops matching.
    case trigger(id: UUID, name: String)

    var isTrigger: Bool { if case .trigger = self { return true }; return false }
}

struct AwakeSession: Equatable {
    var kind: AwakeSessionKind
    var started: Date
    var allowDisplaySleep: Bool

    /// When it ends by itself, if it has a fixed end.
    var endsAt: Date? {
        switch kind {
        case .duration(let d): return started.addingTimeInterval(d)
        case .until(let date): return date
        default: return nil
        }
    }

    func remaining(at now: Date = Date()) -> TimeInterval? {
        endsAt.map { max(0, $0.timeIntervalSince(now)) }
    }

    /// "for 1 h 20 min more", "until Safari quits", …
    func summary(at now: Date = Date()) -> String {
        switch kind {
        case .indefinite: return "Indefinitely"
        case .duration, .until:
            guard let left = remaining(at: now) else { return "" }
            return "\(AwakeFormat.duration(left)) left"
        case .whileApp(_, let name): return "While \(name) is running"
        case .whileDownloading(let path): return "While \((path as NSString).lastPathComponent) downloads"
        case .trigger(_, let name): return "Trigger: \(name)"
        }
    }
}

enum AwakeFormat {
    /// 5400 → "1 h 30 min", 59 → "59 s".
    static func duration(_ t: TimeInterval) -> String {
        let total = Int(t.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return m > 0 ? "\(h) h \(m) min" : "\(h) h" }
        if m > 0 { return "\(m) min" }
        return "\(s) s"
    }

    /// The short form for the menu bar: "1:05:09" or "4:59".
    static func clock(_ t: TimeInterval) -> String {
        let total = max(0, Int(t.rounded(.up)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func title(for seconds: TimeInterval) -> String {
        let m = Int(seconds / 60)
        if m < 60 { return "\(m) minutes" }
        let h = Double(m) / 60
        return h == 1 ? "1 hour" : (h == h.rounded() ? "\(Int(h)) hours" : String(format: "%.1f hours", h))
    }
}

/// Understands what people type in the launcher: "2h", "90 min", "1h30m",
/// "until 5pm", "until 17:30", "forever".
enum AwakeParser {
    static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> AwakeSessionKind? {
        let s = text.lowercased().trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        if ["indefinitely", "forever", "on", "always"].contains(s) { return .indefinite }
        if s.hasPrefix("until ") || s.hasPrefix("till ") || s.hasPrefix("til ") {
            let rest = String(s.drop(while: { $0 != " " }).dropFirst())
            return time(rest, now: now, calendar: calendar).map(AwakeSessionKind.until)
        }
        let body = s.hasPrefix("for ") ? String(s.dropFirst(4)) : s
        return duration(body).map(AwakeSessionKind.duration)
    }

    /// "1h30m", "2 hours", "45", "1.5h" → seconds. A bare number is minutes.
    static func duration(_ s: String) -> TimeInterval? {
        let units: [(String, Double)] = [("hours", 3600), ("hour", 3600), ("hrs", 3600), ("hr", 3600), ("h", 3600),
                                         ("minutes", 60), ("minute", 60), ("mins", 60), ("min", 60), ("m", 60),
                                         ("seconds", 1), ("second", 1), ("secs", 1), ("sec", 1), ("s", 1)]
        var rest = s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "and", with: "")
        if let n = Double(rest), n > 0 { return n * 60 }
        var total: Double = 0
        var matched = false
        while !rest.isEmpty {
            let number = rest.prefix { $0.isNumber || $0 == "." }
            guard let value = Double(number), !number.isEmpty else { return nil }
            rest.removeFirst(number.count)
            guard let unit = units.first(where: { rest.hasPrefix($0.0) }) else { return nil }
            rest.removeFirst(unit.0.count)
            total += value * unit.1
            matched = true
        }
        return matched && total > 0 ? total : nil
    }

    /// "5pm", "5:30 pm", "17:30", "noon", "midnight" → the next such time.
    static func time(_ s: String, now: Date, calendar: Calendar) -> Date? {
        var t = s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ".", with: "")
        var hour: Int, minute = 0
        if t == "noon" { hour = 12 }
        else if t == "midnight" { hour = 0 }
        else {
            var pm: Bool?
            if t.hasSuffix("am") { pm = false; t.removeLast(2) } else if t.hasSuffix("pm") { pm = true; t.removeLast(2) }
            let parts = t.split(separator: ":")
            guard (1...2).contains(parts.count), let h = Int(parts[0]) else { return nil }
            hour = h
            if parts.count == 2 { guard let m = Int(parts[1]), (0..<60).contains(m) else { return nil }; minute = m }
            if let pm {
                guard (1...12).contains(hour) else { return nil }
                hour = hour % 12 + (pm ? 12 : 0)
            }
            guard (0..<24).contains(hour) else { return nil }
        }
        var c = calendar.dateComponents([.year, .month, .day], from: now)
        c.hour = hour; c.minute = minute; c.second = 0
        guard var date = calendar.date(from: c) else { return nil }
        if date <= now { date = calendar.date(byAdding: .day, value: 1, to: date) ?? date }
        return date
    }
}
