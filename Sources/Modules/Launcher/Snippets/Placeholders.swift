import AppKit

/// Dynamic placeholders shared by snippets, quicklinks and script arguments:
/// `{clipboard}`, `{clipboard offset=1}`, `{selection}`, `{cursor}`, `{date}`, `{time}`,
/// `{datetime}`, `{day}` (with `offset="+2d -1h"`, `format="yyyy-MM-dd"`, `locale=`),
/// `{uuid}`, `{argument name="x" default="y" options="a,b"}`, `{snippet name="x"}`,
/// `{calculator expression="2+2"}`, `{browser-tab}`, `{query}`, plus modifiers
/// `| uppercase | lowercase | trim | percent-encode | json-stringify | raw`.
enum Placeholders {
    struct Token: Equatable {
        var name: String
        var params: [String: String]
        var modifiers: [String]
        var range: Range<String.Index>
    }

    struct Context {
        var now = Date()
        var calendar = Calendar.current
        var locale = Locale.current
        var arguments: [String: String] = [:]
        var clipboard: (Int) -> String? = { offset in offset == 0 ? NSPasteboard.general.string(forType: .string) : nil }
        var selection: () -> String? = { nil }
        var snippet: (String) -> String? = { _ in nil }
        var browserTab: () -> String? = { nil }
        /// Arguments are percent-encoded unless `| raw` (used for URL quicklinks).
        var encodeArguments = false
        var depth = 0
    }

    struct Result: Equatable {
        var text: String
        /// Characters after `{cursor}`: how far to move left once inserted.
        var cursorOffsetFromEnd: Int
    }

    private static let pattern = try! NSRegularExpression(
        pattern: #"\{\s*([a-zA-Z][a-zA-Z\-]*)((?:\s+[a-zA-Z]+\s*=\s*(?:"[^"]*"|'[^']*'|[^\s|}"']+))*)\s*((?:\|\s*[a-zA-Z\-]+\s*)*)\}"#)
    private static let paramPattern = try! NSRegularExpression(pattern: #"([a-zA-Z]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s|}"']+))"#)
    static let known: Set<String> = ["clipboard", "selection", "cursor", "date", "time", "datetime", "day", "uuid",
                                     "argument", "snippet", "calculator", "browser-tab", "query"]

    static func tokens(in text: String) -> [Token] {
        let ns = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let range = Range(m.range, in: text) else { return nil }
            let name = ns.substring(with: m.range(at: 1)).lowercased()
            guard known.contains(name) else { return nil }
            var params: [String: String] = [:]
            let paramText = ns.substring(with: m.range(at: 2))
            let pns = paramText as NSString
            for pm in paramPattern.matches(in: paramText, range: NSRange(location: 0, length: pns.length)) {
                let key = pns.substring(with: pm.range(at: 1)).lowercased()
                let value = [2, 3, 4].compactMap { i -> String? in
                    pm.range(at: i).location == NSNotFound ? nil : pns.substring(with: pm.range(at: i))
                }.first ?? ""
                params[key] = value
            }
            let mods = ns.substring(with: m.range(at: 3)).split(separator: "|")
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
            return Token(name: name, params: params, modifiers: mods, range: range)
        }
    }

    struct ArgumentSpec: Equatable { var name: String; var defaultValue: String?; var options: [String] }

    /// The arguments a template asks for, in order, without duplicates.
    static func arguments(in text: String) -> [ArgumentSpec] {
        var seen = Set<String>()
        var out: [ArgumentSpec] = []
        for t in tokens(in: text) where t.name == "argument" || t.name == "query" {
            let name = t.name == "query" ? "query" : (t.params["name"] ?? "argument")
            guard seen.insert(name).inserted else { continue }
            let options = t.params["options"].map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } } ?? []
            out.append(ArgumentSpec(name: name, defaultValue: t.params["default"], options: options))
        }
        return out
    }

    static func resolve(_ text: String, context ctx: Context) -> Result {
        var out = ""
        var cursorIndex: Int?
        var last = text.startIndex
        for t in tokens(in: text) {
            out += text[last..<t.range.lowerBound]
            last = t.range.upperBound
            if t.name == "cursor" {
                if cursorIndex == nil { cursorIndex = out.count }
                continue
            }
            var value = rawValue(t, ctx) ?? String(text[t.range])
            let isArgument = t.name == "argument" || t.name == "query"
            for m in t.modifiers {
                switch m {
                case "uppercase": value = value.uppercased()
                case "lowercase": value = value.lowercased()
                case "trim": value = value.trimmingCharacters(in: .whitespacesAndNewlines)
                case "percent-encode": value = value.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? value
                case "json-stringify":
                    if let data = try? JSONSerialization.data(withJSONObject: [value], options: [.fragmentsAllowed]),
                       let s = String(data: data, encoding: .utf8) { value = String(s.dropFirst().dropLast()) }
                default: break
                }
            }
            if isArgument, ctx.encodeArguments, !t.modifiers.contains("raw"), !t.modifiers.contains("percent-encode") {
                value = value.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? value
            }
            out += value
        }
        out += text[last...]
        let offset = cursorIndex.map { out.count - $0 } ?? 0
        return Result(text: out, cursorOffsetFromEnd: offset)
    }

    private static func rawValue(_ t: Token, _ ctx: Context) -> String? {
        switch t.name {
        case "clipboard":
            return ctx.clipboard(Int(t.params["offset"] ?? "0") ?? 0) ?? ""
        case "selection":
            return ctx.selection() ?? ""
        case "uuid":
            return UUID().uuidString
        case "argument":
            let name = t.params["name"] ?? "argument"
            return ctx.arguments[name] ?? t.params["default"] ?? ""
        case "query":
            return ctx.arguments["query"] ?? ctx.arguments["argument"] ?? ""
        case "snippet":
            guard ctx.depth < 3, let name = t.params["name"], let text = ctx.snippet(name) else { return "" }
            var inner = ctx
            inner.depth += 1
            return resolve(text, context: inner).text
        case "calculator":
            guard let expr = t.params["expression"] ?? t.params["expr"] else { return "" }
            return Calculator.evaluate(expr)?.copyValue ?? ""
        case "browser-tab":
            return ctx.browserTab() ?? ""
        case "date", "time", "datetime", "day":
            let date = applyOffset(t.params["offset"] ?? "", to: ctx.now, calendar: ctx.calendar)
            let f = DateFormatter()
            f.locale = t.params["locale"].map(Locale.init(identifier:)) ?? ctx.locale
            f.timeZone = ctx.calendar.timeZone
            if let format = t.params["format"] {
                f.dateFormat = format
            } else {
                switch t.name {
                case "date": f.dateStyle = .medium; f.timeStyle = .none
                case "time": f.dateStyle = .none; f.timeStyle = .short
                case "datetime": f.dateStyle = .medium; f.timeStyle = .short
                default: f.dateFormat = "EEEE"
                }
            }
            return f.string(from: date)
        default:
            return nil
        }
    }

    /// "+2y +5M -3d +1h +30m" (y M w d h m s).
    static func applyOffset(_ spec: String, to date: Date, calendar: Calendar) -> Date {
        var d = date
        let re = try! NSRegularExpression(pattern: #"([+-]?)\s*(\d+)\s*([yMwdhms])"#)
        let ns = spec as NSString
        for m in re.matches(in: spec, range: NSRange(location: 0, length: ns.length)) {
            let sign = ns.substring(with: m.range(at: 1)) == "-" ? -1 : 1
            let n = (Int(ns.substring(with: m.range(at: 2))) ?? 0) * sign
            let unit: Calendar.Component
            switch ns.substring(with: m.range(at: 3)) {
            case "y": unit = .year
            case "M": unit = .month
            case "w": unit = .weekOfYear
            case "d": unit = .day
            case "h": unit = .hour
            case "m": unit = .minute
            default: unit = .second
            }
            d = calendar.date(byAdding: unit, value: n, to: d) ?? d
        }
        return d
    }

    /// The selected text in the frontmost app, via Accessibility.
    static func selectedText() -> String? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSelectedTextAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    /// The front tab's URL in Safari, Chrome, Arc, Brave or Edge (asks for Automation once).
    static func frontBrowserURL() -> String? {
        let browsers: [(String, String)] = [
            ("com.apple.Safari", "tell application id \"com.apple.Safari\" to return URL of front document"),
            ("com.google.Chrome", "tell application id \"com.google.Chrome\" to return URL of active tab of front window"),
            ("company.thebrowser.Browser", "tell application id \"company.thebrowser.Browser\" to return URL of active tab of front window"),
            ("com.brave.Browser", "tell application id \"com.brave.Browser\" to return URL of active tab of front window"),
            ("com.microsoft.edgemac", "tell application id \"com.microsoft.edgemac\" to return URL of active tab of front window"),
        ]
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let ordered = browsers.sorted { a, _ in a.0 == front }
        for (id, script) in ordered where running.contains(id) {
            var err: NSDictionary?
            if let s = NSAppleScript(source: script)?.executeAndReturnError(&err).stringValue, !s.isEmpty { return s }
        }
        return nil
    }
}

extension CharacterSet {
    static let urlQueryValueAllowed: CharacterSet = {
        var c = CharacterSet.urlQueryAllowed
        c.remove(charactersIn: "&+=?#/ ")
        return c
    }()
}
