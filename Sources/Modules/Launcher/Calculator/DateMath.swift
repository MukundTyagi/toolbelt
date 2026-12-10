import Foundation

/// "days until 25 dec", "today + 3 weeks", "in 10 days", "days since 1 jan 2024".
enum DateMath {
    static func parseDate(_ text: String, now: Date, calendar: Calendar = .current, preferFuture: Bool = true) -> Date? {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        let today = calendar.startOfDay(for: now)
        switch t {
        case "today", "now": return today
        case "tomorrow": return calendar.date(byAdding: .day, value: 1, to: today)
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: today)
        case "christmas", "xmas": return nextOccurrence(month: 12, day: 25, now: today, calendar: calendar)
        case "new year", "new years", "new year's", "new year's day": return nextOccurrence(month: 1, day: 1, now: today, calendar: calendar, strictlyAfter: true)
        default: break
        }
        // Weekday names: next occurrence.
        let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        let bare = t.replacingOccurrences(of: "next ", with: "")
        if let i = weekdays.firstIndex(where: { $0 == bare || $0.prefix(3) == bare }) {
            var comps = DateComponents(); comps.weekday = i + 1
            return calendar.nextDate(after: today, matching: comps, matchingPolicy: .nextTime)
        }
        let withYear = ["yyyy-MM-dd", "d MMM yyyy", "d MMMM yyyy", "MMM d yyyy", "MMMM d yyyy", "MMM d, yyyy", "MMMM d, yyyy",
                        "d/M/yyyy", "d.M.yyyy", "d-M-yyyy"]
        let noYear = ["d MMM", "d MMMM", "MMM d", "MMMM d", "d/M"]
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.isLenient = false
        let cleaned = t.replacingOccurrences(of: #"(\d)(st|nd|rd|th)\b"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: " of ", with: " ")
        for fmt in withYear {
            f.dateFormat = fmt
            if let d = f.date(from: cleaned) { return d }
        }
        for fmt in noYear {
            f.dateFormat = fmt
            if let d = f.date(from: cleaned) {
                let c = calendar.dateComponents([.month, .day], from: d)
                guard let month = c.month, let day = c.day else { continue }
                if preferFuture { return nextOccurrence(month: month, day: day, now: today, calendar: calendar) }
                var comps = calendar.dateComponents([.year], from: today)
                comps.month = month; comps.day = day
                let thisYear = calendar.date(from: comps)!
                return thisYear > today ? calendar.date(byAdding: .year, value: -1, to: thisYear) : thisYear
            }
        }
        return nil
    }

    static func nextOccurrence(month: Int, day: Int, now: Date, calendar: Calendar, strictlyAfter: Bool = false) -> Date? {
        var comps = calendar.dateComponents([.year], from: now)
        comps.month = month; comps.day = day
        guard let d = calendar.date(from: comps) else { return nil }
        if d < now || (strictlyAfter && d == now) { return calendar.date(byAdding: .year, value: 1, to: d) }
        return d
    }

    static func component(for unit: String) -> Calendar.Component? {
        switch unit.lowercased() {
        case "d", "day", "days": return .day
        case "w", "wk", "wks", "week", "weeks": return .weekOfYear
        case "m", "mo", "month", "months": return .month
        case "y", "yr", "yrs", "year", "years": return .year
        case "h", "hr", "hrs", "hour", "hours": return .hour
        case "min", "mins", "minute", "minutes": return .minute
        default: return nil
        }
    }

    enum Answer {
        case date(Date, hasTime: Bool)
        case days(Int, Date)
    }

    static func evaluate(_ input: String, now: Date, calendar: Calendar = .current) -> Answer? {
        let t = input.trimmingCharacters(in: .whitespaces).lowercased()
        // days until / since
        if let r = t.range(of: #"^(how many )?(days|weeks) (until|till|til|to|before|since|from)\s+(.+)$"#, options: .regularExpression), r.lowerBound == t.startIndex {
            let words = t.components(separatedBy: " ")
            let since = t.contains(" since ") || t.contains(" from ")
            guard let kwIndex = words.firstIndex(where: { ["until", "till", "til", "to", "before", "since", "from"].contains($0) }) else { return nil }
            let rest = words[(kwIndex + 1)...].joined(separator: " ")
            guard let target = parseDate(rest, now: now, calendar: calendar, preferFuture: !since) else { return nil }
            let today = calendar.startOfDay(for: now)
            let days = calendar.dateComponents([.day], from: since ? target : today, to: since ? today : target).day ?? 0
            return .days(days, target)
        }
        // in 3 weeks / 3 weeks from now / 3 days ago
        if let m = t.firstMatch(#"^in (\d+) (\w+)$"#), let n = Int(m[1]), let c = component(for: m[2]) {
            return calendar.date(byAdding: c, value: n, to: now).map { .date($0, hasTime: c == .hour || c == .minute) }
        }
        if let m = t.firstMatch(#"^(\d+) (\w+) (from now|from today|later|ago)$"#), let n = Int(m[1]), let c = component(for: m[2]) {
            let sign = m[3] == "ago" ? -1 : 1
            return calendar.date(byAdding: c, value: sign * n, to: now).map { .date($0, hasTime: c == .hour || c == .minute) }
        }
        // today + 3 weeks - 2 days
        let pieces = t.firstMatch(#"^(.+?)\s*([+-].*)$"#)
        if let pieces, let base = parseDate(pieces[1], now: now, calendar: calendar, preferFuture: false) {
            var date = pieces[1] == "now" ? now : base
            var hasTime = pieces[1] == "now"
            var rest = pieces[2]
            var any = false
            while let m = rest.firstMatch(#"^\s*([+-])\s*(\d+)\s*([a-z]+)(.*)$"#) {
                guard let n = Int(m[2]), let c = component(for: m[3]) else { return nil }
                date = calendar.date(byAdding: c, value: m[1] == "-" ? -n : n, to: date) ?? date
                if c == .hour || c == .minute { hasTime = true }
                rest = m[4]
                any = true
            }
            guard any, rest.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return .date(date, hasTime: hasTime)
        }
        return nil
    }
}

extension String {
    /// Capture groups of the first regex match (index 0 = whole match).
    func firstMatch(_ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: self).map { String(self[$0]) } ?? ""
        }
    }
}
