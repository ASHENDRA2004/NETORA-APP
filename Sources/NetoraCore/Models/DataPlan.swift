import Foundation

/// A user-defined data package, e.g. "Home Internet — 100 GB, resets on the 1st".
public struct DataPlan: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var limitBytes: UInt64
    /// Day of month the cycle resets (1…31). Values past the month's length clamp to its last day.
    public var resetDay: Int
    /// Warning / critical thresholds as fractions (0.8 = 80 %).
    public var warningThreshold: Double
    public var criticalThreshold: Double
    /// True: the plan counts all traffic on all networks (incl. unattributed) and `networkIDs` is ignored.
    /// False: it counts only `networkIDs`. A restricted plan with an empty list counts nothing; it never
    /// falls back to "all networks".
    public var appliesToAllNetworks: Bool
    /// Networks this plan applies to when `appliesToAllNetworks` is false.
    public var networkIDs: [String]
    /// Optional daily cap that triggers its own alert.
    public var dailyLimitBytes: UInt64?
    /// Optional off-peak window with its own allowance (traffic inside it does not consume `limitBytes`).
    public var offPeak: OffPeakWindow?
    public var isEnabled: Bool

    /// `appliesToAllNetworks` defaults to "the list is empty", which is how plans were stored before the flag existed.
    public init(id: UUID = UUID(), name: String, limitBytes: UInt64, resetDay: Int = 1,
                warningThreshold: Double = 0.8, criticalThreshold: Double = 0.95,
                appliesToAllNetworks: Bool? = nil,
                networkIDs: [String] = [], dailyLimitBytes: UInt64? = nil,
                offPeak: OffPeakWindow? = nil, isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.limitBytes = limitBytes
        self.resetDay = resetDay
        self.warningThreshold = warningThreshold
        self.criticalThreshold = criticalThreshold
        self.appliesToAllNetworks = appliesToAllNetworks ?? networkIDs.isEmpty
        self.networkIDs = networkIDs
        self.dailyLimitBytes = dailyLimitBytes
        self.offPeak = offPeak
        self.isEnabled = isEnabled
    }

    enum CodingKeys: String, CodingKey {
        case id, name, limitBytes, resetDay, warningThreshold, criticalThreshold, appliesToAllNetworks
        case networkIDs, dailyLimitBytes, offPeak, isEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        limitBytes = try c.decode(UInt64.self, forKey: .limitBytes)
        resetDay = try c.decode(Int.self, forKey: .resetDay)
        warningThreshold = try c.decode(Double.self, forKey: .warningThreshold)
        criticalThreshold = try c.decode(Double.self, forKey: .criticalThreshold)
        networkIDs = try c.decode([String].self, forKey: .networkIDs)
        // Plans saved before the flag existed meant "all networks" by an empty list.
        appliesToAllNetworks = try c.decodeIfPresent(Bool.self, forKey: .appliesToAllNetworks) ?? networkIDs.isEmpty
        dailyLimitBytes = try c.decodeIfPresent(UInt64.self, forKey: .dailyLimitBytes)
        offPeak = try c.decodeIfPresent(OffPeakWindow.self, forKey: .offPeak)
        isEnabled = try c.decode(Bool.self, forKey: .isEnabled)
    }

    /// The network filter for usage queries: nil = every network. A restricted plan always gives a list
    /// (possibly empty, which matches nothing); callers must not pass an empty list to the store, which reads it as "all".
    public var networkFilter: [String]? { appliesToAllNetworks ? nil : networkIDs }
}

/// Off-peak window, in local wall-clock hours. `startHour > endHour` wraps past midnight (e.g. 0 → 8 or 23 → 7).
public struct OffPeakWindow: Codable, Hashable, Sendable {
    public var startHour: Int
    public var endHour: Int
    public var limitBytes: UInt64

    public init(startHour: Int, endHour: Int, limitBytes: UInt64) {
        self.startHour = startHour
        self.endHour = endHour
        self.limitBytes = limitBytes
    }

    public func contains(hour: Int) -> Bool {
        if startHour == endHour { return false }
        if startHour < endHour { return hour >= startHour && hour < endHour }
        return hour >= startHour || hour < endHour
    }
}

public enum BillingCycle {
    /// The billing cycle containing `date`, for a plan resetting on `resetDay`.
    public static func interval(containing date: Date, resetDay: Int, calendar: Calendar) -> DateInterval {
        let day = max(1, min(31, resetDay))
        func resetDate(year: Int, month: Int) -> Date {
            var comps = DateComponents(year: year, month: month, day: 1)
            let firstOfMonth = calendar.date(from: comps)!
            let daysInMonth = calendar.range(of: .day, in: .month, for: firstOfMonth)!.count
            comps.day = min(day, daysInMonth)
            return calendar.startOfDay(for: calendar.date(from: comps)!)
        }
        let comps = calendar.dateComponents([.year, .month], from: date)
        var start = resetDate(year: comps.year!, month: comps.month!)
        if start > date {
            let prev = calendar.date(byAdding: .month, value: -1, to: calendar.date(from: DateComponents(year: comps.year, month: comps.month, day: 1))!)!
            let p = calendar.dateComponents([.year, .month], from: prev)
            start = resetDate(year: p.year!, month: p.month!)
        }
        let startComps = calendar.dateComponents([.year, .month], from: start)
        let nextMonth = calendar.date(byAdding: .month, value: 1, to: calendar.date(from: DateComponents(year: startComps.year, month: startComps.month, day: 1))!)!
        let n = calendar.dateComponents([.year, .month], from: nextMonth)
        let end = resetDate(year: n.year!, month: n.month!)
        return DateInterval(start: start, end: end)
    }
}

/// Computed status of a plan for its current cycle. All forecasts are estimates from recorded usage.
public struct PlanStatus: Equatable, Sendable {
    public var plan: DataPlan
    public var cycle: DateInterval
    public var usedBytes: UInt64
    public var offPeakUsedBytes: UInt64
    public var todayBytes: UInt64
    public var now: Date
    /// The calendar the cycle was computed with; "days left" counts its calendar days.
    public var calendar: Calendar

    public init(plan: DataPlan, cycle: DateInterval, usedBytes: UInt64, offPeakUsedBytes: UInt64 = 0, todayBytes: UInt64 = 0, now: Date,
                calendar: Calendar = .netora()) {
        self.plan = plan
        self.cycle = cycle
        self.usedBytes = usedBytes
        self.offPeakUsedBytes = offPeakUsedBytes
        self.todayBytes = todayBytes
        self.now = now
        self.calendar = calendar
    }

    public var remainingBytes: UInt64 { plan.limitBytes.minusClamped(usedBytes) }
    public var fractionUsed: Double { plan.limitBytes == 0 ? 0 : Double(usedBytes) / Double(plan.limitBytes) }

    public var elapsedDays: Double { max(now.timeIntervalSince(cycle.start), 0) / 86_400 }
    public var remainingDays: Double { max(cycle.end.timeIntervalSince(now), 0) / 86_400 }

    /// Calendar days left in the cycle, counting today: 30 at midnight on the first day of a 30-day cycle,
    /// 1 on its last day, 0 once it has ended. Counted in calendar days, so the 23- and 25-hour days at
    /// daylight-saving changes don't add or remove a day.
    public var remainingWholeDays: Int {
        guard now < cycle.end else { return 0 }
        let today = calendar.startOfDay(for: max(now, cycle.start))
        let end = calendar.startOfDay(for: cycle.end)
        let days = calendar.dateComponents([.day], from: today, to: end).day ?? 0
        // A cycle that ends during a day (not at midnight) still has that last partial day left.
        return max(0, days) + (end < cycle.end ? 1 : 0)
    }

    /// Average per day so far this cycle (uses at least one day to avoid absurd early projections).
    public var averageDailyBytes: Double { Double(usedBytes) / max(elapsedDays, 1) }

    /// Even split of what remains across the days left.
    public var recommendedDailyBytes: Double { Double(remainingBytes) / max(remainingDays, 1) }

    /// Estimate: usage at cycle end if the current average continues. Stops at UInt64.max instead of overflowing.
    public var projectedCycleBytes: UInt64 { usedBytes.plusEstimate(averageDailyBytes * remainingDays) }

    /// Estimate: when the allowance runs out at the current pace; nil if it would not before reset.
    public var estimatedExhaustion: Date? {
        if usedBytes >= plan.limitBytes { return now }
        guard averageDailyBytes > 0 else { return nil }
        let days = Double(remainingBytes) / averageDailyBytes
        let date = now.addingTimeInterval(days * 86_400)
        return date < cycle.end ? date : nil
    }

    public var level: Level {
        if fractionUsed >= 1 { return .exhausted }
        if fractionUsed >= plan.criticalThreshold { return .critical }
        if fractionUsed >= plan.warningThreshold { return .warning }
        return .normal
    }

    public enum Level: String, Sendable { case normal, warning, critical, exhausted }
}

/// The plan editor's state: the text and switches the user edits, plus the plan being edited.
/// `makePlan()` only changes what the user actually edited: a byte field whose text is unchanged keeps its
/// exact stored value, so renaming a plan can never round its allowance. Every enabled field is validated;
/// invalid input is reported, never turned into zero or "no limit".
public struct PlanDraft: Equatable, Sendable {
    public let original: DataPlan
    public var name: String
    public var limitText: String
    public var resetDay: Int
    public var warningThreshold: Double
    public var criticalThreshold: Double
    public var allNetworks: Bool
    public var networkIDs: [String]
    public var useDailyLimit: Bool
    public var dailyText: String
    public var useOffPeak: Bool
    public var offPeakStart: Int
    public var offPeakEnd: Int
    public var offPeakLimitText: String

    private let initialLimitText: String
    private let initialDailyText: String
    private let initialOffPeakLimitText: String

    public init(plan: DataPlan, style: UnitStyle) {
        original = plan
        name = plan.name
        limitText = ByteFormatter.editableString(plan.limitBytes, style: style)
        resetDay = plan.resetDay
        warningThreshold = plan.warningThreshold
        criticalThreshold = plan.criticalThreshold
        allNetworks = plan.appliesToAllNetworks
        networkIDs = plan.networkIDs
        useDailyLimit = plan.dailyLimitBytes != nil
        dailyText = plan.dailyLimitBytes.map { ByteFormatter.editableString($0, style: style) } ?? ""
        useOffPeak = plan.offPeak != nil
        offPeakStart = plan.offPeak?.startHour ?? 0
        offPeakEnd = plan.offPeak?.endHour ?? 8
        offPeakLimitText = plan.offPeak.map { ByteFormatter.editableString($0.limitBytes, style: style) } ?? ""
        initialLimitText = limitText
        initialDailyText = dailyText
        initialOffPeakLimitText = offPeakLimitText
    }

    public enum Problem: Equatable, Sendable {
        case missingName
        case allowance(ByteFormatter.InputError)
        case zeroAllowance
        case noNetworkSelected
        case dailyLimit(ByteFormatter.InputError)
        case zeroDailyLimit
        case offPeakAllowance(ByteFormatter.InputError)
        case zeroOffPeakAllowance
        case offPeakStartEqualsEnd
        case criticalBelowWarning

        /// Plain-language explanation shown under the form.
        public var message: String {
            switch self {
            case .missingName: return "Enter a name for the plan."
            case .allowance(let e): return "Monthly allowance: " + e.message
            case .zeroAllowance: return "Monthly allowance: enter an amount larger than 0."
            case .noNetworkSelected: return "Choose at least one network, or turn on “All networks”."
            case .dailyLimit(let e): return "Daily limit: " + e.message
            case .zeroDailyLimit: return "Daily limit: enter an amount larger than 0, or turn the daily limit off."
            case .offPeakAllowance(let e): return "Off-peak allowance: " + e.message
            case .zeroOffPeakAllowance: return "Off-peak allowance: enter an amount larger than 0, or turn off-peak off."
            case .offPeakStartEqualsEnd: return "Off-peak can’t start and end at the same hour."
            case .criticalBelowWarning: return "The critical alert must be at or above the warning alert."
            }
        }
    }

    /// Bytes for a field: the exact original value while its text is untouched, otherwise the parsed text.
    private func bytes(_ text: String, initialText: String, original: UInt64?) -> Result<UInt64, ByteFormatter.InputError> {
        if let original, text == initialText { return .success(original) }
        return ByteFormatter.parseBytes(text)
    }

    private var limitResult: Result<UInt64, ByteFormatter.InputError> {
        bytes(limitText, initialText: initialLimitText, original: original.limitBytes)
    }
    private var dailyResult: Result<UInt64, ByteFormatter.InputError> {
        bytes(dailyText, initialText: initialDailyText, original: original.dailyLimitBytes)
    }
    private var offPeakResult: Result<UInt64, ByteFormatter.InputError> {
        bytes(offPeakLimitText, initialText: initialOffPeakLimitText, original: original.offPeak?.limitBytes)
    }

    /// Everything that stops the plan from being saved, in form order. Empty means Save is allowed.
    public var problems: [Problem] {
        var out: [Problem] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(.missingName) }
        switch limitResult {
        case .failure(let e): out.append(.allowance(e))
        case .success(0): out.append(.zeroAllowance)
        case .success: break
        }
        // Compared as the whole percentages the sliders show: the two sliders have different ranges, so both at
        // "90%" can differ in the last floating-point digit (0.8999999999999999 vs 0.9).
        if AlertEngine.wholePercent(criticalThreshold) < AlertEngine.wholePercent(warningThreshold) {
            out.append(.criticalBelowWarning)
        }
        if !allNetworks && networkIDs.isEmpty { out.append(.noNetworkSelected) }
        if useDailyLimit {
            switch dailyResult {
            case .failure(let e): out.append(.dailyLimit(e))
            case .success(0): out.append(.zeroDailyLimit)
            case .success: break
            }
        }
        if useOffPeak {
            if offPeakStart == offPeakEnd { out.append(.offPeakStartEqualsEnd) }
            switch offPeakResult {
            case .failure(let e): out.append(.offPeakAllowance(e))
            case .success(0): out.append(.zeroOffPeakAllowance)
            case .success: break
            }
        }
        return out
    }

    /// The plan to save, or the problems that prevent saving.
    public func makePlan() -> Result<DataPlan, PlanDraftInvalid> {
        let problems = self.problems
        guard problems.isEmpty, case .success(let limit) = limitResult else { return .failure(PlanDraftInvalid(problems: problems)) }
        var p = original
        if name != original.name { p.name = name.trimmingCharacters(in: .whitespacesAndNewlines) }
        p.limitBytes = limit
        p.resetDay = resetDay
        p.warningThreshold = warningThreshold
        p.criticalThreshold = criticalThreshold
        p.appliesToAllNetworks = allNetworks
        // An all-networks plan stores an empty list, as earlier versions of NETORA expect; a restricted plan
        // always has at least one network (checked above).
        p.networkIDs = allNetworks ? [] : networkIDs
        if useDailyLimit, case .success(let daily) = dailyResult { p.dailyLimitBytes = daily } else { p.dailyLimitBytes = nil }
        if useOffPeak, case .success(let off) = offPeakResult {
            p.offPeak = OffPeakWindow(startHour: offPeakStart, endHour: offPeakEnd, limitBytes: off)
        } else {
            p.offPeak = nil
        }
        return .success(p)
    }
}

/// Returned by `PlanDraft.makePlan()` when the form has problems.
public struct PlanDraftInvalid: Error, Equatable, Sendable {
    public var problems: [PlanDraft.Problem]
    public var message: String { problems.map(\.message).joined(separator: " ") }
}
