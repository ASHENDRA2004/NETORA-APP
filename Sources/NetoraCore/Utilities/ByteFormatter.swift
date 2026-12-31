import Foundation

/// Decimal (1 KB = 1000 B, what ISPs bill in) or binary (1 KiB = 1024 B) units.
public enum UnitStyle: String, Codable, CaseIterable, Sendable, Identifiable {
    case decimal
    case binary
    public var id: String { rawValue }
    public var base: Double { self == .decimal ? 1000 : 1024 }
    public var title: String { self == .decimal ? "Decimal (KB, MB, GB)" : "Binary (KiB, MiB, GiB)" }
}

/// Converts raw byte counts into readable strings. Pure and thread-safe.
public enum ByteFormatter {
    static let decimalUnits = ["B", "KB", "MB", "GB", "TB", "PB"]
    static let binaryUnits = ["B", "KiB", "MiB", "GiB", "TiB", "PiB"]

    /// Returns (value, unit) such that value < base (except for the last unit).
    public static func scale(_ bytes: Double, style: UnitStyle) -> (value: Double, unit: String) {
        let units = style == .decimal ? decimalUnits : binaryUnits
        var value = max(0, bytes)
        var index = 0
        while value >= style.base && index < units.count - 1 {
            value /= style.base
            index += 1
        }
        return (value, units[index])
    }

    public static func string(_ bytes: UInt64, style: UnitStyle = .decimal) -> String {
        // Hundreds of PB/PiB and more: whole units, rounded down with integer arithmetic. Converting to Double
        // first would round values near UInt64.max up to 2^64 and print an amount `parse` can't store.
        let (topUnit, topSize): (String, UInt64) = style == .decimal ? ("PB", 1_000_000_000_000_000) : ("PiB", 1 << 50)
        if bytes / topSize >= 100 { return "\(bytes / topSize) \(topUnit)" }
        return string(Double(bytes), style: style)
    }

    public static func string(_ bytes: Double, style: UnitStyle = .decimal) -> String {
        let (value, unit) = scale(bytes, style: style)
        return "\(number(value, unit: unit)) \(unit)"
    }

    /// Rate formatter, e.g. "2.4 MB/s".
    public static func rate(_ bytesPerSecond: Double, style: UnitStyle = .decimal) -> String {
        let (value, unit) = scale(bytesPerSecond, style: style)
        return "\(number(value, unit: unit)) \(unit)/s"
    }

    /// Compact rate for the menu bar (no space, max 4 significant chars), e.g. "2.4M".
    public static func compactRate(_ bytesPerSecond: Double, style: UnitStyle = .decimal) -> String {
        let (value, unit) = scale(bytesPerSecond, style: style)
        let letter = unit == "B" ? "B" : String(unit.prefix(1))
        return "\(number(value, unit: unit))\(letter)"
    }

    static func number(_ value: Double, unit: String) -> String {
        if unit == "B" { return String(format: "%.0f", value.rounded()) }
        // The largest unit is never rounded up, so the text never names more bytes than UInt64 can hold
        // (`parse` must be able to read back everything printed here).
        if unit == "PB" || unit == "PiB", value >= 100 { return String(format: "%.0f", value.rounded(.down)) }
        if value >= 100 { return String(format: "%.0f", value) }
        if value >= 10 { return String(format: "%.1f", value) }
        return String(format: "%.2f", value)
    }

    /// Why typed text could not be read as an amount of data. `message` is shown to the user as is.
    public enum InputError: Error, Equatable, Sendable {
        case empty
        case notANumber
        case unknownUnit(String)
        case tooLarge
        case tooManyDecimals

        public var message: String {
            switch self {
            case .empty: return "Enter an amount, like “100 GB”."
            case .notANumber: return "Enter a number followed by a unit, like “100 GB” or “1.5 TB”."
            case .unknownUnit(let u): return "“\(u)” isn’t a unit NETORA knows. Use B, KB, MB, GB, TB or PB (or KiB, MiB, GiB, TiB, PiB)."
            case .tooLarge: return "That amount is too large. The largest amount NETORA can store is about 18 million TB."
            case .tooManyDecimals: return "Use at most 18 digits after the decimal point."
            }
        }
    }

    /// Bytes per unit. Contains every unit the formatter can print, so anything shown by `string(_:style:)` parses again.
    static let unitBytes: [String: UInt64] = [
        "": 1, "B": 1,
        "KB": 1_000, "MB": 1_000_000, "GB": 1_000_000_000, "TB": 1_000_000_000_000, "PB": 1_000_000_000_000_000,
        "KIB": 1 << 10, "MIB": 1 << 20, "GIB": 1 << 30, "TIB": 1 << 40, "PIB": 1 << 50
    ]

    /// Parses user input such as "100 GB", "1.5TB", "500 MiB", "123456789000" into an exact byte count.
    /// Decimal values are converted with integer arithmetic (no floating point), rounding half a byte up.
    /// A comma is read as the decimal separator ("1,5 GB"), unless it separates groups of three digits
    /// ("1,000 GB" or "123,456,789,000").
    public static func parseBytes(_ text: String) -> Result<UInt64, InputError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        let numberChars = Set("0123456789.,")
        let numberPart = String(trimmed.prefix { numberChars.contains($0) })
        let unit = trimmed.dropFirst(numberPart.count).trimmingCharacters(in: .whitespaces).uppercased()
        guard !numberPart.isEmpty else { return .failure(.notANumber) }
        guard let multiplier = unitBytes[unit] else {
            return .failure(unit.isEmpty ? .notANumber : .unknownUnit(String(trimmed.dropFirst(numberPart.count)).trimmingCharacters(in: .whitespaces)))
        }
        guard let (integerDigits, fractionDigits) = splitNumber(numberPart) else { return .failure(.notANumber) }
        guard fractionDigits.count <= 18 else { return .failure(.tooManyDecimals) }

        // Whole part: digits × multiplier, checking for overflow at every step.
        var whole: UInt64 = 0
        for d in integerDigits {
            let (m, o1) = whole.multipliedReportingOverflow(by: 10)
            let (a, o2) = m.addingReportingOverflow(UInt64(d))
            if o1 || o2 { return .failure(.tooLarge) }
            whole = a
        }
        let (wholeBytes, o3) = whole.multipliedReportingOverflow(by: multiplier)
        if o3 { return .failure(.tooLarge) }

        // Fraction: round(fraction × multiplier / 10^k) with 128-bit intermediate arithmetic.
        var fractionBytes: UInt64 = 0
        if !fractionDigits.isEmpty {
            var fraction: UInt64 = 0
            var scale: UInt64 = 1
            for d in fractionDigits {
                fraction = fraction * 10 + UInt64(d)
                scale *= 10
            }
            let product = fraction.multipliedFullWidth(by: multiplier)
            let (q, r) = scale.dividingFullWidth(product)
            fractionBytes = q
            if r >= scale - r { fractionBytes += 1 } // r ≥ scale / 2, without overflow
        }
        let (total, o4) = wholeBytes.addingReportingOverflow(fractionBytes)
        if o4 { return .failure(.tooLarge) }
        return .success(total)
    }

    /// Like `parseBytes`, returning nil for any invalid input.
    public static func parse(_ text: String) -> UInt64? {
        if case .success(let v) = parseBytes(text) { return v }
        return nil
    }

    /// Splits "1,234.5" into ([1,2,3,4], [5]). Nil when the separators don't form a valid number.
    static func splitNumber(_ s: String) -> (integer: [Int], fraction: [Int])? {
        func digits(_ part: Substring) -> [Int]? {
            var out: [Int] = []
            for c in part {
                guard let v = c.wholeNumberValue else { return nil }
                out.append(v)
            }
            return out
        }
        func isGrouped(_ part: Substring) -> Bool {
            let groups = part.split(separator: ",", omittingEmptySubsequences: false)
            guard groups.count > 1, let first = groups.first, (1...3).contains(first.count) else { return false }
            return groups.dropFirst().allSatisfy { $0.count == 3 }
        }
        let dots = s.filter { $0 == "." }.count
        let commas = s.filter { $0 == "," }.count
        var integerPart: Substring
        var fractionPart: Substring = ""
        if dots > 1 { return nil }
        if dots == 1 {
            let pieces = s.split(separator: ".", omittingEmptySubsequences: false)
            integerPart = pieces[0]
            fractionPart = pieces[1]
            if commas > 0 {
                // With a decimal point, commas can only group thousands.
                guard !fractionPart.contains(","), isGrouped(integerPart) else { return nil }
                integerPart = Substring(integerPart.replacingOccurrences(of: ",", with: ""))
            }
        } else if commas == 0 {
            integerPart = Substring(s)
        } else if isGrouped(Substring(s)) {
            integerPart = Substring(s.replacingOccurrences(of: ",", with: ""))
        } else if commas == 1 {
            let pieces = s.split(separator: ",", omittingEmptySubsequences: false)
            integerPart = pieces[0]
            fractionPart = pieces[1]
        } else {
            return nil
        }
        guard !(integerPart.isEmpty && fractionPart.isEmpty),
              let i = digits(integerPart), let f = digits(fractionPart) else { return nil }
        return (i, f)
    }

    /// An exact text form of `bytes` for an input field, e.g. 123 456 789 000 → "123.456789 GB" and
    /// 107 374 182 400 → "100 GiB". `parse` reads it back to exactly `bytes`.
    /// Picks the form with the fewest digits; on a tie, units of `style` first, then the larger unit.
    public static func editableString(_ bytes: UInt64, style: UnitStyle = .decimal) -> String {
        let units: [(name: String, size: UInt64, style: UnitStyle?)] = [
            ("B", 1, nil),
            ("KB", 1_000, .decimal), ("MB", 1_000_000, .decimal), ("GB", 1_000_000_000, .decimal),
            ("TB", 1_000_000_000_000, .decimal), ("PB", 1_000_000_000_000_000, .decimal),
            ("KiB", 1 << 10, .binary), ("MiB", 1 << 20, .binary), ("GiB", 1 << 30, .binary),
            ("TiB", 1 << 40, .binary), ("PiB", 1 << 50, .binary)
        ]
        var best: (text: String, score: (Int, Int, UInt64))?
        for u in units where bytes >= u.size || u.size == 1 {
            guard let number = exactDecimal(bytes, dividedBy: u.size, maxFractionDigits: 6) else { continue }
            let digits = number.filter(\.isNumber).count
            let score = (digits, u.style == nil || u.style == style ? 0 : 1, UInt64.max - u.size)
            if let b = best, !(score < b.score) { continue }
            best = ("\(number) \(u.name)", score)
        }
        return best?.text ?? "\(bytes) B"
    }

    /// `value / divisor` written exactly in decimal, or nil if that needs more than `maxFractionDigits` digits.
    static func exactDecimal(_ value: UInt64, dividedBy divisor: UInt64, maxFractionDigits: Int) -> String? {
        let whole = value / divisor
        var remainder = value % divisor
        var digits = ""
        while remainder != 0 {
            guard digits.count < maxFractionDigits else { return nil }
            let (hi, lo) = remainder.multipliedFullWidth(by: 10)
            let (q, r) = divisor.dividingFullWidth((hi, lo))
            digits.append(String(q))
            remainder = r
        }
        return digits.isEmpty ? "\(whole)" : "\(whole).\(digits)"
    }

    /// Converts a computed (floating-point) byte count to an integer only when that is exact and in range:
    /// nil for NaN, infinity, negative values and anything that does not fit in UInt64. Rounds to the nearest byte first.
    public static func exactBytes(_ value: Double) -> UInt64? {
        guard value.isFinite, value >= 0 else { return nil }
        return UInt64(exactly: value.rounded())
    }
}

public extension UInt64 {
    /// Saturating subtraction used for "remaining" style values.
    func minusClamped(_ other: UInt64) -> UInt64 { self > other ? self - other : 0 }

    /// Adds a computed estimate (for forecasts). NaN, negative or infinite estimates add nothing, and the sum
    /// stops at UInt64.max instead of overflowing, so an absurd forecast can never crash the app.
    func plusEstimate(_ estimate: Double) -> UInt64 {
        guard estimate.isFinite, estimate > 0 else { return self }
        let add = ByteFormatter.exactBytes(estimate) ?? UInt64.max
        let (sum, overflow) = addingReportingOverflow(add)
        return overflow ? UInt64.max : sum
    }
}
