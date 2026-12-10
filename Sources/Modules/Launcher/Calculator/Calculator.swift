import Foundation

/// Turns launcher input into an answer: arithmetic, unit and currency conversion,
/// time zones, date math and percentage helpers. Returns nil for anything that
/// isn't a calculation, so plain searches aren't cluttered.
enum Calculator {
    struct Answer: Equatable {
        /// What's shown big on the right.
        var output: String
        /// Small caption under the answer ("Rates from 9 Dec 2026", "Thursday").
        var detail: String
        /// What ↵ copies (no grouping separators).
        var copyValue: String
    }

    struct Environment {
        var now = Date()
        var calendar = Calendar.current
        var rates: CurrencyRates? = CurrencyService.shared.rates
        var localCurrency = CurrencyService.localCode
        var locale = Locale.current
        var timeZone = TimeZone.current
    }

    static func evaluate(_ raw: String, env: Environment = Environment()) -> Answer? {
        var input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.hasPrefix("=") { input.removeFirst() }
        input = input.trimmingCharacters(in: .whitespaces)
        guard input.count >= 2 || input.first?.isNumber == true else { return nil }
        let lower = input.lowercased()

        if let a = timeAnswer(lower, env: env) { return a }
        if let a = dateAnswer(lower, env: env) { return a }
        if let a = percentAnswer(lower, env: env) { return a }
        if let a = conversionAnswer(lower, env: env) { return a }
        if let a = bareQuantityAnswer(lower, env: env) { return a }

        guard let r = Expression.evaluate(lower), r.isCalculation || r.usedBaseLiteral else { return nil }
        return Answer(output: format(r.value, env: env), detail: words(r.value), copyValue: plain(r.value))
    }

    // MARK: - Numbers

    static func format(_ v: Double, env: Environment, maxFraction: Int = 10) -> String {
        if v != 0, abs(v) >= 1e15 || abs(v) < 1e-9 {
            return String(format: "%.6g", v).replacingOccurrences(of: "e+", with: "e")
        }
        let f = NumberFormatter()
        f.locale = env.locale
        f.numberStyle = .decimal
        f.maximumFractionDigits = abs(v) >= 1000 ? min(maxFraction, 4) : maxFraction
        f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: cleaned(v))) ?? plain(v)
    }

    static func plain(_ v: Double) -> String {
        let c = cleaned(v)
        if c == c.rounded(), abs(c) < 1e15 { return String(Int64(c)) }
        var s = String(format: "%.10f", c)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// Removes floating-point noise: 0.1 + 0.2 → 0.3.
    static func cleaned(_ v: Double) -> Double {
        guard v.isFinite, v != 0 else { return v }
        let digits = 12 - Int(floor(log10(abs(v))))
        guard digits > 0, digits < 300 else { return v }
        let scale = pow(10, Double(digits))
        return (v * scale).rounded() / scale
    }

    /// "1,234" → "one thousand two hundred thirty-four" for whole numbers (a nice check on big numbers).
    static func words(_ v: Double) -> String {
        guard v == v.rounded(), abs(v) >= 1000, abs(v) < 1e15 else { return "" }
        let f = NumberFormatter()
        f.numberStyle = .spellOut
        f.locale = Locale(identifier: "en")
        return f.string(from: NSNumber(value: v)) ?? ""
    }

    // MARK: - Percentages

    static func percentAnswer(_ s: String, env: Environment) -> Answer? {
        func num(_ t: String) -> Double? {
            let trimmed = t.trimmingCharacters(in: .whitespaces)
            if let d = Double(trimmed.replacingOccurrences(of: ",", with: "")) { return d }
            return Expression.evaluate(trimmed)?.value
        }
        // tip 18% on 64 / 18% tip on 64
        if let m = s.firstMatch(#"^(?:tip\s+)?([\d.]+)\s*%\s*(?:tip\s+)?(?:on|for)\s+(.+)$"#), s.contains("tip"),
           let p = num(m[1]), let base = num(m[2]) {
            let tip = base * p / 100
            return Answer(output: format(tip, env: env, maxFraction: 2),
                          detail: "Tip · total \(format(base + tip, env: env, maxFraction: 2))", copyValue: plain(cleaned(tip)))
        }
        // 20% off 80
        if let m = s.firstMatch(#"^([\d.]+)\s*%\s*off\s+(.+)$"#), let p = num(m[1]), let base = num(m[2]) {
            let result = base * (1 - p / 100)
            return Answer(output: format(result, env: env), detail: "You save \(format(base - result, env: env))", copyValue: plain(result))
        }
        // 15% of 200
        if let m = s.firstMatch(#"^([\d.]+)\s*%\s*of\s+(.+)$"#), let p = num(m[1]), let base = num(m[2]) {
            let result = base * p / 100
            return Answer(output: format(result, env: env), detail: "", copyValue: plain(result))
        }
        // 30 is what % of 120 / 30 as % of 120 / 30 of 120 in %
        if let m = s.firstMatch(#"^(.+?)\s+(?:is what\s*%|is what percent|as\s*%|as a percent(?:age)?)\s+of\s+(.+)$"#),
           let a = num(m[1]), let b = num(m[2]), b != 0 {
            let result = a / b * 100
            return Answer(output: format(result, env: env, maxFraction: 2) + "%", detail: "", copyValue: plain(cleaned(result)) + "%")
        }
        // 50 to 75 change / % change from 50 to 75
        if let m = s.firstMatch(#"^(?:%|percent(?:age)?)?\s*change (?:from )?(.+?) to (.+)$"#), let a = num(m[1]), let b = num(m[2]), a != 0 {
            let result = (b - a) / abs(a) * 100
            return Answer(output: (result >= 0 ? "+" : "") + format(result, env: env, maxFraction: 2) + "%", detail: "Change", copyValue: plain(cleaned(result)) + "%")
        }
        return nil
    }

    // MARK: - Units, currency and number bases

    enum Target {
        case unit(Units.Entry)
        case currency(String)
        case base(Int, String)
    }

    static func parseTarget(_ s: String, env: Environment) -> Target? {
        let t = s.trimmingCharacters(in: .whitespaces)
        switch t {
        case "hex", "hexadecimal", "base16", "base 16": return .base(16, "Hexadecimal")
        case "bin", "binary", "base2", "base 2": return .base(2, "Binary")
        case "oct", "octal", "base8", "base 8": return .base(8, "Octal")
        case "dec", "decimal", "base10", "base 10": return .base(10, "Decimal")
        default: break
        }
        if let codes = env.rates?.codes, let c = CurrencyService.code(for: t, in: codes) { return .currency(c) }
        if let u = Units.lookup(t) { return .unit(u) }
        return nil
    }

    enum Quantity {
        case measure(Double, Units.Entry)
        case money(Double, String)
        case number(Double)
    }

    /// "5 ft 3 in", "10km", "$100", "100 usd", "3*4 kg", "0xff".
    static func parseQuantity(_ raw: String, env: Environment) -> Quantity? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        // Currency symbol before the number: "$100" → "100 $".
        if let m = s.firstMatch(#"^(us\$|a\$|c\$|s\$|hk\$|nz\$|rs\.?|rp|[$€£¥₹₩฿₺])\s*([\d.,]+(?:\s*[kmb])?)$"#) {
            s = m[2] + " " + m[1]
        }
        // Compound: "5 ft 3 in", "1h 30min".
        if let re = try? NSRegularExpression(pattern: #"([\d.]+)\s*([a-zµ°'"]+(?:/[a-z0-9]+)?)"#),
           case let ms = re.matches(in: s, range: NSRange(s.startIndex..., in: s)), ms.count >= 2 {
            let covered = ms.reduce(0) { $0 + $1.range.length } + s.filter { $0 == " " }.count
            if covered >= s.count - 1 {
                var total = 0.0
                var first: Units.Entry?
                var ok = true
                for m in ms {
                    guard let nr = Range(m.range(at: 1), in: s), let ur = Range(m.range(at: 2), in: s),
                          let n = Double(s[nr]), let e = Units.lookup(String(s[ur])) else { ok = false; break }
                    if let f = first {
                        guard Units.sameDimension(f.unit, e.unit) else { ok = false; break }
                        total += Units.convert(n, from: e.unit, to: f.unit)
                    } else { first = e; total = n }
                }
                if ok, let f = first { return .measure(total, f) }
            }
        }
        // Single: <expression> <unit words>. Try each split point, longest unit text first.
        let chars = Array(s)
        for i in 1..<max(1, chars.count) {
            let prev = chars[i - 1]
            guard prev.isNumber || prev == ")" || prev == "." || prev == " " else { continue }
            guard !chars[i].isNumber, chars[i] != " " || i + 1 < chars.count else { continue }
            let numberPart = String(chars[..<i]).trimmingCharacters(in: .whitespaces)
            var unitText = String(chars[i...]).trimmingCharacters(in: .whitespaces)
            guard !numberPart.isEmpty, !unitText.isEmpty, numberPart.last?.isNumber == true || numberPart.last == ")" else { continue }
            // Shorthand multipliers for money: 5k usd, 2 million inr, 3 lakh, 1 crore.
            var multiplier = 1.0
            for (word, mult) in [("k ", 1e3), ("thousand ", 1e3), ("m ", 1e6), ("million ", 1e6), ("mn ", 1e6),
                                 ("b ", 1e9), ("bn ", 1e9), ("billion ", 1e9), ("lakh ", 1e5), ("lakhs ", 1e5), ("crore ", 1e7), ("crores ", 1e7)]
            where unitText.hasPrefix(word) {
                multiplier = mult
                unitText = String(unitText.dropFirst(word.count))
                break
            }
            guard let value = Expression.evaluate(numberPart)?.value else { continue }
            if let codes = env.rates?.codes, let c = CurrencyService.code(for: unitText, in: codes) { return .money(value * multiplier, c) }
            if multiplier == 1, let e = Units.lookup(unitText) { return .measure(value, e) }
        }
        if let r = Expression.evaluate(s) { return .number(r.value) }
        return nil
    }

    static func conversionAnswer(_ s: String, env: Environment) -> Answer? {
        // Try every " in / to / as / into / = " split, right to left ("12 in in cm").
        let keywords = [" in ", " to ", " as ", " into ", " = ", " → ", " -> "]
        var splits: [(String, String)] = []
        for kw in keywords {
            var search = s.startIndex..<s.endIndex
            while let r = s.range(of: kw, range: search) {
                splits.append((String(s[..<r.lowerBound]), String(s[r.upperBound...])))
                search = s.index(after: r.lowerBound)..<s.endIndex
            }
        }
        splits.sort { $0.0.count > $1.0.count }
        for (lhs, rhs) in splits {
            guard let target = parseTarget(rhs, env: env), let q = parseQuantity(lhs, env: env) else { continue }
            if let a = convert(q, to: target, env: env) { return a }
        }
        return nil
    }

    static func convert(_ q: Quantity, to target: Target, env: Environment) -> Answer? {
        switch (q, target) {
        case (.measure(let v, let from), .unit(let to)):
            guard Units.sameDimension(from.unit, to.unit) else { return nil }
            let r = Units.convert(v, from: from.unit, to: to.unit)
            return Answer(output: "\(format(r, env: env, maxFraction: 4)) \(to.symbol)",
                          detail: "\(format(v, env: env, maxFraction: 4)) \(from.symbol)", copyValue: plain(cleaned(roundTo(r, 6))))
        case (.money(let v, let from), .currency(let to)):
            return money(v, from: from, to: to, env: env)
        case (.number(let v), .base(let radix, let name)):
            guard v == v.rounded(), abs(v) < 9.2e18 else { return nil }
            let n = Int64(v)
            let digits = String(n, radix: radix, uppercase: true)
            let prefix = radix == 16 ? "0x" : radix == 2 ? "0b" : radix == 8 ? "0o" : ""
            return Answer(output: prefix + digits, detail: name, copyValue: prefix + digits)
        default:
            return nil
        }
    }

    static func money(_ v: Double, from: String, to: String, env: Environment) -> Answer? {
        guard let rates = env.rates, let r = rates.convert(v, from: from, to: to) else { return nil }
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = to
        f.locale = env.locale
        f.maximumFractionDigits = r >= 100 ? 2 : (r >= 1 ? 2 : 4)
        let shown = f.string(from: NSNumber(value: r)) ?? "\(plain(r)) \(to)"
        let one = rates.convert(1, from: from, to: to) ?? 0
        return Answer(output: shown,
                      detail: "\(format(v, env: env, maxFraction: 2)) \(from) · 1 \(from) = \(format(one, env: env, maxFraction: 4)) \(to) · ECB \(rates.date)",
                      copyValue: String(format: "%.2f", r))
    }

    static func roundTo(_ v: Double, _ places: Int) -> Double {
        let p = pow(10, Double(places)); return (v * p).rounded() / p
    }

    /// "10 km" alone → miles; "100 usd" alone → local currency.
    static func bareQuantityAnswer(_ s: String, env: Environment) -> Answer? {
        guard s.contains(where: \.isNumber), s.contains(where: \.isLetter) || s.contains(where: { "$€£¥₹₩฿₺°\"'".contains($0) }) else { return nil }
        guard let q = parseQuantity(s, env: env) else { return nil }
        switch q {
        case .measure(let v, let from):
            guard let targetSymbol = Units.defaultTargets[from.symbol], let to = Units.entry(forSymbol: targetSymbol) else { return nil }
            return convert(.measure(v, from), to: .unit(to), env: env)
        case .money(let v, let from):
            let to = from == env.localCurrency ? (from == "USD" ? "EUR" : "USD") : env.localCurrency
            return money(v, from: from, to: to, env: env)
        case .number:
            return nil
        }
    }

    // MARK: - Time zones

    static func timeAnswer(_ s: String, env: Environment) -> Answer? {
        let tf = DateFormatter()
        tf.locale = env.locale
        tf.dateFormat = DateFormatter.dateFormat(fromTemplate: "jmm", options: 0, locale: env.locale) ?? "h:mm a"
        let df = DateFormatter()
        df.locale = env.locale
        df.dateFormat = "EEE d MMM"

        func describe(_ date: Date, in tz: TimeZone, name: String) -> Answer {
            tf.timeZone = tz; df.timeZone = tz
            let rel = TimeZones.relative(tz, to: env.timeZone, at: date)
            return Answer(output: tf.string(from: date),
                          detail: "\(name) · \(df.string(from: date)) · \(TimeZones.offsetString(tz, at: date)) · \(rel)",
                          copyValue: tf.string(from: date))
        }

        // "time in tokyo", "time tokyo", "tokyo time", "now in tokyo", "what time is it in tokyo"
        if let m = s.firstMatch(#"^(?:what(?:'s| is) the )?(?:current )?(?:time|now|what time is it)\s+(?:in|at)?\s*(.+)$"#)
            ?? s.firstMatch(#"^(.+?)\s+time$"#) {
            let place = m[1].trimmingCharacters(in: .whitespaces)
            if let tz = TimeZones.resolve(place) {
                return describe(env.now, in: tz, name: TimeZones.displayName(tz, for: place))
            }
        }
        // "3pm london in delhi", "15:00 utc to pst", "3pm in tokyo" (from local)
        if let m = s.firstMatch(#"^([\d:.]+\s*(?:am|pm|a|p)?|noon|midnight)\s*(.*?)\s+(?:in|to)\s+(.+)$"#),
           let clock = TimeZones.parseClock(m[1]), let toZone = TimeZones.resolve(m[3]) {
            let fromName = m[2].trimmingCharacters(in: .whitespaces)
            let fromZone = fromName.isEmpty ? env.timeZone : TimeZones.resolve(fromName)
            guard let fromZone else { return nil }
            var cal = env.calendar
            cal.timeZone = fromZone
            var comps = cal.dateComponents([.year, .month, .day], from: env.now)
            comps.hour = clock.hour; comps.minute = clock.minute
            guard let date = cal.date(from: comps) else { return nil }
            var a = describe(date, in: toZone, name: TimeZones.displayName(toZone, for: m[3]))
            tf.timeZone = fromZone
            a.detail = "\(tf.string(from: date)) \(fromName.isEmpty ? "here" : TimeZones.displayName(fromZone, for: fromName)) → " + a.detail
            return a
        }
        return nil
    }

    // MARK: - Dates

    static func dateAnswer(_ s: String, env: Environment) -> Answer? {
        guard let a = DateMath.evaluate(s, now: env.now, calendar: env.calendar) else { return nil }
        let df = DateFormatter()
        df.locale = env.locale
        df.timeZone = env.calendar.timeZone
        switch a {
        case .days(let n, let target):
            df.dateStyle = .full
            let weeks = abs(n) / 7, rem = abs(n) % 7
            let wk = weeks > 0 ? "\(weeks) week\(weeks == 1 ? "" : "s")" + (rem > 0 ? " \(rem) day\(rem == 1 ? "" : "s")" : "") : ""
            return Answer(output: "\(n) day\(abs(n) == 1 ? "" : "s")",
                          detail: [df.string(from: target), wk].filter { !$0.isEmpty }.joined(separator: " · "),
                          copyValue: String(n))
        case .date(let d, let hasTime):
            df.dateStyle = .full
            df.timeStyle = hasTime ? .short : .none
            let days = env.calendar.dateComponents([.day], from: env.calendar.startOfDay(for: env.now), to: env.calendar.startOfDay(for: d)).day ?? 0
            let rel = days == 0 ? "today" : (days > 0 ? "in \(days) day\(days == 1 ? "" : "s")" : "\(-days) day\(days == -1 ? "" : "s") ago")
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withFullDate]
            iso.timeZone = env.calendar.timeZone
            return Answer(output: df.string(from: d), detail: rel, copyValue: hasTime ? df.string(from: d) : iso.string(from: d))
        }
    }
}
