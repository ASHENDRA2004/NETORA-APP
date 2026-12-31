import Foundation
import Testing
@testable import NetoraCore

// MOCK DATA NOTICE: synthetic plans, usage, apps and saved reports in in-memory databases only.
// Regression tests for the plans and reports findings of the QA review (R1–R12).

private func app(_ i: Int) -> AppIdentity {
    AppIdentity(id: "app:/App\(i).app", displayName: "App \(i)", bundlePath: nil, isSystem: false)
}

@Suite("R1: reports stop at the report date")
struct ReportCutoffTests {
    let c = cal("Asia/Colombo")

    /// 100 B on May 5 and 900 B on May 6. A May 5 report must show 100 B, also for the plan.
    func storeWithLaterTraffic() throws -> UsageStore {
        let store = try makeStore()
        var b = UsageBatch()
        let may5 = TimeBucket.start(for: date("2026-05-05 10:00"))
        let may6 = TimeBucket.start(for: date("2026-05-06 10:00"))
        b.add(UsageBucket(bucket: may5, networkID: "wifi:Home", rxBytes: 100, txBytes: 0))
        b.add(UsageBucket(bucket: may6, networkID: "wifi:Home", rxBytes: 900, txBytes: 0))
        b.add(AppBucket(bucket: may5, app: app(1), rxBytes: 60, txBytes: 0))
        b.add(AppBucket(bucket: may6, app: app(1), rxBytes: 800, txBytes: 0))
        b.addCoverage(bucket: may5, seconds: 900)
        b.addCoverage(bucket: may6, seconds: 900)
        try store.record(b)
        try store.savePlan(DataPlan(name: "Home", limitBytes: 10_000, resetDay: 1))
        return store
    }

    @Test func pastDailyReportPlanExcludesLaterTraffic() throws {
        let store = try storeWithLaterTraffic()
        let day = c.dayInterval(containing: date("2026-05-05 12:00"))
        let r = try ReportBuilder(store: store, calendar: c).weekly(for: day, now: date("2026-05-07 09:00"), id: "daily")
        #expect(r.totals.total == 100)
        #expect(r.plans.count == 1)
        #expect(r.plans[0].usedBytes == 100)
        #expect(r.plans[0].remainingBytes == 9_900)
    }

    @Test func reportBuiltDuringThePeriodReadsNothingAfterNow() throws {
        let store = try storeWithLaterTraffic()
        let week = c.weekInterval(containing: date("2026-05-05 12:00"))
        let builder = ReportBuilder(store: store, calendar: c)
        let r = try builder.weekly(for: week, now: date("2026-05-05 23:00"))
        #expect(r.totals.total == 100)
        #expect(r.days.map(\.total).reduce(0, +) == 100)
        #expect(r.topApps.first?.total == 60)
        #expect(r.unattributedAppBytes == 40)
        #expect(r.networks.map(\.total) == [100])
        #expect(r.plans[0].usedBytes == 100)

        let m = try builder.monthly(for: c.monthInterval(containing: date("2026-05-05 12:00")), now: date("2026-05-05 23:00"))
        #expect(m.totals.total == 100)
        #expect(m.plans[0].usedBytes == 100)
    }

    @Test func planStatusUpToCutoff() throws {
        let store = try storeWithLaterTraffic()
        let plan = try store.plans()[0]
        let calc = PlanCalculator(store: store, calendar: c)
        let atEndOfMay5 = try calc.status(for: plan, upTo: date("2026-05-06 00:00"))
        #expect(atEndOfMay5.usedBytes == 100)
        #expect(atEndOfMay5.todayBytes == 100)
        #expect(atEndOfMay5.cycle.start == date("2026-05-01 00:00"))
        let live = try calc.status(for: plan, now: date("2026-05-05 18:00"))
        #expect(live.usedBytes == 100)
        let later = try calc.status(for: plan, now: date("2026-05-07 00:00"))
        #expect(later.usedBytes == 1_000)
    }

    @Test func editedAllowanceIsLabelledAsCurrentSettings() throws {
        let store = try storeWithLaterTraffic()
        var plan = try store.plans()[0]
        plan.limitBytes = 500 // edited after the period
        try store.savePlan(plan)
        let day = c.dayInterval(containing: date("2026-05-05 12:00"))
        let built = date("2026-05-07 09:00")
        let r = try ReportBuilder(store: store, calendar: c).weekly(for: day, now: built)
        #expect(r.plans[0].limitBytes == 500)
        #expect(r.plans[0].usedBytes == 100)
        let note = SavedReport.planSettingsNote(periodEnd: day.end, generatedAt: r.generatedAt, formatDate: { _ in "7 May 2026" })
        #expect(note.contains("plan settings as they were on 7 May 2026"))
        let liveNote = SavedReport.planSettingsNote(periodEnd: day.end, generatedAt: date("2026-05-05 18:00"), formatDate: { _ in "5 May" })
        #expect(liveNote.contains("current plan settings"))
    }
}

@Suite("R2/R3: byte input and plan editing")
struct ByteInputTests {
    @Test func editingOnlyTheNameKeepsEveryStoredByte() {
        let plan = DataPlan(name: "Home", limitBytes: 123_456_789_000, dailyLimitBytes: 1_234_567_891,
                            offPeak: OffPeakWindow(startHour: 0, endHour: 8, limitBytes: 98_765_432_101))
        for style in UnitStyle.allCases {
            var draft = PlanDraft(plan: plan, style: style)
            draft.name = "Home (renamed)"
            guard case .success(let saved) = draft.makePlan() else {
                Issue.record("valid draft was rejected: \(draft.problems)")
                continue
            }
            #expect(saved.name == "Home (renamed)")
            #expect(saved.limitBytes == 123_456_789_000)
            #expect(saved.dailyLimitBytes == 1_234_567_891)
            #expect(saved.offPeak?.limitBytes == 98_765_432_101)
            #expect(saved.id == plan.id)
        }
    }

    @Test func editableTextIsExact() {
        #expect(ByteFormatter.editableString(123_456_789_000, style: .decimal) == "123.456789 GB")
        #expect(ByteFormatter.editableString(107_374_182_400, style: .binary) == "100 GiB")
        #expect(ByteFormatter.editableString(100_000_000_000, style: .binary) == "100 GB")
        #expect(ByteFormatter.editableString(0) == "0 B")
        let samples: [UInt64] = [0, 1, 999, 1_000, 1_023, 1_024, 1_536, 123_456_789_000, 100_000_000_000, 107_374_182_400,
                                 1_000_000_000_000_000, 1 << 50, 18_446_744_073_709_551_615, 9_007_199_254_740_993, 987_654_321_987]
        var rng = SystemRandomNumberGenerator()
        let random = (0..<200).map { _ in UInt64.random(in: 0...UInt64.max, using: &rng) >> UInt64.random(in: 0...63, using: &rng) }
        for v in samples + random {
            for style in UnitStyle.allCases {
                let text = ByteFormatter.editableString(v, style: style)
                #expect(ByteFormatter.parse(text) == v, "\(v) → \(text)")
            }
        }
    }

    @Test func everythingTheFormatterPrintsParsesBack() {
        #expect(ByteFormatter.parse("1.00 PB") == 1_000_000_000_000_000)
        #expect(ByteFormatter.parse("2.50 PiB") == 5 << 49)
        let samples: [UInt64] = [0, 5, 999, 1_000, 12_345, 999_999, 123_456_789_000, 1_000_000_000_000_000,
                                 5_000_000_000_000_000_000, UInt64.max - 1, UInt64.max]
        for v in samples {
            for style in UnitStyle.allCases {
                let text = ByteFormatter.string(v, style: style)
                guard let parsed = ByteFormatter.parse(text) else {
                    Issue.record("formatter output “\(text)” did not parse")
                    continue
                }
                // The formatter shows three significant digits; the parsed value is that rounded amount.
                let error = abs(Double(parsed) - Double(v))
                #expect(error <= max(1, Double(v) * 0.006), "\(v) → \(text) → \(parsed)")
            }
        }
    }

    @Test func separatorsAndUnits() {
        #expect(ByteFormatter.parse("123,456,789,000") == 123_456_789_000)
        #expect(ByteFormatter.parse("1,000 GB") == 1_000_000_000_000)
        #expect(ByteFormatter.parse("1,5 GB") == 1_500_000_000)
        #expect(ByteFormatter.parse("1.5TB") == 1_500_000_000_000)
        #expect(ByteFormatter.parse("500 mib") == 500 << 20)
        #expect(ByteFormatter.parse("0.5 B") == 1) // half a byte rounds up
        #expect(ByteFormatter.parse(".5 KB") == 500)
        #expect(ByteFormatter.parse("1,23,4 GB") == nil)
        #expect(ByteFormatter.parse("1.2.3 GB") == nil)
        #expect(ByteFormatter.parseBytes("12 parsecs") == .failure(.unknownUnit("parsecs")))
    }

    @Test func hugeAndInvalidInputIsRejectedWithoutCrashing() {
        #expect(ByteFormatter.parse("18446744073709551615") == UInt64.max)
        #expect(ByteFormatter.parseBytes("18446744073709551616") == .failure(.tooLarge))
        #expect(ByteFormatter.parseBytes("18447 PB") == .failure(.tooLarge))
        #expect(ByteFormatter.parseBytes("16384 PiB") == .failure(.tooLarge))
        #expect(ByteFormatter.parseBytes("1" + String(repeating: "0", count: 30) + " GB") == .failure(.tooLarge))
        #expect(ByteFormatter.parseBytes("99999999999999999999999999999999999999") == .failure(.tooLarge))
        for bad in ["1e30", "1e30 GB", "NaN", "nan GB", "inf", "infinity TB", "-5 GB", "−5 GB", "", "   ", "GB", "..", "1..5 GB", "0x10 GB"] {
            #expect(ByteFormatter.parse(bad) == nil, "“\(bad)” should be rejected")
        }
        #expect(ByteFormatter.parseBytes("1." + String(repeating: "1", count: 19) + " GB") == .failure(.tooManyDecimals))
        #expect(ByteFormatter.parse("1." + String(repeating: "9", count: 18) + " PB") == 2_000_000_000_000_000)

        #expect(ByteFormatter.exactBytes(.nan) == nil)
        #expect(ByteFormatter.exactBytes(.infinity) == nil)
        #expect(ByteFormatter.exactBytes(-.infinity) == nil)
        #expect(ByteFormatter.exactBytes(-1) == nil)
        #expect(ByteFormatter.exactBytes(1e30) == nil)
        #expect(ByteFormatter.exactBytes(Double(UInt64.max)) == nil) // 2^64 after rounding: out of range
        #expect(ByteFormatter.exactBytes(1.6) == 2)
        #expect(ByteFormatter.exactBytes(9_007_199_254_740_992) == 9_007_199_254_740_992)

        #expect(UInt64(10).plusEstimate(.nan) == 10)
        #expect(UInt64(10).plusEstimate(.infinity) == 10)
        #expect(UInt64(10).plusEstimate(1e30) == UInt64.max)
        #expect((UInt64.max - 1).plusEstimate(10) == UInt64.max)
        #expect(ByteFormatter.string(UInt64.max) == "18446 PB")
        #expect(ByteFormatter.string(UInt64.max, style: .binary) == "16383 PiB")
        #expect(ByteFormatter.string(.nan).hasSuffix(" B"))
    }

    @Test func hugeProjectionsDoNotTrap() {
        let plan = DataPlan(name: "Huge", limitBytes: UInt64.max)
        let s = PlanStatus(plan: plan, cycle: DateInterval(start: date("2026-12-01 00:00"), end: date("2027-01-01 00:00")),
                           usedBytes: UInt64.max - 10, now: date("2026-12-02 00:00"), calendar: cal("Asia/Colombo"))
        #expect(s.projectedCycleBytes == UInt64.max)
    }

    @Test func draftRejectsInvalidAndZeroAllowances() {
        var d = PlanDraft(plan: DataPlan(name: "Home", limitBytes: 100_000_000_000), style: .decimal)
        d.limitText = "0 GB"
        #expect(d.problems == [.zeroAllowance])
        d.limitText = "lots"
        #expect(d.problems == [.allowance(.notANumber)])
        d.limitText = "99999999999 PB"
        #expect(d.problems == [.allowance(.tooLarge)])
        d.limitText = "1e30"
        #expect(!d.problems.isEmpty)
        if case .success = d.makePlan() { Issue.record("an invalid allowance was saved") }
        d.limitText = "250 GB"
        #expect(d.problems.isEmpty)
        if case .success(let p) = d.makePlan() { #expect(p.limitBytes == 250_000_000_000) } else { Issue.record("valid draft rejected") }
        d.name = "  "
        #expect(d.problems == [.missingName])
        for p in d.problems { #expect(!p.message.isEmpty) }
    }
}

@Suite("R4: plan scope and optional limits")
struct PlanScopeTests {
    let c = cal("Asia/Colombo")

    @Test func restrictedPlanNeedsANetwork() {
        var d = PlanDraft(plan: DataPlan(name: "Home", limitBytes: 1_000_000), style: .decimal)
        d.allNetworks = false
        #expect(d.problems == [.noNetworkSelected])
        if case .success = d.makePlan() { Issue.record("a plan without networks was saved") }
        d.networkIDs = ["wifi:Home"]
        guard case .success(let p) = d.makePlan() else { Issue.record("valid plan rejected"); return }
        #expect(!p.appliesToAllNetworks)
        #expect(p.networkIDs == ["wifi:Home"])
        #expect(p.networkFilter == ["wifi:Home"])

        var all = PlanDraft(plan: p, style: .decimal)
        all.allNetworks = true
        guard case .success(let q) = all.makePlan() else { Issue.record("valid plan rejected"); return }
        #expect(q.appliesToAllNetworks && q.networkIDs.isEmpty && q.networkFilter == nil)
    }

    @Test func enabledOptionalFieldsAreValidated() {
        var d = PlanDraft(plan: DataPlan(name: "Home", limitBytes: 1_000_000), style: .decimal)
        d.useDailyLimit = true
        d.dailyText = "three gigs"
        #expect(d.problems == [.dailyLimit(.notANumber)])
        d.dailyText = "0"
        #expect(d.problems == [.zeroDailyLimit])
        d.dailyText = "3 GB"
        d.useOffPeak = true
        d.offPeakStart = 2
        d.offPeakEnd = 2
        d.offPeakLimitText = ""
        #expect(d.problems == [.offPeakStartEqualsEnd, .offPeakAllowance(.empty)])
        d.offPeakEnd = 7
        d.offPeakLimitText = "50 GB"
        d.criticalThreshold = 0.7
        d.warningThreshold = 0.8
        #expect(d.problems == [.criticalBelowWarning])
        d.criticalThreshold = 0.9
        guard case .success(let p) = d.makePlan() else { Issue.record("valid plan rejected"); return }
        #expect(p.dailyLimitBytes == 3_000_000_000)
        #expect(p.offPeak == OffPeakWindow(startHour: 2, endHour: 7, limitBytes: 50_000_000_000))

        // Turning a limit off removes it; it does not keep a stale value.
        var off = PlanDraft(plan: p, style: .decimal)
        off.useDailyLimit = false
        off.useOffPeak = false
        guard case .success(let q) = off.makePlan() else { Issue.record("valid plan rejected"); return }
        #expect(q.dailyLimitBytes == nil && q.offPeak == nil)
    }

    @Test func emptyRestrictedPlanCountsNothing() throws {
        let store = try makeStore()
        var b = UsageBatch()
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-02 13:00")), networkID: "wifi:Cafe", rxBytes: 9_999, txBytes: 0))
        try store.record(b)
        let plan = DataPlan(name: "Nothing", limitBytes: 10_000, appliesToAllNetworks: false, networkIDs: [])
        try store.savePlan(plan)
        let s = try PlanCalculator(store: store, calendar: c).status(for: plan, now: date("2026-12-05 10:00"))
        #expect(s.usedBytes == 0)
        #expect(s.todayBytes == 0)
        let r = try ReportBuilder(store: store, calendar: c).weekly(for: c.weekInterval(containing: date("2026-12-02 00:00")),
                                                                     now: date("2026-12-09 00:00"))
        #expect(r.totals.total == 9_999)
        #expect(r.plans.first?.usedBytes == 0)
    }

    @Test func plansSavedBeforeTheScopeFlagKeepTheirMeaning() throws {
        let id = UUID()
        func json(_ ids: String) -> Data {
            Data("""
            {"id":"\(id.uuidString)","name":"Old","limitBytes":1000,"resetDay":1,"warningThreshold":0.8,
             "criticalThreshold":0.95,"networkIDs":\(ids),"isEnabled":true}
            """.utf8)
        }
        let all = try JSONDecoder().decode(DataPlan.self, from: json("[]"))
        #expect(all.appliesToAllNetworks && all.networkFilter == nil)
        let some = try JSONDecoder().decode(DataPlan.self, from: json("[\"wifi:Home\"]"))
        #expect(!some.appliesToAllNetworks && some.networkFilter == ["wifi:Home"])
        let again = try JSONDecoder().decode(DataPlan.self, from: try JSONEncoder().encode(some))
        #expect(again == some)
    }

    @Test func planListingAForgottenNetworkStillCounts() throws {
        let store = try makeStore()
        var b = UsageBatch()
        let bucket = TimeBucket.start(for: date("2026-12-02 13:00"))
        b.add(UsageBucket(bucket: bucket, networkID: "wifi:Home", rxBytes: 700, txBytes: 0))
        b.add(UsageBucket(bucket: bucket, networkID: "wifi:Cafe", rxBytes: 50, txBytes: 0))
        b.networks = [NetworkProfile(id: "wifi:Home", name: "Home", kind: .wifi, firstSeen: Date(), lastSeen: Date())]
        try store.record(b)
        try store.savePlan(DataPlan(name: "Home", limitBytes: 10_000, networkIDs: ["wifi:Home"]))
        let newID = try store.forgetNetworkName(id: "wifi:Home")
        #expect(NetworkProfile.isForgotten(newID))
        let plan = try store.plans()[0]
        #expect(plan.networkIDs == [newID])
        #expect(!plan.appliesToAllNetworks)
        let s = try PlanCalculator(store: store, calendar: c).status(for: plan, now: date("2026-12-05 10:00"))
        #expect(s.usedBytes == 700)
        // The editor keeps the forgotten network selected, so saving an untouched plan keeps counting it.
        var d = PlanDraft(plan: plan, style: .decimal)
        d.name = "Home plan"
        guard case .success(let saved) = d.makePlan() else { Issue.record("valid plan rejected"); return }
        #expect(saved.networkIDs == [newID])
    }
}

@Suite("R5: days left across daylight-saving changes")
struct DaysLeftTests {
    let newYork = cal("America/New_York")
    func ny(_ s: String) -> Date { date(s, tz: "America/New_York") }

    func daysLeft(at now: Date) -> Int {
        let plan = DataPlan(name: "Home", limitBytes: 1_000, resetDay: 1)
        let cycle = BillingCycle.interval(containing: now, resetDay: 1, calendar: newYork)
        return PlanStatus(plan: plan, cycle: cycle, usedBytes: 0, now: now, calendar: newYork).remainingWholeDays
    }

    @Test func novemberFallBack() {
        // Nov 1 2026 has 25 hours in New York; the 30-day cycle used to show 31 days.
        #expect(daysLeft(at: ny("2026-11-01 00:00")) == 30)
        #expect(daysLeft(at: ny("2026-11-01 12:00")) == 30)
        #expect(daysLeft(at: ny("2026-11-15 12:00")) == 16)
        #expect(daysLeft(at: ny("2026-11-30 23:59")) == 1)
    }

    @Test func marchSpringForward() {
        // Mar 14 2027 has 23 hours in New York; late on Mar 13 the old count lost a day.
        #expect(daysLeft(at: ny("2027-03-01 00:00")) == 31)
        #expect(daysLeft(at: ny("2027-03-13 23:30")) == 19)
        #expect(daysLeft(at: ny("2027-03-14 00:00")) == 18)
        #expect(daysLeft(at: ny("2027-03-14 12:00")) == 18)
        #expect(daysLeft(at: ny("2027-03-31 23:00")) == 1)
    }

    @Test func calculatorUsesItsCalendar() throws {
        let store = try makeStore()
        let plan = DataPlan(name: "Home", limitBytes: 1_000, resetDay: 1)
        let s = try PlanCalculator(store: store, calendar: newYork).status(for: plan, now: ny("2026-11-01 00:00"))
        #expect(s.remainingWholeDays == 30)
    }
}

@Suite("R6: export titles match the report type")
struct ExportTitleTests {
    let c = cal("Asia/Colombo")

    @Test func allFourModes() throws {
        let store = try makeStore()
        var b = UsageBatch()
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-02 10:00")), networkID: "n", rxBytes: 1_000, txBytes: 0))
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-11-02 10:00")), networkID: "n", rxBytes: 400, txBytes: 0))
        try store.record(b)
        let builder = ReportBuilder(store: store, calendar: c)
        let now = date("2027-01-05 00:00")

        let week = try builder.weekly(for: c.weekInterval(containing: date("2026-12-02 00:00")), now: now)
        let weekly = ReportExporter.csv(week, period: .weekly, calendar: c)
        #expect(weekly.hasPrefix("NETORA Weekly Report,"))
        #expect(weekly.contains("previous_week_total,"))
        #expect(weekly.contains("compared_with,previous week"))

        let day = try builder.weekly(for: c.dayInterval(containing: date("2026-12-02 00:00")), now: now, id: "daily")
        let daily = ReportExporter.csv(day, period: .daily, calendar: c)
        #expect(daily.hasPrefix("NETORA Daily Report,2026-12-02,2026-12-02"))
        #expect(daily.contains("previous_day_total,"))
        #expect(daily.contains("compared_with,previous day"))
        #expect(!daily.contains("Weekly") && !daily.contains("week"))

        let range = DateInterval(start: date("2026-11-20 00:00"), end: date("2026-12-04 00:00"))
        let period = ReportPeriod.custom(days: c.dayStarts(in: range).count)
        let custom = ReportExporter.csv(try builder.weekly(for: range, now: now, id: "custom"), period: period, calendar: c)
        #expect(custom.hasPrefix("NETORA Usage Report,2026-11-20,2026-12-03"))
        #expect(custom.contains("previous_period_total,"))
        #expect(custom.contains("compared_with,previous 14 days"))
        #expect(!custom.contains("Weekly") && !custom.contains("week"))

        let month = try builder.monthly(for: c.monthInterval(containing: date("2026-12-02 00:00")), now: now)
        let monthly = ReportExporter.csv(month, calendar: c)
        #expect(monthly.hasPrefix("NETORA Monthly Report,"))
        #expect(monthly.contains("previous_month_total,400"))
        #expect(!monthly.contains("Weekly"))

        #expect(ReportPeriod.daily.title == "Daily Report")
        #expect(ReportPeriod.custom(days: 1).comparisonLabel == "previous day")
    }
}

@Suite("R7: saved reports are never silently replaced")
struct SavedReportTests {
    let c = cal("Asia/Colombo")

    func savedWeekly(_ store: UsageStore) throws -> (WeeklyReport, StoredReport) {
        var b = UsageBatch()
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-02 10:00")), networkID: "n", rxBytes: 1_234, txBytes: 0))
        try store.record(b)
        let week = c.weekInterval(containing: date("2026-12-02 00:00"))
        let r = try ReportBuilder(store: store, calendar: c).weekly(for: week, now: date("2026-12-08 08:00"))
        let stored = StoredReport(id: r.id, kind: ReportKind.weekly.rawValue, periodStart: r.periodStart, periodEnd: r.periodEnd,
                                  generatedAt: r.generatedAt, json: try ReportExporter.json(r))
        try store.saveReport(stored)
        return (r, stored)
    }

    @Test func savedCopyIsUsedEvenAfterPruning() throws {
        let store = try makeStore()
        let (original, stored) = try savedWeekly(store)
        try store.prune(before: date("2027-06-01 00:00"))
        let loaded = try SavedReport.weekly(try store.report(id: stored.id))
        #expect(loaded.totals.total == 1_234)
        #expect(loaded == original)
        #expect(try store.report(id: "weekly-1999-01-01") == nil)
    }

    @Test func unreadableOrMissingCopyIsAPlainError() throws {
        let store = try makeStore()
        let (_, stored) = try savedWeekly(store)
        var future = stored
        future.json = Data(#"{"format": 99, "payload": "something new"}"#.utf8)
        do {
            _ = try SavedReport.weekly(future)
            Issue.record("an unreadable report was accepted")
        } catch let e as SavedReportError {
            guard case .unreadable = e else { Issue.record("wrong error \(e)"); return }
            let message = e.errorDescription ?? ""
            #expect(message.contains("couldn’t be opened"))
            #expect(!message.contains("keyNotFound") && !message.contains("DecodingError") && !message.contains("{"))
        }
        #expect(throws: SavedReportError.missing) { _ = try SavedReport.monthly(nil) }
        #expect(SavedReport.rebuiltNotice(rebuiltAt: Date(), formatDate: { _ in "today" }).hasPrefix("Rebuilt on today"))
    }

    @Test func reportsSavedByEarlierVersionsStillOpen() throws {
        let store = try makeStore()
        let (_, stored) = try savedWeekly(store)
        // Remove the fields added in this version, as in a report saved by 1.0.2.
        var root = try JSONSerialization.jsonObject(with: stored.json) as! [String: Any]
        root.removeValue(forKey: "otherAppsBytes")
        root.removeValue(forKey: "otherAppsCount")
        var coverage = root["coverage"] as! [String: Any]
        coverage.removeValue(forKey: "daysWithRecoveredDataOnly")
        root["coverage"] = coverage
        var old = stored
        old.json = try JSONSerialization.data(withJSONObject: root)
        let r = try SavedReport.weekly(old)
        #expect(r.otherAppsBytes == nil)
        #expect(r.coverage.daysWithRecoveredDataOnly == nil)
        #expect(r.totals.total == 1_234)
    }
}

@Suite("R8: only the newest load publishes")
struct LatestRequestTests {
    @Test func olderResultArrivingLastIsIgnored() {
        var gate = LatestRequest()
        let first = gate.begin()
        let second = gate.begin()
        // Completion in reverse order: the second finishes first, then the first.
        #expect(gate.isCurrent(second))
        #expect(!gate.isCurrent(first))
        gate.invalidate()
        #expect(!gate.isCurrent(second))
        let third = gate.begin()
        #expect(gate.isCurrent(third))
    }
}

@Suite("R9: app lists add up")
struct AppListTests {
    let c = cal("Asia/Colombo")

    func storeWith16Apps() throws -> (UsageStore, UInt64) {
        let store = try makeStore()
        var b = UsageBatch()
        let bucket = TimeBucket.start(for: date("2026-12-02 10:00"))
        var appSum: UInt64 = 0
        for i in 1...16 {
            let bytes = UInt64(i * 100)
            appSum += bytes
            b.add(AppBucket(bucket: bucket, app: app(i), rxBytes: bytes, txBytes: 0))
        }
        b.add(UsageBucket(bucket: bucket, networkID: "n", rxBytes: appSum + 5_000, txBytes: 0))
        try store.record(b)
        return (store, appSum)
    }

    @Test func monthlyWith16Apps() throws {
        let (store, appSum) = try storeWith16Apps()
        let m = try ReportBuilder(store: store, calendar: c).monthly(for: c.monthInterval(containing: date("2026-12-02 00:00")),
                                                                      now: date("2027-01-02 00:00"))
        let apps = m.appBreakdown
        #expect(apps.listed.count == ReportBuilder.monthlyAppLimit)
        #expect(apps.otherCount == 1)
        #expect(apps.otherBytes == 100) // the smallest app
        #expect(apps.unattributedBytes == 5_000)
        let listedSum = apps.listed.reduce(UInt64(0)) { $0 + $1.total }
        #expect(listedSum + apps.otherBytes + apps.unattributedBytes == m.totals.total)
        #expect(listedSum + apps.otherBytes == appSum)
        #expect(apps.excessOverTotal == 0)

        let csv = ReportExporter.csv(m, calendar: c)
        let section = csv.components(separatedBy: "application,downloaded_bytes,uploaded_bytes,total_bytes\n")[1]
            .components(separatedBy: "\n\n")[0].split(separator: "\n")
        #expect(section.count == ReportBuilder.monthlyAppLimit + 2)
        #expect(section.contains("Other apps (1 app),,,100"))
        #expect(section.contains("Unattributed traffic,,,5000"))
        let csvSum = section.compactMap { UInt64($0.split(separator: ",", omittingEmptySubsequences: false).last ?? "") }.reduce(0, +)
        #expect(csvSum == m.totals.total)

        // A saved and reopened report gives the same rows.
        let decoded = try ReportExporter.decoder().decode(MonthlyReport.self, from: try ReportExporter.json(m))
        #expect(decoded.appBreakdown == apps)
    }

    @Test func weeklyListsTenAndGroupsTheRest() throws {
        let (store, _) = try storeWith16Apps()
        let w = try ReportBuilder(store: store, calendar: c).weekly(for: c.weekInterval(containing: date("2026-12-02 00:00")),
                                                                     now: date("2026-12-08 00:00"))
        let apps = w.appBreakdown
        #expect(apps.listed.count == 10)
        #expect(apps.otherCount == 6)
        let smallestSix: UInt64 = 100 + 200 + 300 + 400 + 500 + 600
        #expect(apps.otherBytes == smallestSix)
        let listedSum: UInt64 = apps.listed.reduce(0) { $0 + $1.total }
        #expect(listedSum + apps.otherBytes + apps.unattributedBytes == w.totals.total)
    }

    @Test func olderSavedReportsDeriveTheOtherRow() {
        // 1.0.2 saved 15 monthly apps and no "other" figure; unattributed was computed from all apps.
        let top = (1...15).reversed().map { AppUsage(app: app($0), rxBytes: UInt64($0 * 100), txBytes: 0) }
        let listedSum = top.reduce(UInt64(0)) { $0 + $1.total }
        let apps = AppBreakdown(topApps: top, otherBytes: nil, otherCount: nil, unattributedBytes: 5_000,
                                totalBytes: listedSum + 100 + 5_000, limit: 15)
        #expect(apps.otherBytes == 100)
        #expect(apps.otherLabel == "Other apps")
        let fewer = AppBreakdown(topApps: top, otherBytes: nil, otherCount: nil, unattributedBytes: 5_000,
                                 totalBytes: listedSum + 100 + 5_000, limit: 10)
        #expect(fewer.listed.count == 10)
        #expect(fewer.listed.reduce(UInt64(0)) { $0 + $1.total } + fewer.otherBytes + fewer.unattributedBytes == listedSum + 5_100)
    }

    @Test func appCountsLargerThanTheNetworkTotalAreReported() {
        let apps = AppBreakdown(allApps: [AppUsage(app: app(1), rxBytes: 1_200, txBytes: 0)], totalBytes: 1_000, limit: 10)
        #expect(apps.unattributedBytes == 0)
        #expect(apps.excessOverTotal == 200)
    }
}

@Suite("R10: PDF pagination")
struct PageLayoutTests {
    @Test func longListsContinueOnNewPages() {
        var blocks = [PageLayout.Block(height: 150), PageLayout.Block(height: 200)]
        blocks += (0..<60).map { _ in PageLayout.Block(height: 22, section: "Networks") }
        blocks += (0..<12).map { _ in PageLayout.Block(height: 40, section: "Plans") }
        blocks.append(PageLayout.Block(height: 80))
        let pageHeight = 600.0, spacing = 10.0, heading = 12.0
        let pages = PageLayout.paginate(blocks, pageHeight: pageHeight, spacing: spacing, headingHeight: { _ in heading })
        #expect(pages.count > 2)
        // Every block placed exactly once, in order.
        #expect(pages.flatMap { $0 }.map(\.block) == Array(blocks.indices))
        for page in pages {
            var used = 0.0
            for (i, p) in page.enumerated() {
                if i > 0 { used += spacing }
                if p.headingBefore { used += heading + spacing }
                used += blocks[p.block].height
            }
            #expect(used <= pageHeight)
            // A page that starts inside a list repeats the list's heading.
            if let first = page.first, blocks[first.block].section != nil { #expect(first.headingBefore) }
        }
        // Headings appear only at the start of a section or a page.
        let flat = pages.flatMap { $0 }
        let headed = flat.filter(\.headingBefore).map(\.block)
        let starts = pages.compactMap { $0.first }.filter { blocks[$0.block].section != nil }.map(\.block)
        #expect(Set(headed) == Set([2, 62] + starts))
    }

    @Test func headingIsNotLeftAloneAtTheBottom() {
        let blocks = [PageLayout.Block(height: 585), PageLayout.Block(height: 20, section: "Apps")]
        let pages = PageLayout.paginate(blocks, pageHeight: 600, spacing: 0, headingHeight: { _ in 12 })
        #expect(pages.count == 2)
        #expect(pages[1] == [PageLayout.Placement(block: 1, headingBefore: true)])
    }

    @Test func oversizedBlockGetsItsOwnPage() {
        let blocks = [PageLayout.Block(height: 100), PageLayout.Block(height: 900), PageLayout.Block(height: 100)]
        let pages = PageLayout.paginate(blocks, pageHeight: 600, spacing: 10, headingHeight: { _ in 0 })
        #expect(pages.map { $0.map(\.block) } == [[0], [1], [2]])
    }
}

@Suite("R12: coverage wording")
struct CoverageWordingTests {
    let c = cal("Asia/Colombo")

    @Test func recoveredBytesWithoutMonitoringAreNotCalledNoData() throws {
        let store = try makeStore()
        var b = UsageBatch()
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-02 10:00")), networkID: NetworkProfile.unattributedID,
                          rxBytes: 100, txBytes: 0, approximateBytes: 100))
        try store.record(b)
        let day = c.dayInterval(containing: date("2026-12-02 00:00"))
        let r = try ReportBuilder(store: store, calendar: c).weekly(for: day, now: date("2026-12-05 00:00"), id: "daily")
        #expect(r.coverage.monitoredSeconds == 0)
        #expect(r.coverage.daysWithoutData.isEmpty)
        #expect(r.coverage.daysWithRecoveredDataOnly == [day.start])
        let text = r.coverage.sentences(days: r.days, bytes: { "\($0) B" }, day: { _ in "Wed 2" }).joined(separator: " ")
        #expect(text.contains("no continuous monitoring"))
        #expect(text.contains("100 B"))
        #expect(!text.contains("No data"))
    }

    @Test func emptyDaysAndRecoveredDaysAreSeparate() throws {
        let store = try makeStore()
        var b = UsageBatch()
        let monitored = TimeBucket.start(for: date("2026-12-01 10:00"))
        b.add(UsageBucket(bucket: monitored, networkID: "n", rxBytes: 1_000, txBytes: 0))
        b.addCoverage(bucket: monitored, seconds: 900)
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-02 10:00")), networkID: NetworkProfile.unattributedID,
                          rxBytes: 300, txBytes: 0, approximateBytes: 300))
        try store.record(b)
        let range = DateInterval(start: date("2026-12-01 00:00"), end: date("2026-12-04 00:00"))
        let r = try ReportBuilder(store: store, calendar: c).weekly(for: range, now: date("2026-12-10 00:00"), id: "custom")
        #expect(r.coverage.daysWithRecoveredDataOnly == [date("2026-12-02 00:00")])
        #expect(r.coverage.daysWithoutData == [date("2026-12-03 00:00")])
        let text = r.coverage.sentences(days: r.days, bytes: { "\($0) B" }, day: { _ in "D" }).joined(separator: " ")
        #expect(text.contains("No continuous monitoring on 1 day(s)"))
        #expect(text.contains("No data for 1 day(s)"))
        #expect(!r.coverage.isComplete)
    }

    @Test func olderSavedCoverageIsSplitFromDailyFigures() {
        let d1 = date("2026-12-01 00:00"), d2 = date("2026-12-02 00:00")
        let days = [DayUsage(day: d1, rxBytes: 100, txBytes: 0, monitoredSeconds: 0), DayUsage(day: d2, rxBytes: 0, txBytes: 0, monitoredSeconds: 0)]
        let old = Coverage(monitoredSeconds: 0, periodSeconds: 172_800, daysWithoutData: [d1, d2], daysWithRecoveredDataOnly: nil, approximateBytes: 100)
        let split = old.split(days: days)
        #expect(split.empty == [d2])
        #expect(split.recoveredOnly == [d1])
    }
}
