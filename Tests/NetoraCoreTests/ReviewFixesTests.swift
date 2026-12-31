import Foundation
import Testing
@testable import NetoraCore

// MOCK DATA NOTICE: every value here is a synthetic fixture. Databases are in memory or in a temporary folder;
// NETORA's real database is never opened.

private let colombo = cal("Asia/Colombo")
private let day1 = DateInterval(start: date("2026-12-01 00:00"), duration: 86_400)
private let secret = "ExampleCafeNet"
private let secretID = "wifi:" + secret

private func profile(_ id: String = secretID, _ name: String = secret, at time: Date) -> NetworkProfile {
    NetworkProfile(id: id, name: name, kind: .wifi, firstSeen: time, lastSeen: time)
}

/// Everything readable that could still hold a network's name.
private func storedText(_ store: UsageStore) throws -> String {
    var parts = [try store.exportUsageCSV()]
    parts += try store.networks().map { "\($0.id) \($0.name) \($0.customName ?? "")" }
    parts += try store.plans().flatMap(\.networkIDs)
    parts += try store.networkTotals(in: day1).map { "\($0.networkID) \($0.name)" }
    return parts.joined(separator: "\n")
}

/// An engine whose pending batch holds traffic on the secret network, measured at 10:00–10:00:30.
private func engineWithPendingTraffic() -> UsageEngine {
    let engine = UsageEngine()
    let start = date("2026-12-01 10:00")
    let p = profile(at: start)
    engine.ingest([InterfaceSnapshot(name: "en0", index: 4, rxBytes: 1_000, txBytes: 100)], at: start) { _ in p }
    engine.ingest([InterfaceSnapshot(name: "en0", index: 4, rxBytes: 1_500, txBytes: 200)], at: start.addingTimeInterval(30)) { _ in p }
    return engine
}

@Suite("Review: forgetting a network name with readings not yet saved")
struct ForgetWithPendingReadingsTests {
    @Test func pendingReadingsAreMovedToTheAnonymousIDSoTheNameNeverComesBack() throws {
        let store = try makeStore()
        var saved = UsageBatch()
        saved.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-01 09:00")), networkID: secretID, rxBytes: 5_000, txBytes: 0))
        saved.networks = [profile(at: date("2026-12-01 09:00"))]
        try store.record(saved)
        try store.savePlan(DataPlan(name: "Café", limitBytes: 1_000_000, networkIDs: [secretID]))

        let engine = engineWithPendingTraffic()
        #expect(engine.batch.usage.contains { $0.networkID == secretID })

        let newID = NetworkProfile.newForgottenID()
        #expect(try store.forgetNetworkName(id: secretID, as: newID) == newID)
        engine.forgetNetwork(id: secretID, as: newID)
        try store.record(engine.takeBatch(bootTime: 1, at: date("2026-12-01 10:01")))

        #expect(!(try storedText(store)).contains(secret))
        // Nothing was lost: saved and pending traffic both count under the anonymous ID, and the plan follows it.
        #expect(try store.totals(in: day1, networkIDs: [newID]).total == 5_000 + 600)
        #expect(try store.plans()[0].networkIDs == [newID])
        #expect(try PlanCalculator(store: store, calendar: colombo)
            .status(for: try store.plans()[0], now: date("2026-12-01 12:00")).usedBytes == 5_600)
        let profiles = try store.networks()
        #expect(profiles.map(\.id) == [newID])
        #expect(profiles[0].name == NetworkProfile.forgottenName)
        #expect(profiles[0].lastSeen == date("2026-12-01 10:00").addingTimeInterval(30))
    }

    @Test func withoutMovingThePendingReadingsTheNameWouldBeWrittenBack() throws {
        // The hazard the fix removes: a batch collected before "Forget" re-creates the named profile and history.
        let store = try makeStore()
        let engine = engineWithPendingTraffic()
        try store.forgetNetworkName(id: secretID)
        try store.record(engine.takeBatch(bootTime: 1, at: date("2026-12-01 10:01")))
        #expect(try storedText(store).contains(secret))
    }

    @Test func pendingBatchWithOnlyTheProfileIsAnonymised() {
        var batch = UsageBatch()
        let t = date("2026-12-01 10:00")
        var named = profile(at: t)
        named.customName = "Upstairs"
        batch.networks = [named, profile("wifi:Other", "Other", at: t)]
        batch.add(UsageBucket(bucket: TimeBucket.start(for: t), networkID: "wifi:Other", rxBytes: 7, txBytes: 0))
        batch.forgetNetwork(id: secretID, as: "forgotten:test")
        #expect(batch.networks.map(\.id) == ["forgotten:test", "wifi:Other"])
        #expect(batch.networks[0].name == NetworkProfile.forgottenName && batch.networks[0].customName == nil)
        #expect(batch.usage.map(\.networkID) == ["wifi:Other"])
    }

    @Test func pendingReadingsMergeWithAnExistingAnonymousRow() {
        var batch = UsageBatch()
        let bucket = TimeBucket.start(for: date("2026-12-01 10:00"))
        batch.add(UsageBucket(bucket: bucket, networkID: "forgotten:test", rxBytes: 10, txBytes: 1))
        batch.add(UsageBucket(bucket: bucket, networkID: secretID, rxBytes: 20, txBytes: 2, approximateBytes: 3))
        batch.forgetNetwork(id: secretID, as: "forgotten:test")
        #expect(batch.usage == [UsageBucket(bucket: bucket, networkID: "forgotten:test", rxBytes: 30, txBytes: 3, approximateBytes: 3)])
    }

    @Test func replacementIDMustBeAnonymous() throws {
        let store = try makeStore()
        var b = UsageBatch()
        b.add(UsageBucket(bucket: TimeBucket.start(for: date("2026-12-01 10:00")), networkID: secretID, rxBytes: 1, txBytes: 0))
        try store.record(b)
        #expect(throws: UsageStoreError.self) { try store.forgetNetworkName(id: secretID, as: "wifi:Another") }
        #expect(try store.totals(in: day1, networkIDs: [secretID]).rxBytes == 1) // nothing changed
    }
}

@Suite("Review: networks removed from the list")
struct RemovedNetworkNameTests {
    @Test func removedNetworksShowAReadableName() {
        #expect(NetworkProfile.nameForRemovedNetwork(id: "wifi:Home Wi‑Fi") == "Home Wi‑Fi")
        #expect(NetworkProfile.nameForRemovedNetwork(id: "wifi:a:b") == "a:b")
        #expect(NetworkProfile.nameForRemovedNetwork(id: "hotspot:iPhone") == "iPhone")
        #expect(NetworkProfile.nameForRemovedNetwork(id: "ethernet:en5") == "en5")
        #expect(NetworkProfile.nameForRemovedNetwork(id: NetworkProfile.hiddenWiFiID) == "Hidden Wi‑Fi")
        #expect(NetworkProfile.nameForRemovedNetwork(id: NetworkProfile.legacyUnknownWiFiID) == NetworkProfile.legacyUnknownWiFiName)
        #expect(NetworkProfile.nameForRemovedNetwork(id: "forgotten:ABC") == NetworkProfile.forgottenName)
        #expect(NetworkProfile.nameForRemovedNetwork(id: "wifi:") == "wifi:")
    }

    @Test func removedNetworksAreListedUntilForgottenAndForgottenOnesAreNot() throws {
        let store = try makeStore()
        var b = UsageBatch()
        let bucket = TimeBucket.start(for: date("2026-12-01 10:00"))
        for id in [secretID, NetworkProfile.hiddenWiFiID, "forgotten:old", NetworkProfile.unattributedID] {
            b.add(UsageBucket(bucket: bucket, networkID: id, rxBytes: 10, txBytes: 0))
        }
        b.networks = [profile(at: date("2026-12-01 10:00"))]
        try store.record(b)
        try store.deleteNetworkProfile(id: secretID)
        #expect(try store.networkIDsWithoutProfile() == [NetworkProfile.hiddenWiFiID, secretID]) // sorted by ID
        try store.forgetNetworkName(id: secretID)
        #expect(try store.networkIDsWithoutProfile() == [NetworkProfile.hiddenWiFiID])
        #expect(!(try storedText(store)).contains(secret))
    }
}

@Suite("Review: plans are read one row at a time")
struct PlanRowDecodingTests {
    private func storeWithPlans(_ folder: URL) throws -> (UsageStore, [DataPlan]) {
        let store = try UsageStore(url: folder.appendingPathComponent("netora.sqlite"))
        let plans = [DataPlan(name: "Home", limitBytes: 1_000), DataPlan(name: "Phone", limitBytes: 2_000), DataPlan(name: "Office", limitBytes: 3_000)]
        for (i, p) in plans.enumerated() { try store.savePlan(p, sort: i) }
        return (store, plans)
    }

    private func damage(_ folder: URL, planID: UUID, json: String) throws {
        let other = try SQLiteDatabase(path: folder.appendingPathComponent("netora.sqlite").path)
        try other.prepare("UPDATE plans SET json = ? WHERE id = ?").run(json, planID.uuidString)
        try other.close()
    }

    private func removeFolder(_ url: URL) {
        do { try FileManager.default.removeItem(at: url) } catch { Issue.record("couldn't remove the test folder: \(error)") }
    }

    private func tempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("netora-review-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func oneDamagedPlanDoesNotHideTheOthers() throws {
        let folder = try tempFolder()
        defer { removeFolder(folder) }
        let (store, plans) = try storeWithPlans(folder)
        try damage(folder, planID: plans[1].id, json: "{\"broken\": true}")

        let list = try store.loadPlans()
        #expect(list.plans == [plans[0], plans[2]]) // order kept
        #expect(list.unreadableIDs == [plans[1].id.uuidString])
        // The strict read still refuses to pretend the list is complete.
        #expect(throws: UsageStoreError.self) { _ = try store.plans() }
        // The damaged row is kept unchanged, not deleted.
        let other = try SQLiteDatabase(path: folder.appendingPathComponent("netora.sqlite").path)
        let kept = try other.prepare("SELECT json FROM plans WHERE id = ?").first([plans[1].id.uuidString]) { $0.string(0) }
        try other.close()
        #expect(kept == "{\"broken\": true}")
    }

    @Test func notJSONAndWrongTypesAreBothReported() throws {
        let folder = try tempFolder()
        defer { removeFolder(folder) }
        let (store, plans) = try storeWithPlans(folder)
        try damage(folder, planID: plans[0].id, json: "not json at all")
        try damage(folder, planID: plans[2].id, json: "{\"id\": 5, \"name\": [], \"limitBytes\": -1}")
        let list = try store.loadPlans()
        #expect(list.plans == [plans[1]])
        #expect(list.unreadableIDs == [plans[0].id.uuidString, plans[2].id.uuidString])
    }

    @Test func allReadableMeansNothingReported() throws {
        let store = try makeStore()
        #expect(try store.loadPlans() == PlanList())
        let p = DataPlan(name: "Home", limitBytes: 1_000)
        try store.savePlan(p)
        #expect(try store.loadPlans() == PlanList(plans: [p], unreadableIDs: []))
        #expect(try store.plans() == [p])
    }

    @Test func reportsStillIncludeTheReadablePlans() throws {
        let folder = try tempFolder()
        defer { removeFolder(folder) }
        let (store, plans) = try storeWithPlans(folder)
        try damage(folder, planID: plans[0].id, json: "{}")
        let report = try ReportBuilder(store: store, calendar: colombo).weekly(for: day1, now: date("2026-12-02 08:00"), id: "test")
        #expect(report.plans.map(\.name) == ["Phone", "Office"])
    }
}

@Suite("Review: warning and critical thresholds compared as the sliders show them")
struct ThresholdRoundingTests {
    // The plan editor's sliders: warning 0.5...0.99 and critical 0.6...1.0, both in steps of 0.01.
    private static let warningLower = 0.5
    private static let criticalLower = 0.6
    private static let percents = [66, 67, 81, 82, 83, 84, 85, 89, 90, 91]

    private func draft(warning: Double, critical: Double) -> PlanDraft {
        var d = PlanDraft(plan: DataPlan(name: "Home", limitBytes: 100_000_000_000), style: .decimal)
        d.warningThreshold = warning
        d.criticalThreshold = critical
        return d
    }

    private static func slider(_ lower: Double, percent: Int) -> Double {
        lower + Double(percent - Int((lower * 100).rounded())) * 0.01
    }

    @Test(arguments: percents)
    func sameShownPercentIsAllowed(percent: Int) {
        let warning = Self.slider(Self.warningLower, percent: percent)
        let critical = Self.slider(Self.criticalLower, percent: percent)
        #expect(AlertEngine.wholePercent(warning) == percent && AlertEngine.wholePercent(critical) == percent)
        #expect(!draft(warning: warning, critical: critical).problems.contains(.criticalBelowWarning),
                "warning \(warning) vs critical \(critical)")
        // Also when each value is built by adding the step n times, as a slider may.
        var w = Self.warningLower, c = Self.criticalLower
        for _ in 0..<(percent - 50) { w += 0.01 }
        for _ in 0..<(percent - 60) { c += 0.01 }
        #expect(AlertEngine.wholePercent(w) == percent && AlertEngine.wholePercent(c) == percent)
        #expect(!draft(warning: w, critical: c).problems.contains(.criticalBelowWarning), "warning \(w) vs critical \(c)")
        #expect(!draft(warning: c, critical: w).problems.contains(.criticalBelowWarning), "warning \(c) vs critical \(w)")
    }

    @Test(arguments: percents)
    func criticalOnePercentBelowWarningIsStillRefused(percent: Int) {
        let warning = Self.slider(Self.warningLower, percent: percent)
        let critical = Self.slider(Self.criticalLower, percent: percent - 1)
        #expect(draft(warning: warning, critical: critical).problems.contains(.criticalBelowWarning))
        #expect(!draft(warning: warning, critical: Self.slider(Self.criticalLower, percent: percent + 1)).problems.contains(.criticalBelowWarning))
    }

    @Test func rawComparisonWouldHaveRefusedTheseEqualPercentages() {
        // Documents the cause: with both sliders showing the same percentage, the critical value is the smaller
        // Double, so `critical < warning` used to block Save.
        let refused = Self.percents.filter { p in
            Self.slider(Self.criticalLower, percent: p) < Self.slider(Self.warningLower, percent: p)
        }
        #expect(refused.contains(90) && refused.contains(66))
    }
}
