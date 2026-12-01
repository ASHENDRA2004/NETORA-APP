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
        string(Double(bytes), style: style)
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
        if unit == "B" { return String(Int(value.rounded())) }
        if value >= 100 { return String(format: "%.0f", value) }
        if value >= 10 { return String(format: "%.1f", value) }
        return String(format: "%.2f", value)
    }

    /// Parses user input such as "100 GB", "1.5TB", "500 MiB" into bytes.
    public static func parse(_ text: String) -> UInt64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).uppercased()
        guard !trimmed.isEmpty else { return nil }
        let numberPart = trimmed.prefix { "0123456789.,".contains($0) }.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(numberPart), value >= 0 else { return nil }
        let unit = trimmed.dropFirst(trimmed.prefix { "0123456789.,".contains($0) }.count)
            .trimmingCharacters(in: .whitespaces)
        let table: [String: Double] = [
            "": 1, "B": 1,
            "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12,
            "KIB": 1024, "MIB": 1_048_576, "GIB": 1_073_741_824, "TIB": 1_099_511_627_776
        ]
        guard let multiplier = table[unit] else { return nil }
        return UInt64((value * multiplier).rounded())
    }
}

public extension UInt64 {
    /// Saturating subtraction used for "remaining" style values.
    func minusClamped(_ other: UInt64) -> UInt64 { self > other ? self - other : 0 }
}
