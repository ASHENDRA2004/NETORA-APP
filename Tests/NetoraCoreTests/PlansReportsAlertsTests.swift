import Foundation
import Testing
@testable import NetoraCore

// MOCK DATA NOTICE: synthetic plans, usage and schedules.

@Suite("Billing cycles & plans")
struct PlanTests {
    let c = cal("Asia/Colombo")

    @Test func cycleOnFirstOfMonth() {
        let i = BillingCycle.interval(containing: date("2026-12-08 12:00"), resetDay: 1, calendar: c)
        #expect(i.start == date("2026-12-01 00:00"))
        #expect(i.end == date("2027-01-01 00:00"))
    }

    @Test func cycleBeforeResetDayBelongsToPreviousMonth() {
        let i = BillingCycle.interval(containing: date("2026-12-08 12:00"), resetDay: 15, calendar: c)
        #expect(i.start == date("2026-11-15 00:00"))
        #expect(i.end == date("2026-12-15 00:00"))
    }

    @Test func resetDayClampsToShortMonths() {
        let i = BillingCycle.interval(containing: date("2027-02-28 12:00"), resetDay: 31, calendar: c)
        #expect(i.start == date("2027-02-28 00:00"))
        #expect(i.end == date("2027-03-31 00:00"))
        let j = BillingCycle.interval(containing: date("2027-02-27 12:00"), resetDay: 31, calendar: c)
        #expect(j.start == date("2027-01-31 00:00"))
    }

    @Test func resetsExactlyAtMidnight() {
        let before = BillingCycle.interval(containing: date("2026-12-31 23:59"), resetDay: 1, calendar: c)
        let after = BillingCycle.interval(containing: date("2027-01-01 00:00"), resetDay: 1, calendar: c)
        #expect(before.end == after.start)
    }

    @Test func statusMath() {
        let plan = DataPlan(name: "Home", limitBytes: 100_000_000_000, resetDay: 1)
        let cycle = DateInterval(start: date("2026-12-01 00:00"), end: date("2026-12-31 00:00")) // 30 days
        let s = PlanStatus(plan: plan, cycle: cycle, usedBytes: 40_000_000_000, now: date("2026-12-11 00:00"))
        #expect(s.remainingBytes == 60_000_000_000)
        #expect(abs(s.averageDailyBytes - 4_000_000_000) < 1)
        #expect(abs(s.recommendedDailyBytes - 3_000_000_000) < 1)
        #expect(s.projectedCycleBytes == 120_000_000_000)
        #expect(s.estimatedExhaustion! < cycle.end)
        #expect(s.level == .normal)
        let over = PlanStatus(plan: plan, cycle: cycle, usedBytes: 120_000_000_000, now: date("2026-12-20 00:00"))
        #expect(over.remainingBytes == 0 && over.level == .exhausted)
    }

    @Test func calculatorUsesNetworkScopeAndOffPeak() throws {
        let store = try makeStore()
        var b = UsageBatch()
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-02 03:00")), networkID: "wifi:Home", rxBytes: 1_000, txBytes: 0))
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-02 13:00")), networkID: "wifi:Home", rxBytes: 300, txBytes: 0))
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-02 13:00")), networkID: "wifi:Cafe", rxBytes: 9_999, txBytes: 0))
        try store.record(b)
        let plan = DataPlan(name: "Home", limitBytes: 10_000, networkIDs: ["wifi:Home"], offPeak: OffPeakWindow(startHour: 0, endHour: 8, limitBytes: 5_000))
        let s = try PlanCalculator(store: store, calendar: c).status(for: plan, now: date("2026-12-05 10:00"))
        #expect(s.usedBytes == 300)
        #expect(s.offPeakUsedBytes == 1_000)
    }
}

@Suite("Alerts")
struct AlertTests {
    let c = cal("Asia/Colombo")
    let plan = DataPlan(name: "Home", limitBytes: 1_000, resetDay: 1)
    var cycle: DateInterval { DateInterval(start: date("2026-12-01 00:00"), end: date("2027-01-01 00:00")) }

    @Test func thresholdsFireOnceEach() {
        var sent = Set<String>()
        func check(_ used: UInt64) -> AlertCandidate? {
            let a = AlertEngine.allowance(status: PlanStatus(plan: plan, cycle: cycle, usedBytes: used, now: date("2026-12-10 00:00")),
                                          thresholds: [50, 75, 90, 100], wasSent: { sent.contains($0) })
            if let a { sent.insert(a.key) }
            return a
        }
        #expect(check(400) == nil)
        #expect(check(510)?.key.hasSuffix(".50") == true)
        #expect(check(520) == nil) // no repeat
        #expect(check(950)?.key.hasSuffix(".90") == true) // skipped 75 is not sent later
        #expect(check(960) == nil)
        #expect(check(1_000)?.title.contains("used up") == true)
        #expect(check(1_200) == nil)
    }

    @Test func newCycleRearmsThresholds() {
        var sent = Set<String>()
        let s1 = PlanStatus(plan: plan, cycle: cycle, usedBytes: 600, now: date("2026-12-10 00:00"))
        sent.insert(AlertEngine.allowance(status: s1, thresholds: [50], wasSent: { sent.contains($0) })!.key)
        let next = DateInterval(start: cycle.end, end: date("2027-02-01 00:00"))
        let s2 = PlanStatus(plan: plan, cycle: next, usedBytes: 600, now: date("2027-01-10 00:00"))
        #expect(AlertEngine.allowance(status: s2, thresholds: [50], wasSent: { sent.contains($0) }) != nil)
    }

    @Test func dailyUnusualAndBackground() {
        var p = plan
        p.dailyLimitBytes = 100
        #expect(AlertEngine.dailyLimit(plan: p, todayBytes: 99, now: Date(), calendar: c) == nil)
        #expect(AlertEngine.dailyLimit(plan: p, todayBytes: 100, now: Date(), calendar: c) != nil)
        #expect(AlertEngine.unusualUsage(todayBytes: 3_000_000_000, recentDailyAverage: 1_000_000_000, now: Date(), calendar: c) != nil)
        #expect(AlertEngine.unusualUsage(todayBytes: 1_500_000_000, recentDailyAverage: 1_000_000_000, now: Date(), calendar: c) == nil)
        #expect(AlertEngine.unusualUsage(todayBytes: 500_000_000, recentDailyAverage: 100_000_000, now: Date(), calendar: c) == nil) // < 1 GB floor

        var tracker = SustainedRateTracker()
        let t = Date()
        #expect(tracker.update(appID: "a", rate: 5e6, threshold: 2e6, now: t) == 0)
        #expect(tracker.update(appID: "a", rate: 5e6, threshold: 2e6, now: t + 61) == 61)
        #expect(tracker.update(appID: "a", rate: 1e3, threshold: 2e6, now: t + 62) == 0)
        let prefs = AlertPreferences()
        #expect(AlertEngine.backgroundDownload(appID: "a", appName: "Steam", sustainedSeconds: 61, rate: 5e6, prefs: prefs, now: t) != nil)
        #expect(AlertEngine.backgroundDownload(appID: "a", appName: "Steam", sustainedSeconds: 10, rate: 5e6, prefs: prefs, now: t) == nil)
    }
}

@Suite("Reports")
struct ReportTests {
    let c = cal("Asia/Colombo")

    @Test func scheduleDefaultsToMondayEight() {
        let next = ReportScheduler.nextOccurrence(onOrAfter: date("2026-12-07 00:00"), schedule: .default, calendar: c)
        #expect(next == date("2026-12-07 08:00"))
        let after = ReportScheduler.nextOccurrence(onOrAfter: date("2026-12-07 09:00"), schedule: .default, calendar: c)
        #expect(after == date("2026-12-14 08:00"))
    }

    @Test func dueWeeksBeforeAndAfterScheduledTime() {
        let since = date("2026-11-01 00:00")
        let early = ReportScheduler.dueWeeks(now: date("2026-12-07 07:59"), schedule: .default, calendar: c, trackingSince: since, isGenerated: { _ in true })
        #expect(early.isEmpty)
        let none = ReportScheduler.dueWeeks(now: date("2026-12-07 07:59"), schedule: .default, calendar: c, trackingSince: since,
                                            isGenerated: { $0 != "weekly-2026-11-30" })
        #expect(none.isEmpty) // last week's report is not due until 08:00
        let due = ReportScheduler.dueWeeks(now: date("2026-12-07 08:00"), schedule: .default, calendar: c, trackingSince: since,
                                           isGenerated: { $0 != "weekly-2026-11-30" })
        #expect(due.count == 1)
        #expect(due[0].start == date("2026-11-30 00:00") && due[0].end == date("2026-12-07 00:00"))
    }

    @Test func missedReportsAreCaughtUp() {
        // App closed for weeks: every missed reports become due, oldest first.
        let due = ReportScheduler.dueWeeks(now: date("2026-12-09 12:00"), schedule: .default, calendar: c,
                                           trackingSince: date("2026-11-10 00:00"), isGenerated: { _ in false })
        // The partially tracked week containing Nov 10 is included too.
        #expect(due.map(\.start) == [date("2026-11-09 00:00"), date("2026-11-16 00:00"), date("2026-11-23 00:00"), date("2026-11-30 00:00")])
    }

    @Test func monthlyDue() {
        let due = ReportScheduler.dueMonths(now: date("2026-12-01 09:00"), schedule: .default, calendar: c,
                                            trackingSince: date("2026-10-15 00:00"), isGenerated: { _ in false })
        #expect(due.map(\.start) == [date("2026-10-01 00:00"), date("2026-11-01 00:00")])
    }

    @Test func weeklyReportContents() throws {
        let store = try makeStore()
        var b = UsageBatch()
        let week = DateInterval(start: date("2026-11-30 00:00"), end: date("2026-12-07 00:00"))
        for (i, day) in c.dayStarts(in: week).enumerated() {
            let bucket = TimeBucket.start(for: day.addingTimeInterval(3_600))
            b.add(UsageBucket(bucket: bucket, networkID: "wifi:Home", rxBytes: UInt64((i + 1) * 1_000), txBytes: 100))
            b.addCoverage(bucket: bucket, seconds: 900)
        }
        // previous week: 7 000 bytes total
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-11-25 10:00")), networkID: "wifi:Home", rxBytes: 7_000, txBytes: 0))
        b.add(AppBucket(bucket: TimeBucket.start(for: date("2026-12-01 01:00")), app: AppIdentity(id: "app:/A.app", displayName: "A", bundlePath: nil, isSystem: false), rxBytes: 20_000, txBytes: 0))
        b.networks = [NetworkProfile(id: "wifi:Home", name: "Home", kind: .wifi, firstSeen: week.start, lastSeen: week.end)]
        try store.record(b)

        let r = try ReportBuilder(store: store, calendar: c).weekly(for: week, now: date("2026-12-07 08:00"))
        #expect(r.id == "weekly-2026-11-30")
        #expect(r.totals.rxBytes == 28_000)
        #expect(r.totals.txBytes == 700)
        #expect(r.days.count == 7)
        #expect(r.highestDay?.day == date("2026-12-06 00:00"))
        #expect(r.lowestDay?.day == date("2026-11-30 00:00"))
        #expect(abs(r.averageDailyBytes - 4_100) < 0.01)
        #expect(r.previousTotals.total == 7_000)
        #expect(abs(r.changeFraction! - (28_700.0 - 7_000) / 7_000) < 1e-9)
        #expect(r.topApps.first?.app.displayName == "A")
        #expect(r.unattributedAppBytes == 8_700)
        #expect(r.networks.first?.name == "Home")
        #expect(r.trendBytesPerDay > 0)
        #expect(r.coverage.daysWithoutData.isEmpty)

        let csv = ReportExporter.csv(r, period: .weekly, calendar: c)
        #expect(csv.contains("total,28700"))
        let json = try ReportExporter.json(r)
        let decoded = try ReportExporter.decoder().decode(WeeklyReport.self, from: json)
        #expect(decoded.totals == r.totals)
    }

    @Test func monthlyForecastOnlyForMonthInProgress() throws {
        let store = try makeStore()
        var b = UsageBatch()
        for d in 1...10 {
            let bucket = TimeBucket.start(for: date(String(format: "2026-12-%02d 10:00", d)))
            b.add(UsageBucket(bucket: bucket, networkID: "n", rxBytes: 1_000, txBytes: 0))
            b.addCoverage(bucket: bucket, seconds: 900)
        }
        try store.record(b)
        let month = c.monthInterval(containing: date("2026-12-05 00:00"))
        let builder = ReportBuilder(store: store, calendar: c)
        let inProgress = try builder.monthly(for: month, now: date("2026-12-11 00:00"))
        #expect(inProgress.estimatedMonthEndBytes != nil)
        #expect(inProgress.estimatedMonthEndBytes! > 10_000)
        let finished = try builder.monthly(for: month, now: date("2027-01-02 00:00"))
        #expect(finished.estimatedMonthEndBytes == nil)
        #expect(finished.previousMonths.count == 6)
        #expect(finished.coverage.daysWithoutData.count == 21)
    }
}
