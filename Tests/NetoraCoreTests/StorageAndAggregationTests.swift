import Foundation
import Testing
@testable import NetoraCore

// MOCK DATA NOTICE: every byte count below is a synthetic fixture written into a temporary database.

func makeStore() throws -> UsageStore {
    try UsageStore(url: nil) // in-memory
}

func date(_ s: String, tz: String = "Asia/Colombo") -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: tz)
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.date(from: s)!
}

func cal(_ tz: String) -> Calendar { .netora(timeZone: TimeZone(identifier: tz)!) }

@Suite("Persistence")
struct PersistenceTests {
    @Test func survivesReopen() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("netora-test-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let s = try UsageStore(url: url)
            var b = UsageBatch()
            b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-01 10:00")), networkID: "wifi:Home", rxBytes: 1_000, txBytes: 10))
            b.checkpoints = [CounterCheckpoint(name: "en0", index: 4, rxBytes: 77, txBytes: 7, bootTime: 9, savedAt: Date())]
            try s.record(b)
        }
        let reopened = try UsageStore(url: url)
        let t = try reopened.totals(in: DateInterval(start: date("2026-12-01 00:00"), end: date("2026-12-02 00:00")))
        #expect(t.rxBytes == 1_000 && t.txBytes == 10)
        #expect(try reopened.loadCheckpoints().first?.rxBytes == 77)
    }

    @Test func upsertsAccumulateWithoutDuplication() throws {
        let s = try makeStore()
        let bucket = TimeBucket.start(for: date("2026-12-01 10:05"))
        for _ in 0..<3 {
            var b = UsageBatch()
            b.add(UsageBucket(bucket: bucket, networkID: "wifi:Home", rxBytes: 100, txBytes: 1))
            try s.record(b)
        }
        let rows = try s.bucketRows(in: DateInterval(start: date("2026-12-01 00:00"), duration: 86_400))
        #expect(rows.count == 1)
        #expect(rows[0].rx == 300)
    }

    @Test func networkFilteringAndProfiles() throws {
        let s = try makeStore()
        let b0 = TimeBucket.start(for: date("2026-12-01 09:00"))
        var b = UsageBatch()
        b.add(UsageBucket(bucket: b0, networkID: "wifi:Home", rxBytes: 500, txBytes: 0))
        b.add(UsageBucket(bucket: b0, networkID: "wifi:Uni", rxBytes: 200, txBytes: 0))
        b.networks = [NetworkProfile(id: "wifi:Home", name: "Home", kind: .wifi, firstSeen: Date(), lastSeen: Date())]
        try s.record(b)
        let day = DateInterval(start: date("2026-12-01 00:00"), duration: 86_400)
        #expect(try s.totals(in: day, networkIDs: ["wifi:Home"]).rxBytes == 500)
        #expect(try s.totals(in: day).rxBytes == 700)
        try s.renameNetwork(id: "wifi:Home", to: "My Flat")
        #expect(try s.networks().first?.displayName == "My Flat")
        #expect(try s.networkTotals(in: day).first { $0.networkID == "wifi:Home" }?.name == "My Flat")
    }

    @Test func deleteAllAndPrune() throws {
        let s = try makeStore()
        var b = UsageBatch()
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2025-01-01 10:00")), networkID: "x", rxBytes: 1, txBytes: 1))
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-01 10:00")), networkID: "x", rxBytes: 5, txBytes: 5))
        try s.record(b)
        try s.prune(before: date("2026-01-01 00:00"))
        #expect(try s.earliestRecord()! >= date("2026-01-01 00:00"))
        try s.deleteAllData()
        #expect(try s.earliestRecord() == nil)
    }

    @Test func appUsageRoundTrip() throws {
        let s = try makeStore()
        let chrome = AppIdentity(id: "app:/Applications/Google Chrome.app", displayName: "Google Chrome", bundlePath: "/Applications/Google Chrome.app", isSystem: false)
        var b = UsageBatch()
        b.add(AppBucket(bucket: TimeBucket.start(for: date("2026-12-01 10:00")), app: chrome, rxBytes: 900, txBytes: 100))
        b.add(AppBucket(bucket: TimeBucket.start(for: date("2026-12-01 10:00")), app: chrome, rxBytes: 100, txBytes: 0))
        try s.record(b)
        let apps = try s.appTotals(in: DateInterval(start: date("2026-12-01 00:00"), duration: 86_400))
        #expect(apps.count == 1)
        #expect(apps[0].total == 1_100)
        #expect(apps[0].app.displayName == "Google Chrome")
    }

    @Test func csvEscaping() {
        #expect(CSV.escape("a,b") == "\"a,b\"")
        #expect(CSV.escape("=cmd()") == "'=cmd()")
        #expect(CSV.escape("plain") == "plain")
    }
}

@Suite("Aggregation & time")
struct AggregationTests {
    @Test func bucketsAlignToFifteenMinutes() {
        let b = TimeBucket.start(for: Date(timeIntervalSince1970: 1_800_000_123))
        #expect(b % 900 == 0)
        #expect(b <= 1_800_000_123 && 1_800_000_123 - b < 900)
    }

    @Test func dailyAggregationInHalfHourOffsetZone() throws {
        // Sri Lanka is UTC+05:30: local midnight is not on a UTC hour boundary.
        let c = cal("Asia/Colombo")
        let s = try makeStore()
        var b = UsageBatch()
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-01 23:50")), networkID: "n", rxBytes: 100, txBytes: 0))
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-02 00:05")), networkID: "n", rxBytes: 7, txBytes: 0))
        try s.record(b)
        let days = try s.daily(in: DateInterval(start: date("2026-12-01 00:00"), end: date("2026-12-03 00:00")), calendar: c)
        #expect(days.count == 2)
        #expect(days[0].rxBytes == 100)
        #expect(days[1].rxBytes == 7)
    }

    @Test func timeZoneChangeRegroupsHistory() throws {
        let s = try makeStore()
        var b = UsageBatch()
        // 2026-12-01 20:00 UTC: Dec 1 in London, Dec 2 in Tokyo.
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-01 20:00", tz: "UTC")), networkID: "n", rxBytes: 1, txBytes: 0))
        try s.record(b)
        let london = cal("Europe/London")
        let tokyo = cal("Asia/Tokyo")
        let lDay = london.dayInterval(containing: date("2026-12-01 12:00", tz: "Europe/London"))
        let tDay = tokyo.dayInterval(containing: date("2026-12-02 12:00", tz: "Asia/Tokyo"))
        #expect(try s.daily(in: lDay, calendar: london).first?.rxBytes == 1)
        #expect(try s.daily(in: tDay, calendar: tokyo).first?.rxBytes == 1)
    }

    @Test func daylightSavingDaysHaveCorrectLength() {
        let ny = cal("America/New_York")
        // 2026-03-08: spring forward (23 h); 2026-11-01: fall back (25 h).
        let spring = ny.dayInterval(containing: date("2026-03-08 12:00", tz: "America/New_York"))
        let fall = ny.dayInterval(containing: date("2026-11-01 12:00", tz: "America/New_York"))
        #expect(spring.duration == 23 * 3600)
        #expect(fall.duration == 25 * 3600)
        let week = ny.dayStarts(in: DateInterval(start: date("2026-03-07 00:00", tz: "America/New_York"), end: date("2026-03-10 00:00", tz: "America/New_York")))
        #expect(week.count == 3)
        #expect(ny.component(.hour, from: week[2]) == 0)
    }

    @Test func dstDayAggregatesEveryBucket() {
        let ny = cal("America/New_York")
        let day = ny.dayInterval(containing: date("2026-11-01 12:00", tz: "America/New_York"))
        var rows: [Aggregator.Row] = []
        var t = day.start
        while t < day.end { rows.append(.init(bucket: TimeBucket.start(for: t), rx: 1, tx: 0)); t += 900 }
        let days = Aggregator.daily(rows: rows, coverage: [:], interval: day, calendar: ny)
        #expect(days.count == 1)
        #expect(days[0].rxBytes == 100) // 25 h × 4 buckets
    }

    @Test func weeklyAndMonthlyPeriods() {
        let c = cal("Asia/Colombo")
        let now = date("2026-12-09 15:00") // Wednesday
        let week = UsagePeriod.thisWeek.interval(now: now, calendar: c)
        #expect(week.start == date("2026-12-07 00:00")) // Monday
        #expect(week.duration == 7 * 86_400)
        let prev = UsagePeriod.previousWeek.interval(now: now, calendar: c)
        #expect(prev.start == date("2026-11-30 00:00"))
        let month = UsagePeriod.previousMonth.interval(now: now, calendar: c)
        #expect(month.start == date("2026-11-01 00:00") && month.end == date("2026-12-01 00:00"))
        #expect(UsagePeriod.last7Days.interval(now: now, calendar: c).start == date("2026-12-03 00:00"))
        #expect(UsagePeriod.yesterday.interval(now: now, calendar: c).start == date("2026-12-08 00:00"))
    }

    @Test func weeklyGroupingAndTrend() {
        let c = cal("Asia/Colombo")
        let days = c.dayStarts(in: DateInterval(start: date("2026-11-30 00:00"), end: date("2026-12-14 00:00")))
            .map { DayUsage(day: $0, rxBytes: 10, txBytes: 0, monitoredSeconds: 86_400) }
        let weeks = Aggregator.weekly(days: days, calendar: c)
        #expect(weeks.count == 2)
        #expect(weeks.allSatisfy { $0.rxBytes == 70 })
        #expect(Aggregator.trendSlope([1, 2, 3, 4]) == 1)
        #expect(Aggregator.trendSlope([5, 5, 5]) == 0)
    }

    @Test func heatmapAndOffPeakSplit() {
        let c = cal("Asia/Colombo")
        let rows = [Aggregator.Row(bucket: TimeBucket.start(for: date("2026-12-07 02:00")), rx: 100, tx: 0), // Monday 02:00
                    Aggregator.Row(bucket: TimeBucket.start(for: date("2026-12-07 14:00")), rx: 50, tx: 0)]
        let cells = Aggregator.heatmap(rows: rows, calendar: c)
        #expect(cells.first { $0.weekdayIndex == 0 && $0.hour == 2 }?.bytes == 100)
        let split = Aggregator.split(rows: rows, offPeak: OffPeakWindow(startHour: 0, endHour: 8, limitBytes: 0), calendar: c)
        #expect(split.peak == 50 && split.offPeak == 100)
        #expect(OffPeakWindow(startHour: 23, endHour: 7, limitBytes: 0).contains(hour: 2))
        #expect(!OffPeakWindow(startHour: 23, endHour: 7, limitBytes: 0).contains(hour: 12))
    }
}

@Suite("Usage engine")
struct UsageEngineTests {
    let t0 = date("2026-12-01 10:00")
    func s(_ n: String, _ rx: UInt64, idx: UInt32 = 1) -> InterfaceSnapshot { InterfaceSnapshot(name: n, index: idx, rxBytes: rx, txBytes: 0) }
    func profile(_ id: String) -> NetworkProfile { NetworkProfile(id: id, name: id, kind: .wifi, firstSeen: t0, lastSeen: t0) }

    @Test func networkSwitchingAttributesToCorrectNetwork() {
        let e = UsageEngine()
        var current = "wifi:Home"
        e.ingest([s("en0", 0)], at: t0) { _ in profile(current) }
        e.ingest([s("en0", 1_000)], at: t0 + 2) { _ in profile(current) }
        current = "wifi:Office"
        e.ingest([s("en0", 1_500)], at: t0 + 4) { _ in profile(current) }
        let batch = e.takeBatch(bootTime: 1, at: t0 + 4)
        #expect(batch.usage.first { $0.networkID == "wifi:Home" }?.rxBytes == 1_000)
        #expect(batch.usage.first { $0.networkID == "wifi:Office" }?.rxBytes == 500)
        #expect(Set(batch.networks.map(\.id)) == ["wifi:Home", "wifi:Office"])
        #expect(e.session.rxBytes == 1_500)
    }

    @Test func gapTrafficIsUnattributedAndApproximate() {
        let e = UsageEngine()
        e.ingest([s("en0", 0)], at: t0) { _ in profile("wifi:Home") }
        e.accountant.markDiscontinuity()
        e.ingest([s("en0", 800)], at: t0 + 3_600) { _ in profile("wifi:Home") }
        let batch = e.takeBatch(bootTime: 1, at: t0)
        #expect(batch.usage.count == 1)
        #expect(batch.usage[0].networkID == NetworkProfile.unattributedID)
        #expect(batch.usage[0].approximateBytes == 800)
        #expect(batch.coverage.isEmpty) // unobserved time is not claimed as monitored
    }

    @Test func coverageSplitsAcrossBucketBoundary() {
        let e = UsageEngine()
        let edge = Date(timeIntervalSince1970: TimeInterval(TimeBucket.start(for: t0) + 900))
        e.ingest([s("en0", 0)], at: edge - 2) { _ in nil }
        e.ingest([s("en0", 10)], at: edge + 2) { _ in nil }
        let batch = e.takeBatch(bootTime: 1, at: edge)
        #expect(batch.coverage.values.reduce(0, +) == 4)
        #expect(batch.coverage.count == 2)
    }

    @Test func resumedTrafficExcludedFromSessionButStored() {
        let e = UsageEngine()
        let cps = [CounterCheckpoint(name: "en0", index: 1, rxBytes: 100, txBytes: 0, bootTime: 5, savedAt: t0)]
        #expect(e.resume(from: cps, bootTime: 5))
        e.ingest([s("en0", 600)], at: t0 + 300) { _ in profile("wifi:Home") }
        #expect(e.session.total == 0)
        let b = e.takeBatch(bootTime: 5, at: t0 + 300)
        #expect(b.usage.first?.rxBytes == 500)
        #expect(b.checkpoints.first?.rxBytes == 600)
    }

    @Test func checkpointsPreventDoubleCountingAfterCrash() throws {
        // Run 1 flushes usage + checkpoint atomically, then "crashes". Run 2 resumes from the checkpoint:
        // the total must equal the true counter delta, never more.
        let store = try makeStore()
        let e1 = UsageEngine()
        e1.ingest([s("en0", 1_000)], at: t0) { _ in profile("wifi:Home") }
        e1.ingest([s("en0", 3_000)], at: t0 + 2) { _ in profile("wifi:Home") }
        try store.record(e1.takeBatch(bootTime: 7, at: t0 + 2))
        e1.ingest([s("en0", 3_500)], at: t0 + 4) { _ in profile("wifi:Home") } // unflushed, lost in crash

        let e2 = UsageEngine()
        e2.resume(from: try store.loadCheckpoints(), bootTime: 7)
        e2.ingest([s("en0", 4_000)], at: t0 + 60) { _ in profile("wifi:Home") }
        try store.record(e2.takeBatch(bootTime: 7, at: t0 + 60))
        let total = try store.totals(in: DateInterval(start: t0 - 3_600, duration: 7_200)).rxBytes
        #expect(total == 3_000) // 4 000 − 1 000 baseline: exact, no loss, no double count
    }
}
