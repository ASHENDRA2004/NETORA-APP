import Foundation
import Testing
@testable import NetoraCore

// MOCK DATA NOTICE: all values in this file are synthetic test fixtures. Databases are in memory or in a
// temporary folder; NETORA's real database is never opened.

private let t0 = Date(timeIntervalSince1970: 1_800_000_000) // the start of a 15-minute bucket
private let longRunning: (Int32) -> UInt64? = { _ in UInt64(t0.timeIntervalSince1970) - 3_600 }
private let identify: (Int32, String) -> AppIdentity = { _, name in
    AppIdentity(id: "name:" + name, displayName: name, bundlePath: nil, isSystem: false)
}

private func row(_ name: String, pid: Int32, rx: UInt64, tx: UInt64 = 0) -> ProcessCounter {
    ProcessCounter(name: name, pid: pid, rxBytes: rx, txBytes: tx)
}

private func snap(_ rx: UInt64, _ tx: UInt64 = 0) -> InterfaceSnapshot {
    InterfaceSnapshot(name: "en0", index: 4, rxBytes: rx, txBytes: tx)
}

private extension AppActivityTracker {
    func sample(_ rows: [ProcessCounter], at date: Date, prefs: AlertPreferences = AlertPreferences(),
                start: @escaping (Int32) -> UInt64? = longRunning) -> AppSampleOutcome? {
        let epoch = beginAttempt(at: date)
        return ingest(rows, epoch: epoch, at: date, startTimeOf: start, identify: identify,
                      frontmostBundlePath: nil, alertPrefs: prefs)
    }
}

@Suite("M1: per-app monitoring switched off and on")
struct PerAppToggleTests {
    @Test func disabledIntervalIsNotAttributed() {
        // Without a reset, the accountant attributes everything that happened while monitoring was off.
        let raw = ProcessAccountant()
        _ = raw.ingest([row("Safari", pid: 10, rx: 100)], at: t0, startTimeOf: longRunning)
        #expect(raw.ingest([row("Safari", pid: 10, rx: 1_100)], at: t0 + 60, startTimeOf: longRunning).first?.rxBytes == 1_000)

        let tracker = AppActivityTracker(enabled: true)
        #expect(tracker.sample([row("Safari", pid: 10, rx: 100)], at: t0)?.deltas.isEmpty == true) // baseline
        tracker.setEnabled(false)
        tracker.setEnabled(true)
        let resumed = tracker.sample([row("Safari", pid: 10, rx: 1_100)], at: t0 + 60)
        #expect(resumed?.deltas.isEmpty == true) // 0 attributed on resume
        let next = tracker.sample([row("Safari", pid: 10, rx: 1_120)], at: t0 + 62)
        #expect(next?.deltas.map(\.rx) == [20])
        #expect(tracker.sessionUsage().map(\.total) == [20])
    }

    @Test func sampleStartedBeforeToggleIsDiscarded() {
        let tracker = AppActivityTracker(enabled: true)
        _ = tracker.sample([row("Safari", pid: 10, rx: 100)], at: t0)
        let inFlight = tracker.beginAttempt(at: t0 + 2)
        tracker.setEnabled(false)
        #expect(tracker.ingest([row("Safari", pid: 10, rx: 900)], epoch: inFlight, at: t0 + 3, startTimeOf: longRunning,
                               identify: identify, frontmostBundlePath: nil, alertPrefs: AlertPreferences()) == nil)
        tracker.setEnabled(true)
        // Still from the earlier epoch, even though monitoring is on again.
        #expect(tracker.ingest([row("Safari", pid: 10, rx: 900)], epoch: inFlight, at: t0 + 4, startTimeOf: longRunning,
                               identify: identify, frontmostBundlePath: nil, alertPrefs: AlertPreferences()) == nil)
        #expect(tracker.sessionUsage().isEmpty)
        #expect(tracker.isDue(at: t0 + 4, interval: 2)) // timing was reset: a new sample is due at once
    }

    @Test func disabledTrackerIsNeverDue() {
        let tracker = AppActivityTracker(enabled: false)
        #expect(!tracker.isDue(at: t0, interval: 2))
        #expect(tracker.sample([row("Safari", pid: 10, rx: 100)], at: t0) == nil)
    }
}

@Suite("M5: failed interface readings")
struct FailedInterfaceReadTests {
    @Test func missingMiddleSampleIsNotCreditedAsCoverage() {
        let engine = UsageEngine()
        #expect(engine.ingest([snap(0)], at: t0) { _ in nil } == nil) // baseline
        let first = engine.ingest([snap(10)], at: t0 + 1) { _ in nil }
        #expect(first?.downloadRate == 10)
        engine.accountant.noteFailedRead() // t0 + 2
        engine.accountant.noteFailedRead() // t0 + 3
        let after = engine.ingest([snap(50)], at: t0 + 5) { _ in nil }

        // The rate is based on the last good reading: 40 B over 4 s, not 40 B over 2 s.
        #expect(after?.downloadRate == 10)
        let batch = engine.takeBatch(bootTime: 1, at: t0 + 5)
        #expect(batch.usage.reduce(0) { $0 + $1.rxBytes } == 50) // every byte kept
        #expect(batch.coverage.values.reduce(0, +) == 1)          // only the second that was watched
    }

    @Test func goodReadingsAfterRecoveryCountAgain() {
        let engine = UsageEngine()
        _ = engine.ingest([snap(0)], at: t0) { _ in nil }
        engine.accountant.noteFailedRead()
        _ = engine.ingest([snap(20)], at: t0 + 2) { _ in nil }
        _ = engine.ingest([snap(30)], at: t0 + 3) { _ in nil }
        #expect(engine.takeBatch(bootTime: 1, at: t0 + 3).coverage.values.reduce(0, +) == 1)
    }

    @Test func readErrorIsPlainLanguage() {
        let error = InterfaceReader.ReadError(step: "read", errno: ENOMEM)
        #expect(error.errorDescription == "NETORA couldn't read the network counters from macOS.")
        #expect(error.technicalDetail.contains("sysctl"))
    }
}

@Suite("M6: intervals across bucket and day boundaries")
struct BoundarySplitTests {
    // A UTC midnight is also a 15-minute bucket boundary.
    let midnight = Date(timeIntervalSince1970: 1_800_057_600)
    var utc: Calendar { .netora(timeZone: TimeZone(identifier: "UTC")!) }

    @Test func bytesAcrossMidnightAreSplitByTime() {
        #expect(utc.startOfDay(for: midnight) == midnight)
        let engine = UsageEngine()
        _ = engine.ingest([snap(0, 0)], at: midnight - 1) { _ in nil }
        _ = engine.ingest([snap(100, 7)], at: midnight + 1) { _ in nil }
        let batch = engine.takeBatch(bootTime: 1, at: midnight + 1)
        let before = batch.usage.filter { TimeBucket.date($0.bucket) < midnight }
        let after = batch.usage.filter { TimeBucket.date($0.bucket) >= midnight }
        #expect(before.reduce(0) { $0 + $1.rxBytes } == 50)
        #expect(after.reduce(0) { $0 + $1.rxBytes } == 50)
        // An odd total still adds up exactly.
        #expect(before.reduce(0) { $0 + $1.txBytes } + after.reduce(0) { $0 + $1.txBytes } == 7)
        #expect(batch.coverage[TimeBucket.start(for: midnight - 1)] == 1)
        #expect(batch.coverage[TimeBucket.start(for: midnight)] == 1)
    }

    @Test func dailyTotalsAcrossMidnight() throws {
        let store = try UsageStore(url: nil)
        let engine = UsageEngine()
        _ = engine.ingest([snap(0)], at: midnight - 3) { _ in nil }
        _ = engine.ingest([snap(400)], at: midnight + 1) { _ in nil }
        try store.record(engine.takeBatch(bootTime: 1, at: midnight + 1))
        let days = try store.daily(in: DateInterval(start: midnight - 86_400, end: midnight + 86_400), calendar: utc)
        #expect(days.map(\.rxBytes) == [300, 100])
    }

    @Test func gapTrafficStaysInOneBucketAsApproximate() {
        let engine = UsageEngine()
        _ = engine.ingest([snap(0)], at: midnight - 600) { _ in nil }
        _ = engine.ingest([snap(1_000)], at: midnight + 600) { _ in nil } // 20 minutes: a gap
        let batch = engine.takeBatch(bootTime: 1, at: midnight + 600)
        #expect(batch.usage.count == 1)
        #expect(batch.usage.first?.approximateBytes == 1_000)
        #expect(batch.coverage.isEmpty)
    }

    @Test func appBytesAcrossMidnightAreSplit() {
        let engine = UsageEngine()
        let app = AppIdentity(id: "name:curl", displayName: "curl", bundlePath: nil, isSystem: false)
        engine.addApps([(app, 90, 0)], from: midnight - 1, to: midnight + 2)
        let rows = engine.batch.apps.sorted { $0.bucket < $1.bucket }
        #expect(rows.map(\.rxBytes) == [30, 60])
    }

    @Test func sharesAlwaysAddUpExactly() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let total = UInt64.random(in: 0...5_000_000_000_000, using: &generator)
            let weights = (0..<Int.random(in: 1...4, using: &generator)).map { _ in Double.random(in: 0...40, using: &generator) }
            #expect(BucketSplit.shares(of: total, weights: weights).reduce(0, +) == total)
        }
        #expect(BucketSplit.shares(of: 10, weights: [0, 0]) == [0, 10])
        #expect(BucketSplit.shares(of: 3, weights: [1, 2]) == [1, 2])
    }
}

@Suite("M7: per-app sampler failures")
struct AppSamplerFailureTests {
    @Test func rateAfterFailureUsesLastSuccessfulSample() {
        let tracker = AppActivityTracker(enabled: true)
        _ = tracker.sample([row("Safari", pid: 10, rx: 0)], at: t0)
        _ = tracker.sample([row("Safari", pid: 10, rx: 200)], at: t0 + 2)
        let failed = tracker.beginAttempt(at: t0 + 4)
        #expect(tracker.recordFailure(epoch: failed))
        let outcome = tracker.sample([row("Safari", pid: 10, rx: 600)], at: t0 + 6)
        // 400 B over the 4 s since the last good sample, not over the 2 s since the failed attempt.
        #expect(outcome?.live.first?.downloadRate == 100)
        #expect(tracker.consecutiveFailures == 0)
    }

    @Test func staleRatesExpire() {
        let tracker = AppActivityTracker(enabled: true)
        _ = tracker.sample([row("Safari", pid: 10, rx: 0)], at: t0)
        _ = tracker.sample([row("Safari", pid: 10, rx: 2_000)], at: t0 + 2)
        #expect(tracker.liveRows().first?.downloadRate == 1_000)
        #expect(!tracker.expireStaleRates(at: t0 + 5))
        #expect(tracker.expireStaleRates(at: t0 + 13))
        #expect(tracker.liveRows().first?.downloadRate == 0)
        #expect(tracker.liveRows().first?.sessionRx == 2_000) // the session total stays
    }

    @Test func gapShowsNoRateButKeepsBytes() {
        let tracker = AppActivityTracker(enabled: true)
        _ = tracker.sample([row("Safari", pid: 10, rx: 0)], at: t0)
        let outcome = tracker.sample([row("Safari", pid: 10, rx: 6_000)], at: t0 + 60)
        #expect(outcome?.spansGap == true)
        #expect(outcome?.live.first?.downloadRate == 0)
        #expect(outcome?.deltas.map(\.rx) == [6_000])
    }

    @Test func sustainedAlertTimerRestartsAfterGap() {
        var prefs = AlertPreferences()
        prefs.backgroundRateBytesPerSecond = 1_000
        prefs.backgroundSustainSeconds = 60
        let tracker = AppActivityTracker(enabled: true)
        var counter: UInt64 = 0
        var alerts: [AlertCandidate] = []
        func step(_ at: TimeInterval) {
            counter += 10_000
            alerts += tracker.sample([row("Updater", pid: 50, rx: counter)], at: t0 + at, prefs: prefs)?.alerts ?? []
        }
        for t in stride(from: 0.0, through: 58, by: 2) { step(t) }
        step(100) // 42 s without a good sample
        step(102)
        #expect(alerts.isEmpty) // without the reset this would claim 100 s of sustained downloading
        for t in stride(from: 104.0, through: 162, by: 2) { step(t) }
        #expect(alerts.count >= 1)
    }
}

@Suite("M10 and M11: session totals")
struct SessionTotalsTests {
    @Test func sessionEntriesStayBoundedAndExact() {
        let tracker = AppActivityTracker(enabled: true)
        tracker.maxSessionEntries = 10
        var expected: UInt64 = 0
        _ = tracker.sample([], at: t0)
        for i in 1...40 {
            let at = t0 + Double(i * 2)
            // A new short-lived tool every sample, started since the previous sample.
            let start: (Int32) -> UInt64? = { _ in UInt64(at.timeIntervalSince1970) - 1 }
            _ = tracker.sample([row("tool\(i)", pid: Int32(1_000 + i), rx: UInt64(i))], at: at, start: start)
            expected += UInt64(i)
        }
        #expect(tracker.sessionEntryCount <= 10)
        let usage = tracker.sessionUsage()
        #expect(usage.reduce(0) { $0 + $1.total } == expected)
        #expect(usage.contains { $0.id == AppActivityTracker.earlierAppsID })
    }

    @Test func liveRowsAreSeparateFromSessionTotals() {
        let tracker = AppActivityTracker(enabled: true)
        tracker.maxLiveRows = 1
        _ = tracker.sample([row("A", pid: 1, rx: 0), row("B", pid: 2, rx: 0)], at: t0)
        _ = tracker.sample([row("A", pid: 1, rx: 5_000), row("B", pid: 2, rx: 10)], at: t0 + 2)
        #expect(tracker.liveRows().map(\.id) == ["name:A"])
        #expect(tracker.sessionUsage().count == 2)
    }

    @Test func resetSessionStartsFromZero() {
        let tracker = AppActivityTracker(enabled: true)
        _ = tracker.sample([row("A", pid: 1, rx: 0)], at: t0)
        _ = tracker.sample([row("A", pid: 1, rx: 100)], at: t0 + 2)
        tracker.resetSession()
        #expect(tracker.sessionUsage().isEmpty)
        #expect(tracker.sample([row("A", pid: 1, rx: 300)], at: t0 + 4)?.deltas.isEmpty == true)

        let engine = UsageEngine()
        _ = engine.ingest([snap(0)], at: t0) { _ in nil }
        _ = engine.ingest([snap(500)], at: t0 + 1) { _ in nil }
        #expect(engine.session.rxBytes == 500)
        engine.resetSession()
        engine.discardPending()
        #expect(engine.session == Totals())
        #expect(engine.batch.isEmpty)
    }
}

@Suite("M3 and M4: saving, retries and delete everything")
struct SaveAndDeleteTests {
    @Test func flushRetriesWithBackoffAndOnlyMovesMarkerOnCommit() {
        var schedule = FlushSchedule(interval: 30, startingAt: t0)
        #expect(!schedule.isDue(at: t0 + 29))
        #expect(schedule.isDue(at: t0 + 30))
        schedule.failed(at: t0 + 30)
        #expect(schedule.lastSuccess == nil)
        #expect(schedule.nextAttempt == t0 + 35)
        schedule.failed(at: t0 + 35)
        #expect(schedule.nextAttempt == t0 + 45)
        for _ in 0..<20 { schedule.failed(at: t0 + 45) }
        #expect(schedule.nextAttempt == t0 + 45 + 300) // capped
        schedule.succeeded(at: t0 + 400)
        #expect(schedule.lastSuccess == t0 + 400)
        #expect(schedule.consecutiveFailures == 0)
        #expect(schedule.nextAttempt == t0 + 430)
    }

    @Test func batchCollectedBeforeDeletionIsNeverWrittenBack() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("netora-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: folder) } catch { Issue.record("Couldn't remove the test folder: \(error)") }
        }
        let url = folder.appendingPathComponent("netora.sqlite")

        let store = try UsageStore(url: url)
        let engine = UsageEngine()
        var generation = store.dataGeneration
        _ = engine.ingest([snap(0)], at: t0) { _ in nil }
        _ = engine.ingest([snap(1_000)], at: t0 + 1) { _ in nil }
        try store.record(engine.takeBatch(bootTime: 1, at: t0 + 1), expectedGeneration: generation)

        // A batch is pending (as after a failed flush) when everything is deleted.
        _ = engine.ingest([snap(1_500)], at: t0 + 2) { _ in nil }
        let pending = engine.takeBatch(bootTime: 1, at: t0 + 2)
        let before = generation
        generation = try store.deleteAllData()
        engine.discardPending()
        engine.resetSession()
        #expect(throws: UsageStoreError.batchFromBeforeDeletion) {
            try store.record(pending, expectedGeneration: before)
        }

        // New traffic after the deletion is saved normally.
        _ = engine.ingest([snap(1_600)], at: t0 + 3) { _ in nil }
        try store.record(engine.takeBatch(bootTime: 1, at: t0 + 3), expectedGeneration: generation)
        let all = DateInterval(start: t0 - 3_600, end: t0 + 3_600)
        #expect(try store.totals(in: all).rxBytes == 100)

        // After reopening, only the traffic since the deletion is there.
        let reopened = try UsageStore(url: url)
        #expect(try reopened.totals(in: all).rxBytes == 100)
    }
}

@Suite("M8: notification outcomes")
struct AlertOutcomeTests {
    @Test func onlyQueuedOrSuppressedAlertsAreRecorded() {
        #expect(AlertOutcome.queued.recordsKey)
        // Off on purpose: recorded, so it is not replayed when notifications are turned back on.
        #expect(AlertOutcome.suppressed(reason: "notifications are turned off in NETORA").recordsKey)
        // macOS refused it: not counted as delivered, so it is tried again while it still applies.
        #expect(!AlertOutcome.failed(detail: "busy").recordsKey)
    }

    @Test func logLabelNeverContainsAlertText() {
        let alert = AlertCandidate(key: "daily.x", title: "Daily limit reached", body: "Home Wi‑Fi: 3 GB used today", category: .daily)
        for outcome in [AlertOutcome.queued, .suppressed(reason: "not allowed in System Settings"), .failed(detail: "busy")] {
            #expect(!outcome.logLabel.contains(alert.title))
            #expect(!outcome.logLabel.contains(alert.body))
        }
    }
}

@Suite("M12: threshold percentages")
struct ThresholdPercentTests {
    @Test func everySliderValueRoundsToItsWholePercent() {
        #expect(Int(0.57 * 100) == 56) // the truncation the old code used
        #expect(AlertEngine.wholePercent(0.57) == 57)
        // The plan editor's sliders step by 0.01 from 0.5 to 1.0.
        for k in 0...50 {
            let value = 0.5 + Double(k) * 0.01
            #expect(AlertEngine.wholePercent(value) == 50 + k)
        }
        #expect(AlertEngine.wholePercent(.nan) == 0)
    }

    @Test func planThresholdsIncludeWholePercents() {
        let plan = DataPlan(name: "Test", limitBytes: 1_000, warningThreshold: 0.57, criticalThreshold: 0.29 + 0.6)
        #expect(AlertEngine.thresholds(global: [50, 75], plan: plan) == [50, 57, 75, 89])
    }
}
