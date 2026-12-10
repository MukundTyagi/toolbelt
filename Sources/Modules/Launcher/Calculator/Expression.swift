import Foundation

/// A small recursive-descent evaluator for calculator input.
/// Supports + - * / ^ mod, %, !, parentheses, implicit multiplication ("2pi", "3(4+1)"),
/// hex/binary/octal literals, scientific notation, constants and common functions.
/// `a + b%` means "a plus b percent of a".
enum Expression {
    struct ParseError: Error {}

    enum Token: Equatable {
        case number(Double), ident(String), op(Character), lparen, rparen, comma
    }

    /// True when the evaluation used an operator or function: a bare "42" isn't a calculation.
    struct Result { var value: Double; var isCalculation: Bool; var usedBaseLiteral: Bool }

    static func evaluate(_ input: String) -> Result? {
        guard let tokens = tokenize(input), !tokens.isEmpty else { return nil }
        var p = Parser(tokens: tokens)
        guard let v = try? p.parseExpression(), p.atEnd, v.value.isFinite else { return nil }
        return Result(value: v.value, isCalculation: p.sawOperation, usedBaseLiteral: p.sawBaseLiteral)
    }

    static func tokenize(_ s: String) -> [Token]? {
        var tokens: [Token] = []
        let chars = Array(s.lowercased()
            .replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: "π", with: "pi")
            .replacingOccurrences(of: "**", with: "^"))
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }
            // Base literals.
            if c == "0", i + 1 < chars.count, "xbo".contains(chars[i + 1]) {
                let radix = chars[i + 1] == "x" ? 16 : (chars[i + 1] == "b" ? 2 : 8)
                var j = i + 2
                var digits = ""
                while j < chars.count, chars[j].isHexDigit || chars[j] == "_" { if chars[j] != "_" { digits.append(chars[j]) }; j += 1 }
                if let n = Int(digits, radix: radix) {
                    tokens.append(.number(Double(n)))
                    tokens.append(.ident("__base"))   // marker, dropped by the parser
                    i = j
                    continue
                }
            }
            if c.isNumber || (c == "." && i + 1 < chars.count && chars[i + 1].isNumber) {
                var j = i
                var text = ""
                while j < chars.count {
                    let d = chars[j]
                    if d.isNumber || d == "." { text.append(d); j += 1; continue }
                    // Thousands separators: "1,000" (but not "max(1,2)").
                    if d == ",", chars[safe: j + 1]?.isNumber == true, chars[safe: j + 2]?.isNumber == true,
                       chars[safe: j + 3]?.isNumber == true, chars[safe: j + 4]?.isNumber != true {
                        j += 1; continue
                    }
                    if d == "_" { j += 1; continue }
                    if d == "e", let n = chars[safe: j + 1], n.isNumber || ((n == "-" || n == "+") && chars[safe: j + 2]?.isNumber == true) {
                        text.append("e"); text.append(n); j += 2
                        while j < chars.count, chars[j].isNumber { text.append(chars[j]); j += 1 }
                        continue
                    }
                    break
                }
                guard let v = Double(text) else { return nil }
                tokens.append(.number(v))
                i = j
                continue
            }
            if c.isLetter {
                var j = i
                var name = ""
                while j < chars.count, chars[j].isLetter { name.append(chars[j]); j += 1 }
                // Functions with digits in their name: log2, atan2.
                var k = j
                var withDigits = name
                while k < chars.count, chars[k].isNumber { withDigits.append(chars[k]); k += 1 }
                if withDigits != name, Functions.unary[withDigits] != nil || Functions.variadic[withDigits] != nil {
                    name = withDigits; j = k
                }
                tokens.append(name == "x" ? .op("*") : .ident(name))
                i = j
                continue
            }
            switch c {
            case "+", "-", "*", "/", "^", "%", "!": tokens.append(.op(c))
            case "(": tokens.append(.lparen)
            case ")": tokens.append(.rparen)
            case ",", ";": tokens.append(.comma)
            default: return nil
            }
            i += 1
        }
        return tokens
    }

    struct Value { var value: Double; var isPercent = false }

    struct Parser {
        var tokens: [Token]
        var pos = 0
        var sawOperation = false
        var sawBaseLiteral = false

        init(tokens: [Token]) {
            // Drop base markers but remember them.
            self.tokens = tokens.filter { $0 != .ident("__base") }
            sawBaseLiteral = tokens.contains(.ident("__base"))
        }

        var atEnd: Bool { pos >= tokens.count }
        func peek() -> Token? { pos < tokens.count ? tokens[pos] : nil }
        mutating func next() -> Token? { defer { pos += 1 }; return peek() }

        mutating func parseExpression() throws -> Value {
            var lhs = try parseTerm()
            while let t = peek() {
                guard case .op(let o) = t, o == "+" || o == "-" else { break }
                pos += 1
                sawOperation = true
                let rhs = try parseTerm()
                let base = lhs.value
                if rhs.isPercent {
                    lhs = Value(value: o == "+" ? base * (1 + rhs.value) : base * (1 - rhs.value))
                } else {
                    lhs = Value(value: o == "+" ? base + rhs.value : base - rhs.value)
                }
            }
            return lhs
        }

        mutating func parseTerm() throws -> Value {
            var lhs = try parsePower()
            while let t = peek() {
                var op: Character?
                switch t {
                case .op(let o) where o == "*" || o == "/": op = o; pos += 1
                case .ident("mod"): op = "m"; pos += 1
                case .number, .lparen: op = "*"          // implicit multiplication
                case .ident(let name) where Functions.constants[name] != nil || Functions.unary[name] != nil || Functions.variadic[name] != nil:
                    op = "*"
                default: break
                }
                guard let o = op else { break }
                sawOperation = true
                let rhs = try parsePower()
                switch o {
                case "*": lhs = Value(value: lhs.value * rhs.value)
                case "/":
                    guard rhs.value != 0 else { throw ParseError() }
                    lhs = Value(value: lhs.value / rhs.value)
                default:
                    guard rhs.value != 0 else { throw ParseError() }
                    let r = lhs.value.truncatingRemainder(dividingBy: rhs.value)
                    lhs = Value(value: r < 0 ? r + abs(rhs.value) : r)
                }
            }
            return lhs
        }

        mutating func parsePower() throws -> Value {
            let base = try parseUnary()
            if case .op("^") = peek() {
                pos += 1
                sawOperation = true
                let exp = try parsePower()   // right-associative
                return Value(value: pow(base.value, exp.value))
            }
            return base
        }

        mutating func parseUnary() throws -> Value {
            if case .op(let o) = peek(), o == "-" || o == "+" {
                pos += 1
                let v = try parseUnary()
                return Value(value: o == "-" ? -v.value : v.value, isPercent: v.isPercent)
            }
            return try parsePostfix()
        }

        mutating func parsePostfix() throws -> Value {
            var v = try parsePrimary()
            while case .op(let o) = peek(), o == "%" || o == "!" {
                // "%" followed by an operand is modulo, not percent.
                if o == "%", let after = tokens[safe: pos + 1] {
                    switch after {
                    case .number, .lparen, .ident: 
                        pos += 1
                        sawOperation = true
                        let rhs = try parsePower()
                        guard rhs.value != 0 else { throw ParseError() }
                        v = Value(value: v.value.truncatingRemainder(dividingBy: rhs.value))
                        continue
                    default: break
                    }
                }
                pos += 1
                if o == "%" { v = Value(value: v.value / 100, isPercent: true); sawOperation = true }
                else {
                    guard v.value >= 0, v.value <= 170, v.value == v.value.rounded() else { throw ParseError() }
                    v = Value(value: (1...max(1, Int(v.value))).reduce(1.0) { $0 * Double($1) })
                    sawOperation = true
                }
            }
            return v
        }

        mutating func parsePrimary() throws -> Value {
            guard let t = next() else { throw ParseError() }
            switch t {
            case .number(let n): return Value(value: n)
            case .lparen:
                let v = try parseExpression()
                guard case .rparen = next() else { throw ParseError() }
                return v
            case .ident(let name):
                if let c = Functions.constants[name] { return Value(value: c) }
                if case .lparen = peek() {
                    pos += 1
                    var args: [Double] = []
                    if case .rparen = peek() { pos += 1 } else {
                        while true {
                            args.append(try parseExpression().value)
                            if case .comma = peek() { pos += 1; continue }
                            guard case .rparen = next() else { throw ParseError() }
                            break
                        }
                    }
                    sawOperation = true
                    if let f = Functions.unary[name], args.count == 1 { return Value(value: f(args[0])) }
                    if let f = Functions.variadic[name], let r = f(args) { return Value(value: r) }
                    throw ParseError()
                }
                // Function without parentheses: "sqrt 16".
                if let f = Functions.unary[name] {
                    sawOperation = true
                    return Value(value: f(try parsePower().value))
                }
                throw ParseError()
            default:
                throw ParseError()
            }
        }
    }

    enum Functions {
        static let constants: [String: Double] = ["pi": .pi, "e": M_E, "tau": 2 * .pi, "phi": (1 + sqrt(5)) / 2]
        static let unary: [String: (Double) -> Double] = [
            "sqrt": { sqrt($0) }, "cbrt": { cbrt($0) }, "abs": { abs($0) },
            "floor": { floor($0) }, "ceil": { ceil($0) },
            "log": { log10($0) }, "lg": { log10($0) }, "ln": { log($0) }, "log2": { log2($0) }, "exp": { exp($0) },
            "sin": { sin($0) }, "cos": { cos($0) }, "tan": { tan($0) },
            "asin": { asin($0) }, "acos": { acos($0) }, "atan": { atan($0) },
            "sinh": { sinh($0) }, "cosh": { cosh($0) }, "tanh": { tanh($0) },
            "deg": { $0 * 180 / .pi }, "rad": { $0 * .pi / 180 },
        ]
        static let variadic: [String: ([Double]) -> Double?] = [
            "round": { a in
                guard let x = a.first else { return nil }
                let d = a.count > 1 ? pow(10, a[1].rounded()) : 1
                return (x * d).rounded() / d
            },
            "min": { $0.min() }, "max": { $0.max() },
            "sum": { $0.isEmpty ? nil : $0.reduce(0, +) },
            "avg": { $0.isEmpty ? nil : $0.reduce(0, +) / Double($0.count) },
            "mean": { $0.isEmpty ? nil : $0.reduce(0, +) / Double($0.count) },
            "gcd": { a in
                guard a.count >= 2, a.allSatisfy({ $0 == $0.rounded() }) else { return nil }
                return Double(a.dropFirst().reduce(Int(abs(a[0]))) { gcd($0, Int(abs($1))) })
            },
            "lcm": { a in
                guard a.count >= 2, a.allSatisfy({ $0 == $0.rounded() && $0 != 0 }) else { return nil }
                return Double(a.dropFirst().reduce(Int(abs(a[0]))) { x, y in let yi = Int(abs(y)); return x / gcd(x, yi) * yi })
            },
            "pow": { a in a.count == 2 ? pow(a[0], a[1]) : nil },
            "root": { a in a.count == 2 && a[1] != 0 ? pow(a[0], 1 / a[1]) : nil },
            "hypot": { a in a.count == 2 ? hypot(a[0], a[1]) : nil },
        ]
        static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
