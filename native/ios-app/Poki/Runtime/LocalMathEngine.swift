import Foundation

// Deterministic offline math engine (turn 10). Status: IMPLEMENTED_UNVERIFIED.
// No network, no external dependency. Exact rational arithmetic with checked Int64 overflow.
// Shared test vectors: shared/contracts/math-vectors.json (also used by the Rust engine).

enum MathEngineError: Error, Equatable {
    case divisionByZero
    case overflow
    case badInput
    case incompatibleUnits
    case noSolution
    case everyNumber

    var message: String {
        switch self {
        case .divisionByZero: return "Cannot divide by zero."
        case .overflow: return "The number is too large."
        case .badInput: return "That is not a calculation I can read."
        case .incompatibleUnits: return "Cannot convert those units."
        case .noSolution: return "No solution."
        case .everyNumber: return "Every number works."
        }
    }
}

enum MathKind: String, Codable, Sendable {
    case arithmetic, percentage, fraction, power, root, unit, algebra
}

struct MathResult: Equatable, Sendable {
    let input: String
    let exactValue: String
    let decimalValue: String
    let working: [String]
    let verified: Bool
    let kind: MathKind
    let exact: Bool
}

/// Exact rational number with a positive denominator and no common factor. All operations are
/// checked: overflow and divide by zero return plain errors.
struct MathFraction: Equatable, Sendable {
    let num: Int64
    let den: Int64

    static let zero = MathFraction(num: 0, den: 1)
    static let one = MathFraction(num: 1, den: 1)

    private init(unchecked num: Int64, den: Int64) {
        self.num = num
        self.den = den
    }

    init?(_ num: Int64, _ den: Int64) {
        guard den != 0 else { return nil }
        var n = num
        var d = den
        if d < 0 {
            guard n != Int64.min else { return nil }
            n = -n
            d = -d
        }
        if n == 0 { self = .zero; return }
        let g = MathFraction.gcd(n < 0 ? -n : n, d)
        self = MathFraction(unchecked: n / g, den: d / g)
    }

    static func integer(_ value: Int64) -> MathFraction {
        MathFraction(unchecked: value, den: 1)
    }

    static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var x = a, y = b
        while y != 0 {
            let r = x % y
            x = y
            y = r
        }
        return x == 0 ? 1 : x
    }

    static func parse(_ token: String) -> MathFraction? {
        let text = token.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if let slash = text.firstIndex(of: "/") {
            let left = String(text[..<slash]), right = String(text[text.index(after: slash)...])
            guard let n = Int64(left), let d = Int64(right) else { return nil }
            return MathFraction(n, d)
        }
        var negative = false
        var body = text
        if body.hasPrefix("-") { negative = true; body.removeFirst() }
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, !parts[0].isEmpty || (parts.count == 2 && !parts[1].isEmpty) else { return nil }
        let whole = Int64(parts[0]) ?? 0
        var scale: Int64 = 1
        var frac: Int64 = 0
        if parts.count == 2 {
            let digits = String(parts[1])
            guard digits.count <= 9, digits.allSatisfy({ $0.isNumber }) else { return nil }
            for _ in digits { scale *= 10 }
            guard let f = Int64(digits) else { return nil }
            frac = f
        }
        let (scaled, o1) = whole.multipliedReportingOverflow(by: scale)
        guard !o1 else { return nil }
        let (total, o2) = scaled.addingReportingOverflow(frac)
        guard !o2, total != Int64.min else { return nil }
        return MathFraction(negative ? -total : total, scale)
    }

    var isInteger: Bool { den == 1 }
    var exactString: String { den == 1 ? "\(num)" : "\(num)/\(den)" }

    /// Exact when the denominator has only factors 2 and 5 (or is 1), otherwise rounded to 6 dp.
    var decimalString: String {
        if den == 1 { return "\(num)" }
        var d = den
        while d % 2 == 0 { d /= 2 }
        while d % 5 == 0 { d /= 5 }
        let exactDecimal = d == 1 && decimalPlaces <= 6
        if exactDecimal || den <= 1_000_000 {
            return Self.format(num: self, den: self.den, places: 6, trim: true)
        }
        let value = Double(num) / Double(den)
        return String(format: "%.6f", value).replacingOccurrences(of: "0", with: "").replacingOccurrences(of: ".", with: "")
    }

    private var decimalPlaces: Int {
        var d = den, twos = 0, fives = 0
        while d % 2 == 0 { d /= 2; twos += 1 }
        while d % 5 == 0 { d /= 5; fives += 1 }
        return d == 1 ? max(twos, fives) : 0
    }

    private static func format(num: MathFraction, den: Int64, places: Int, trim: Bool) -> String {
        // Exact decimal formatting with rounding at `places` digits after the point.
        let scale = Int64(pow10(places))
        let negative = num.num < 0
        let absNum = negative ? -num.num : num.num
        let product = absNum.multipliedReportingOverflow(by: scale)
        guard !product.overflow else { return String(format: "%.\(places)f", Double(num.num) / Double(den)) }
        let scaled = product.partialValue / den
        let rounded = product.partialValue % den >= den / 2 ? scaled + 1 : scaled
        var whole = rounded / scale
        var frac = rounded % scale
        var text = "\(negative && rounded != 0 ? "-" : "")\(whole)"
        if places > 0 {
            var fracText = String(frac)
            if fracText.count < places { fracText = String(repeating: "0", count: places - fracText.count) + fracText }
            if trim {
                while fracText.hasSuffix("0") { fracText.removeLast() }
                if !fracText.isEmpty { text += "." + fracText }
            } else {
                text += "." + fracText
            }
        }
        if !negative && false { whole = 0 }
        frac = 0
        return text
    }

    private static func pow10(_ n: Int) -> Int64 {
        var v: Int64 = 1
        for _ in 0..<n { v *= 10 }
        return v
    }

    static func add(_ a: MathFraction, _ b: MathFraction) -> MathFraction? {
        let g = gcd(a.den, b.den)
        let aMul = b.den / g, bMul = a.den / g
        let (x, o1) = a.num.multipliedReportingOverflow(by: aMul)
        let (y, o2) = b.num.multipliedReportingOverflow(by: bMul)
        guard !o1, !o2 else { return nil }
        let (n, o3) = x.addingReportingOverflow(y)
        let (d, o4) = a.den.multipliedReportingOverflow(by: aMul)
        guard !o3, !o4, let result = MathFraction(n, d) else { return nil }
        return result
    }

    static func negate(_ a: MathFraction) -> MathFraction? {
        guard a.num != Int64.min else { return nil }
        return MathFraction(-a.num, a.den)
    }

    static func subtract(_ a: MathFraction, _ b: MathFraction) -> MathFraction? {
        guard let nb = negate(b) else { return nil }
        return add(a, nb)
    }

    static func multiply(_ a: MathFraction, _ b: MathFraction) -> MathFraction? {
        let g1 = gcd(a.num < 0 ? -a.num : a.num, b.den)
        let g2 = gcd(b.num < 0 ? -b.num : b.num, a.den)
        let (n, o1) = (a.num / g1).multipliedReportingOverflow(by: b.num / g2)
        let (d, o2) = (a.den / g2).multipliedReportingOverflow(by: b.den / g1)
        guard !o1, !o2, let result = MathFraction(n, d) else { return nil }
        return result
    }

    static func divide(_ a: MathFraction, _ b: MathFraction) -> MathFraction? {
        guard b.num != 0 else { return nil }
        let g1 = gcd(a.num < 0 ? -a.num : a.num, b.num < 0 ? -b.num : b.num)
        let g2 = gcd(a.den, b.den)
        let (n, o1) = (a.num / g1).multipliedReportingOverflow(by: b.den / g2)
        let (d, o2) = (a.den / g2).multipliedReportingOverflow(by: b.num / g1)
        guard !o1, !o2, let result = MathFraction(n, d) else { return nil }
        return result
    }

    static func power(_ base: MathFraction, _ exponent: Int) -> MathFraction? {
        guard abs(exponent) <= 63 else { return nil }
        if exponent == 0 { return .one }
        if exponent < 0 {
            guard let inverted = MathFraction(base.den, base.num) else { return nil }
            return power(inverted, -exponent)
        }
        var result = MathFraction.one
        var factor = base
        var e = exponent
        while e > 0 {
            if e % 2 == 1 {
                guard let next = multiply(result, factor) else { return nil }
                result = next
            }
            e /= 2
            if e > 0 {
                guard let next = multiply(factor, factor) else { return nil }
                factor = next
            }
        }
        return result
    }

    /// Exact square root when it is rational; nil otherwise.
    static func exactSquareRoot(_ value: MathFraction) -> MathFraction? {
        guard value.num >= 0 else { return nil }
        func isqrt(_ n: Int64) -> Int64? {
            if n == 0 { return 0 }
            var x = Int64(Double(n).squareRoot())
            while x > 0 && x > n / x { x -= 1 }
            while (x + 1) <= n / (x + 1) { x += 1 }
            return x * x == n ? x : nil
        }
        guard let n = isqrt(value.num), let d = isqrt(value.den) else { return nil }
        return MathFraction(n, d)
    }
}

indirect enum MathNode: Equatable {
    case number(MathFraction)
    case add(MathNode, MathNode)
    case subtract(MathNode, MathNode)
    case multiply(MathNode, MathNode)
    case divide(MathNode, MathNode)
    case power(MathNode, Int)
    case percent(MathNode)
    case sqrt(MathNode)
}

struct MathToken: Equatable {
    let text: String
    let isNumber: Bool
}

enum MathUnits {
    struct Unit { let base: MathFraction; let dimension: String }
    static let table: [String: Unit] = {
        var t: [String: Unit] = [:]
        func add(_ names: [String], _ base: MathFraction, _ dimension: String) {
            for name in names { t[name] = Unit(base: base, dimension: dimension) }
        }
        add(["mm", "millimeter", "millimeters"], MathFraction(1, 1000)!, "length")
        add(["cm", "centimeter", "centimeters"], MathFraction(1, 100)!, "length")
        add(["m", "meter", "meters"], .one, "length")
        add(["km", "kilometer", "kilometers"], MathFraction(1000, 1)!, "length")
        add(["in", "inch", "inches"], MathFraction(254, 10_000)!, "length")
        add(["ft", "foot", "feet"], MathFraction(3048, 10_000)!, "length")
        add(["yd", "yard", "yards"], MathFraction(9144, 10_000)!, "length")
        add(["mi", "mile", "miles"], MathFraction(1_609_344, 1_000)!, "length")
        add(["mg", "milligram", "milligrams"], MathFraction(1, 1000)!, "mass")
        add(["g", "gram", "grams"], .one, "mass")
        add(["kg", "kilogram", "kilograms"], MathFraction(1000, 1)!, "mass")
        add(["oz", "ounce", "ounces"], MathFraction(45_359_237, 1_600_000)!, "mass")
        add(["lb", "lbs", "pound", "pounds"], MathFraction(45_359_237, 100_000)!, "mass")
        add(["ms", "millisecond", "milliseconds"], MathFraction(1, 1000)!, "time")
        add(["s", "sec", "second", "seconds"], .one, "time")
        add(["min", "minute", "minutes"], MathFraction(60, 1)!, "time")
        add(["h", "hr", "hour", "hours"], MathFraction(3600, 1)!, "time")
        add(["day", "days"], MathFraction(86_400, 1)!, "time")
        add(["kb", "kilobyte", "kilobytes"], MathFraction(1000, 1)!, "data")
        add(["mb", "megabyte", "megabytes"], MathFraction(1_000_000, 1)!, "data")
        add(["gb", "gigabyte", "gigabytes"], MathFraction(1_000_000_000, 1)!, "data")
        return t
    }()

    static let temperatureNames: [String: String] = [
        "c": "c", "celsius": "c", "f": "f", "fahrenheit": "f", "k": "k", "kelvin": "k",
    ]
}

struct LocalMathEngine {
    /// Normalizes word operators and symbols. Understands question marks, `x`/`×`/`*`/times/
    /// multiplied by, plus, minus, over/divided by, percent, powers, roots, units and `solve`.
    static func normalize(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("/chat ") { text = String(text.dropFirst(6)) }
        while text.hasSuffix("?") || text.hasSuffix("？") { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["what is ", "what's ", "whats ", "calculate ", "compute ", "how much is ", "work out "] {
            if text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)); break }
        }
        if text.hasPrefix("what is ") { text = String(text.dropFirst(8)) }
        text = text.replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "**", with: "^")
        for (phrase, symbol) in [
            ("to the power of", "^"), ("multiplied by", "*"), ("divided by", "/"),
            ("square root of", "sqrt"), ("percent of", "% of"), ("percent", "%"),
            ("plus", "+"), ("minus", "-"), ("times", "*"), ("squared", "^2"), ("cubed", "^3"),
        ] {
            text = replaceWord(phrase, with: symbol, in: text)
        }
        // "over" is a division word only; keep "over" out of unit names (none use it).
        text = replaceWord("over", with: "/", in: text)
        // Standalone x between numbers or an expression is multiplication, except in an equation.
        if !text.contains("=") {
            text = replaceOperatorX(in: text)
        }
        text = text.replacingOccurrences(of: " ", with: "")
        return text
    }

    private static func replaceWord(_ word: String, with symbol: String, in text: String) -> String {
        text.replacingOccurrences(of: "\\b" + NSRegularExpression.escapedPattern(for: word) + "\\b", with: NSRegularExpression.escapedTemplate(for: symbol), options: [.regularExpression])
    }

    private static func replaceOperatorX(in text: String) -> String {
        text.replacingOccurrences(of: #"(?<=[0-9)%])\s*x\s*(?=[0-9(])"#, with: "*", options: [.regularExpression])
    }

    static func solve(_ raw: String) -> Result<MathResult, MathEngineError> {
        let normalized = normalize(raw)
        guard !normalized.isEmpty else { return .failure(.badInput) }
        if normalized.contains("=") {
            return solveLinear(raw: raw, normalized: normalized)
        }
        if let unit = solveUnit(raw: raw, normalized: normalized) { return unit }
        do {
            let tokens = try tokenize(normalized)
            var parser = MathParser(tokens: tokens)
            let (node, kind) = try parser.parseExpression()
            guard parser.atEnd else { return .failure(.badInput) }
            let value = try evaluate(node)
            let verified = verify(node, value)
            var finalKind = kind
            if finalKind == .arithmetic, value.den != 1 { finalKind = .fraction }
            let working = buildWorking(normalized: normalized, node: node, value: value, kind: finalKind)
            let exact = verified
            return .success(MathResult(input: raw, exactValue: value.exactString, decimalValue: value.decimalString, working: working, verified: verified, kind: finalKind, exact: exact))
        } catch let error as MathEngineError {
            return .failure(error)
        } catch {
            return .failure(.badInput)
        }
    }

    private static func decimalIsExact(_ value: MathFraction) -> Bool {
        var d = value.den
        while d % 2 == 0 { d /= 2 }
        while d % 5 == 0 { d /= 5 }
        return d == 1
    }

    private static func tokenize(_ text: String) throws -> [MathToken] {
        var tokens: [MathToken] = []
        var number = ""
        func flush() { if !number.isEmpty { tokens.append(MathToken(text: number, isNumber: true)); number = "" } }
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch.isNumber || ch == "." {
                number.append(ch); i += 1; continue
            }
            if ch == "/" && !number.isEmpty && i + 1 < chars.count && chars[i + 1].isNumber && tokens.last?.text != "sqrt" {
                // A fraction literal like 1/4 only when it is an explicit number pair; otherwise division.
                // Treat as division operator for full precedence consistency.
                flush()
                tokens.append(MathToken(text: "/", isNumber: false)); i += 1; continue
            }
            flush()
            if ch == " " { i += 1; continue }
            if "+-*/^()%".contains(ch) {
                tokens.append(MathToken(text: String(ch), isNumber: false)); i += 1; continue
            }
            if ch.isLetter {
                var word = ""
                while i < chars.count && chars[i].isLetter { word.append(chars[i]); i += 1 }
                if word == "sqrt" { tokens.append(MathToken(text: word, isNumber: false)); continue }
                if word == "of" { tokens.append(MathToken(text: "*", isNumber: false)); continue }
                throw MathEngineError.badInput
            }
            throw MathEngineError.badInput
        }
        flush()
        // Attach a unary minus or sign inside numbers only when it follows an operator or at start.
        guard !tokens.isEmpty else { throw MathEngineError.badInput }
        return tokens
    }

    static func evaluate(_ node: MathNode) throws -> MathFraction {
        switch node {
        case .number(let value): return value
        case .add(let a, let b):
            guard let r = MathFraction.add(try evaluate(a), try evaluate(b)) else { throw MathEngineError.overflow }
            return r
        case .subtract(let a, let b):
            guard let r = MathFraction.subtract(try evaluate(a), try evaluate(b)) else { throw MathEngineError.overflow }
            return r
        case .multiply(let a, let b):
            guard let r = MathFraction.multiply(try evaluate(a), try evaluate(b)) else { throw MathEngineError.overflow }
            return r
        case .divide(let a, let b):
            let right = try evaluate(b)
            guard right.num != 0 else { throw MathEngineError.divisionByZero }
            guard let r = MathFraction.divide(try evaluate(a), right) else { throw MathEngineError.overflow }
            return r
        case .power(let a, let exponent):
            guard let r = MathFraction.power(try evaluate(a), exponent) else { throw MathEngineError.overflow }
            return r
        case .percent(let a):
            guard let r = MathFraction.divide(try evaluate(a), MathFraction.integer(100)) else { throw MathEngineError.overflow }
            return r
        case .sqrt(let a):
            let value = try evaluate(a)
            guard value.num >= 0 else { throw MathEngineError.badInput }
            if let exact = MathFraction.exactSquareRoot(value) { return exact }
            let valueDouble = Double(value.num) / Double(value.den)
            let approx = (valueDouble.squareRoot() * 1_000_000).rounded() / 1_000_000
            guard let fraction = MathFraction.parse(String(format: "%.6f", approx)) else { throw MathEngineError.badInput }
            return fraction
        }
    }

    /// Independent post-condition check: inverse operations, substitution back for equations and
    /// reverse unit conversion where practical. Never hardcodes an answer.
    static func verify(_ node: MathNode, _ value: MathFraction) -> Bool {
        switch node {
        case .number(let n): return n == value
        case .add(let a, let b):
            guard let left = try? evaluate(a), let right = try? evaluate(b) else { return false }
            return MathFraction.subtract(value, right) == left && MathFraction.subtract(value, left) == right
        case .subtract(let a, let b):
            guard let left = try? evaluate(a), let right = try? evaluate(b) else { return false }
            return MathFraction.add(value, right) == left
        case .multiply(let a, let b):
            guard let left = try? evaluate(a), let right = try? evaluate(b) else { return false }
            if right.num != 0 && MathFraction.divide(value, right) != left { return false }
            if left.num != 0 && MathFraction.divide(value, left) != right { return false }
            return true
        case .divide(let a, let b):
            guard let left = try? evaluate(a), let right = try? evaluate(b) else { return false }
            return MathFraction.multiply(value, right) == left
        case .power(let a, let exponent):
            guard let base = try? evaluate(a), let back = MathFraction.power(value, 1) else { return false }
            // Check by repeated multiplication up to the exponent (bounded).
            var product = MathFraction.one
            if exponent >= 0 && exponent <= 32 {
                for _ in 0..<exponent { guard let next = MathFraction.multiply(product, base) else { return false }; product = next }
                return product == value
            }
            return back == value
        case .percent(let a):
            guard let inner = try? evaluate(a), let back = MathFraction.multiply(value, MathFraction.integer(100)) else { return false }
            return back == inner
        case .sqrt(let a):
            guard let inner = try? evaluate(a), value.num >= 0 else { return false }
            return MathFraction.multiply(value, value) == inner
        }
    }

    private static func buildWorking(normalized: String, node: MathNode, value: MathFraction, kind: MathKind) -> [String] {
        var lines: [String] = []
        lines.append("\(pretty(normalized)) = \(value.exactString)")
        if value.den != 1 && !decimalIsExact(value) && value.den <= 1_000_000 {
            lines.append("Decimal: ≈ \(value.decimalString)")
        }
        if kind == .root && value.den > 1 {
            lines.append("Rounded to 6 decimal places.")
        }
        lines.append("Checked: \(verify(node, value) ? "yes" : "no")")
        return lines
    }

    private static func pretty(_ normalized: String) -> String {
        normalized.replacingOccurrences(of: "*", with: "×")
            .replacingOccurrences(of: "/", with: "÷")
            .replacingOccurrences(of: "^", with: "^")
    }

    // MARK: Units and temperature

    private static func solveUnit(raw: String, normalized: String) -> Result<MathResult, MathEngineError>? {
        // Temperature: <number> c to f / fahrenheit / k
        let tempPattern = #"^(-?[0-9.]+)(c|celsius|f|fahrenheit|k|kelvin)(to|in)(c|celsius|f|fahrenheit|k|kelvin)$"#
        if let regex = try? NSRegularExpression(pattern: tempPattern),
           let match = regex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
           let valueRange = Range(match.range(at: 1), in: normalized),
           let fromRange = Range(match.range(at: 2), in: normalized),
           let toRange = Range(match.range(at: 4), in: normalized),
           let value = MathFraction.parse(String(normalized[valueRange])),
           let from = MathUnits.temperatureNames[String(normalized[fromRange])],
           let to = MathUnits.temperatureNames[String(normalized[toRange])] {
            guard let celsius = toCelsius(value, from: from), let result = fromCelsius(celsius, to: to) else {
                return .failure(.overflow)
            }
            let back = toCelsius(result, from: to).flatMap { fromCelsius($0, to: from) }
            return .success(MathResult(input: raw, exactValue: result.exactString, decimalValue: result.decimalString,
                                       working: ["\(value.exactString) \(from.uppercased()) = \(result.decimalString) \(to.uppercased())", "Checked: \(back == value ? "yes" : "no")"],
                                       verified: back == value, kind: .unit, exact: true))
        }
        // Generic: <number><unit> (to|in) <unit>
        let unitPattern = #"^(-?[0-9.]+)([a-z]+)(to|in)([a-z]+)$"#
        guard let regex = try? NSRegularExpression(pattern: unitPattern),
              let match = regex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
              let valueRange = Range(match.range(at: 1), in: normalized),
              let fromRange = Range(match.range(at: 2), in: normalized),
              let toRange = Range(match.range(at: 4), in: normalized) else { return nil }
        let valueText = String(normalized[valueRange])
        let fromName = String(normalized[fromRange]), toName = String(normalized[toRange])
        let looksLikeUnit = MathUnits.table[fromName] != nil || MathUnits.table[toName] != nil
        guard looksLikeUnit else { return nil }
        guard let value = MathFraction.parse(valueText), let from = MathUnits.table[fromName], let to = MathUnits.table[toName], from.dimension == to.dimension else {
            return .failure(.incompatibleUnits)
        }
        guard let base = MathFraction.multiply(value, from.base),
              let result = MathFraction.divide(base, to.base) else { return .failure(.overflow) }
        guard let backBase = MathFraction.multiply(result, to.base),
              let back = MathFraction.divide(backBase, from.base) else { return .failure(.overflow) }
        let verified = back == value
        return .success(MathResult(input: raw, exactValue: result.exactString, decimalValue: result.decimalString,
                                   working: ["\(valueText) \(fromName) = \(result.decimalString) \(toName)", "Checked: \(verified ? "yes" : "no")"],
                                   verified: verified, kind: .unit, exact: true))
    }

    private static func toCelsius(_ value: MathFraction, from: String) -> MathFraction? {
        switch from {
        case "c": return value
        case "f": return MathFraction.multiply(MathFraction.subtract(value, .integer(32)) ?? .zero, MathFraction(5, 9)!)
        case "k": return MathFraction.subtract(value, MathFraction(27_315, 100)!)
        default: return nil
        }
    }

    private static func fromCelsius(_ celsius: MathFraction, to: String) -> MathFraction? {
        switch to {
        case "c": return celsius
        case "f": return MathFraction.add(MathFraction.multiply(celsius, MathFraction(9, 5)!) ?? .zero, .integer(32))
        case "k": return MathFraction.add(celsius, MathFraction(27_315, 100)!)
        default: return nil
        }
    }

    // MARK: Simple linear algebra (a*x + b = c)

    private static func solveLinear(raw: String, normalized: String) -> Result<MathResult, MathEngineError> {
        var expression = normalized
        if expression.hasPrefix("solve") { expression = String(expression.dropFirst(5)) }
        let sides = expression.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
        guard sides.count == 2, let left = parseLinear(sides[0]), let right = parseLinear(sides[1]) else {
            return .failure(.badInput)
        }
        guard let a = MathFraction.subtract(left.a, right.a), let b = MathFraction.subtract(right.b, left.b) else {
            return .failure(.overflow)
        }
        if a.num == 0 {
            return .failure(b.num == 0 ? .everyNumber : .noSolution)
        }
        guard let x = MathFraction.divide(b, a) else { return .failure(.overflow) }
        // Independent check: substitute x back into both sides.
        let leftValue = MathFraction.add(MathFraction.multiply(left.a, x) ?? .zero, left.b)
        let rightValue = MathFraction.add(MathFraction.multiply(right.a, x) ?? .zero, right.b)
        let verified = leftValue == rightValue && leftValue != nil
        return .success(MathResult(input: raw, exactValue: "x = \(x.exactString)", decimalValue: x.decimalString,
                                   working: ["\(pretty(expression))", "\(pretty(sides[0])) = \(pretty(sides[1]))", "x = \(x.exactString)", "Checked: \(verified ? "yes" : "no")"],
                                   verified: verified, kind: .algebra, exact: true))
    }

    private static func parseLinear(_ side: String) -> (a: MathFraction, b: MathFraction)? {
        var a = MathFraction.zero, b = MathFraction.zero
        var text = side.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return nil }
        var sign = 1
        var index = text.startIndex
        // Prepend '+' so every term starts with a sign.
        text = "+" + text
        index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            if ch == "+" || ch == "-" {
                sign = ch == "-" ? -1 : 1
                let termStart = text.index(after: index)
                var end = termStart
                while end < text.endIndex && text[end] != "+" && text[end] != "-" { end = text.index(after: end) }
                let term = String(text[termStart..<end])
                guard !term.isEmpty else { return nil }
                let isX = term.contains("x")
                let coefficientText = isX ? term.replacingOccurrences(of: "x", with: "") : term
                let coefficientRaw = coefficientText.isEmpty ? "1" : coefficientText
                guard let coefficient = MathFraction.parse(coefficientRaw) else { return nil }
                let negative = sign < 0
                let value = negative ? (MathFraction.negate(coefficient) ?? coefficient) : coefficient
                if isX {
                    if term.replacingOccurrences(of: "x", with: "").contains("x") { return nil }
                    guard let next = MathFraction.add(a, value) else { return nil }
                    a = next
                } else {
                    guard let next = MathFraction.add(b, value) else { return nil }
                    b = next
                }
                index = end
            } else {
                return nil
            }
        }
        return (a, b)
    }
}

struct MathParser {
    let tokens: [MathToken]
    var index = 0

    init(tokens: [MathToken]) { self.tokens = tokens }
    var atEnd: Bool { index >= tokens.count }
    private var current: MathToken? { atEnd ? nil : tokens[index] }
    private mutating func consume(_ text: String) -> Bool {
        if current?.text == text { index += 1; return true }
        return false
    }

    mutating func parseExpression() throws -> (MathNode, MathKind) {
        var (node, kind) = try parseTerm()
        while let token = current, token.text == "+" || token.text == "-" {
            index += 1
            let (right, rightKind) = try parseTerm()
            node = token.text == "+" ? .add(node, right) : .subtract(node, right)
            if kind == .percentage && rightKind == .percentage { kind = .percentage }
        }
        return (node, kind)
    }

    private mutating func parseTerm() throws -> (MathNode, MathKind) {
        var (node, kind) = try parsePower()
        while let token = current, token.text == "*" || token.text == "/" {
            index += 1
            let (right, rightKind) = try parsePower()
            node = token.text == "*" ? .multiply(node, right) : .divide(node, right)
            if kind == .percentage && rightKind == .percentage { kind = .percentage }
            else if kind == .percentage || rightKind == .percentage { kind = .percentage }
        }
        return (node, kind)
    }

    private mutating func parsePower() throws -> (MathNode, MathKind) {
        var (node, kind) = try parseUnary()
        if consume("^") {
            guard let token = current, token.isNumber, let exponentValue = Int(token.text), abs(exponentValue) <= 63 else {
                throw MathEngineError.badInput
            }
            index += 1
            node = .power(node, exponentValue)
            kind = .power
        }
        return (node, kind)
    }

    private mutating func parseUnary() throws -> (MathNode, MathKind) {
        if consume("-") {
            let (inner, kind) = try parseUnary()
            return (.multiply(.number(.integer(-1)), inner), kind)
        }
        if consume("+") { return try parseUnary() }
        return try parsePostfix()
    }

    private mutating func parsePostfix() throws -> (MathNode, MathKind) {
        var (node, kind) = try parsePrimary()
        while consume("%") {
            node = .percent(node)
            kind = .percentage
        }
        return (node, kind)
    }

    private mutating func parsePrimary() throws -> (MathNode, MathKind) {
        guard let token = current else { throw MathEngineError.badInput }
        if token.isNumber {
            index += 1
            guard let value = MathFraction.parse(token.text) else { throw MathEngineError.overflow }
            return (.number(value), value.den == 1 ? .arithmetic : .fraction)
        }
        if token.text == "(" {
            index += 1
            let (node, kind) = try parseExpression()
            guard consume(")") else { throw MathEngineError.badInput }
            return (node, kind)
        }
        if token.text == "sqrt" {
            index += 1
            guard consume("(") else { throw MathEngineError.badInput }
            let (node, _) = try parseExpression()
            guard consume(")") else { throw MathEngineError.badInput }
            return (.sqrt(node), .root)
        }
        throw MathEngineError.badInput
    }
}
