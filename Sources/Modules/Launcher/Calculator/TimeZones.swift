import Foundation

/// Resolves city, country and abbreviation names to time zones.
enum TimeZones {
    static let aliases: [String: String] = [
        "delhi": "Asia/Kolkata", "new delhi": "Asia/Kolkata", "mumbai": "Asia/Kolkata", "bombay": "Asia/Kolkata",
        "bangalore": "Asia/Kolkata", "bengaluru": "Asia/Kolkata", "chennai": "Asia/Kolkata", "hyderabad": "Asia/Kolkata",
        "pune": "Asia/Kolkata", "india": "Asia/Kolkata", "ist": "Asia/Kolkata", "calcutta": "Asia/Kolkata",
        "bali": "Asia/Makassar", "denpasar": "Asia/Makassar", "ubud": "Asia/Makassar", "canggu": "Asia/Makassar", "wita": "Asia/Makassar",
        "jakarta": "Asia/Jakarta", "indonesia": "Asia/Jakarta", "wib": "Asia/Jakarta",
        "new york": "America/New_York", "nyc": "America/New_York", "ny": "America/New_York", "boston": "America/New_York",
        "miami": "America/New_York", "washington": "America/New_York", "dc": "America/New_York", "est": "America/New_York",
        "edt": "America/New_York", "eastern": "America/New_York", "atlanta": "America/New_York",
        "san francisco": "America/Los_Angeles", "sf": "America/Los_Angeles", "la": "America/Los_Angeles",
        "seattle": "America/Los_Angeles", "pst": "America/Los_Angeles", "pdt": "America/Los_Angeles",
        "pacific": "America/Los_Angeles", "silicon valley": "America/Los_Angeles", "california": "America/Los_Angeles",
        "chicago": "America/Chicago", "cst": "America/Chicago", "cdt": "America/Chicago", "central": "America/Chicago",
        "dallas": "America/Chicago", "austin": "America/Chicago", "houston": "America/Chicago",
        "denver": "America/Denver", "mst": "America/Denver", "mdt": "America/Denver", "mountain": "America/Denver",
        "uk": "Europe/London", "england": "Europe/London", "britain": "Europe/London", "bst": "Europe/London",
        "germany": "Europe/Berlin", "france": "Europe/Paris", "spain": "Europe/Madrid", "italy": "Europe/Rome",
        "netherlands": "Europe/Amsterdam", "cet": "Europe/Paris", "cest": "Europe/Paris",
        "japan": "Asia/Tokyo", "jst": "Asia/Tokyo", "china": "Asia/Shanghai", "beijing": "Asia/Shanghai",
        "korea": "Asia/Seoul", "uae": "Asia/Dubai", "abu dhabi": "Asia/Dubai", "australia": "Australia/Sydney",
        "aest": "Australia/Sydney", "melbourne": "Australia/Melbourne", "nz": "Pacific/Auckland",
        "new zealand": "Pacific/Auckland", "canada": "America/Toronto", "brazil": "America/Sao_Paulo",
        "russia": "Europe/Moscow", "thailand": "Asia/Bangkok", "vietnam": "Asia/Ho_Chi_Minh", "hanoi": "Asia/Bangkok",
        "philippines": "Asia/Manila", "malaysia": "Asia/Kuala_Lumpur", "pakistan": "Asia/Karachi",
        "bangladesh": "Asia/Dhaka", "nepal": "Asia/Kathmandu", "sri lanka": "Asia/Colombo", "egypt": "Africa/Cairo",
        "kenya": "Africa/Nairobi", "nigeria": "Africa/Lagos", "south africa": "Africa/Johannesburg",
        "saudi arabia": "Asia/Riyadh", "israel": "Asia/Jerusalem", "turkey": "Europe/Istanbul", "mexico": "America/Mexico_City",
        "hawaii": "Pacific/Honolulu", "hst": "Pacific/Honolulu", "utc": "UTC", "gmt": "GMT", "zulu": "UTC",
    ]

    /// "kolkata" → Asia/Kolkata, "los angeles" → America/Los_Angeles, built from the system list.
    private static let cityIndex: [String: String] = {
        var out: [String: String] = [:]
        for id in TimeZone.knownTimeZoneIdentifiers {
            guard let city = id.split(separator: "/").last else { continue }
            out[city.replacingOccurrences(of: "_", with: " ").lowercased()] = id
        }
        return out
    }()

    static func resolve(_ name: String) -> TimeZone? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "the ", with: "")
        guard !key.isEmpty else { return nil }
        if key == "local" || key == "here" || key == "my time" { return .current }
        if let id = aliases[key] ?? cityIndex[key], let tz = TimeZone(identifier: id) { return tz }
        if key.count <= 5, let tz = TimeZone(abbreviation: key.uppercased()) { return tz }
        // "utc+5:30", "gmt-3"
        let m = key.range(of: #"^(utc|gmt)\s*([+-])\s*(\d{1,2})(?::?(\d{2}))?$"#, options: .regularExpression)
        if m != nil {
            let parts = key.replacingOccurrences(of: "utc", with: "").replacingOccurrences(of: "gmt", with: "")
                .trimmingCharacters(in: .whitespaces)
            let sign = parts.hasPrefix("-") ? -1 : 1
            let nums = parts.dropFirst().split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            let secs = sign * ((nums.first ?? 0) * 3600 + (nums.count > 1 ? nums[1] * 60 : 0))
            return TimeZone(secondsFromGMT: secs)
        }
        return nil
    }

    static func displayName(_ tz: TimeZone, for query: String) -> String {
        let city = tz.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? tz.identifier
        let q = query.trimmingCharacters(in: .whitespaces)
        // Keep what the user typed when it's a city/country alias ("Bali"), not an abbreviation.
        if q.count > 3, aliases[q.lowercased()] != nil { return q.capitalized }
        return city
    }

    /// "GMT+5:30"
    static func offsetString(_ tz: TimeZone, at date: Date) -> String {
        let secs = tz.secondsFromGMT(for: date)
        let sign = secs >= 0 ? "+" : "-"
        let h = abs(secs) / 3600, m = (abs(secs) % 3600) / 60
        return m == 0 ? "GMT\(sign)\(h)" : "GMT\(sign)\(h):\(String(format: "%02d", m))"
    }

    /// "2h 30m ahead", "same time"
    static func relative(_ tz: TimeZone, to other: TimeZone, at date: Date) -> String {
        let diff = tz.secondsFromGMT(for: date) - other.secondsFromGMT(for: date)
        if diff == 0 { return "same time as here" }
        let h = abs(diff) / 3600, m = (abs(diff) % 3600) / 60
        let amount = m == 0 ? "\(h)h" : "\(h)h \(m)m"
        return diff > 0 ? "\(amount) ahead" : "\(amount) behind"
    }

    /// Parses "3pm", "3:30 pm", "15:00", "noon", "midnight" into hour and minute.
    static func parseClock(_ s: String) -> (hour: Int, minute: Int)? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ".", with: "")
        if t == "noon" || t == "midday" { return (12, 0) }
        if t == "midnight" { return (0, 0) }
        guard let r = t.range(of: #"^(\d{1,2})(?::(\d{2}))?\s*(am|pm|a|p)?$"#, options: .regularExpression),
              r == t.startIndex..<t.endIndex else { return nil }
        let isPM = t.hasSuffix("pm") || t.hasSuffix("p")
        let isAM = t.hasSuffix("am") || t.hasSuffix("a")
        let digits = t.trimmingCharacters(in: CharacterSet(charactersIn: "apm ")).split(separator: ":")
        guard var h = Int(digits[0]) else { return nil }
        let m = digits.count > 1 ? Int(digits[1]) ?? 0 : 0
        // A bare number without am/pm or minutes isn't a time ("3 london" is ambiguous).
        if !isAM, !isPM, digits.count == 1 { return nil }
        if isPM, h < 12 { h += 12 }
        if isAM, h == 12 { h = 0 }
        guard (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return (h, m)
    }
}
