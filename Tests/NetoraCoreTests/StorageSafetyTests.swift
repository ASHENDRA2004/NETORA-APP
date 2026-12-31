import Foundation
import SQLite3
import Testing
@testable import NetoraCore

// MOCK DATA NOTICE: every database here is a disposable fixture in a temporary folder or in memory.
// None of these tests opens ~/Library/Application Support/NETORA.

/// A fresh temporary folder, removed when the test ends.
private final class TempFolder {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("netora-safety-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    var db: URL { url.appendingPathComponent("netora.sqlite") }
    func contents() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() }
}

private let colombo = cal("Asia/Colombo")
private let day1 = DateInterval(start: date("2026-12-01 00:00"), duration: 86_400)

private func usage(_ network: String, _ rx: UInt64, at time: String = "2026-12-01 10:00") -> UsageBucket {
    UsageBucket(bucket: TimeBucket.start(for: date(time)), networkID: network, rxBytes: rx, txBytes: 0)
}

/// Bytes of the database file and its WAL, as they are on disk.
private func bytesOnDisk(_ db: URL) throws -> Data {
    var data = try Data(contentsOf: db)
    if let wal = try? Data(contentsOf: URL(fileURLWithPath: db.path + "-wal")) { data.append(wal) }
    return data
}

private func contains(_ haystack: Data, _ needle: String) -> Bool {
    haystack.range(of: Data(needle.utf8)) != nil
}

/// Expects `body` to throw a `UsageStoreError` that `matches` accepts.
private func expectStoreError(_ matches: (UsageStoreError) -> Bool, sourceLocation: SourceLocation = #_sourceLocation,
                              _ body: () throws -> Void) {
    let error = #expect(throws: UsageStoreError.self, sourceLocation: sourceLocation) { try body() }
    if let error { #expect(matches(error), "unexpected error: \(error)", sourceLocation: sourceLocation) }
}

private func isReadFailure(_ e: UsageStoreError) -> Bool { if case .readFailed = e { return true }; return false }
private func isWriteFailure(_ e: UsageStoreError) -> Bool { if case .writeFailed = e { return true }; return false }

// MARK: - S1 integrity check and recovery

@Suite("Storage safety: damaged database")
struct DamagedDatabaseTests {
    private func writeDamagedSet(in folder: TempFolder) throws -> [String: Data] {
        let files = [
            "netora.sqlite": Data(String(repeating: "this is not an SQLite database ", count: 200).utf8),
            "netora.sqlite-wal": Data("recent committed records".utf8),
            "netora.sqlite-shm": Data("shared memory index".utf8),
        ]
        for (name, data) in files { try data.write(to: folder.url.appendingPathComponent(name)) }
        return files
    }

    @Test func confirmedCorruptionMovesDatabaseWALAndSHMTogether() throws {
        let folder = try TempFolder()
        let original = try writeDamagedSet(in: folder)

        let store = try UsageStore(url: folder.db)

        let backup = try #require(store.recoveredCorruptDatabaseBackup)
        #expect(try FileManager.default.contentsOfDirectory(atPath: backup.path).sorted() == original.keys.sorted())
        // The database and the WAL (which can hold recent committed records) are kept byte for byte.
        // The -shm is SQLite's rebuildable index of the WAL; SQLite refreshes it whenever it opens the file.
        for name in ["netora.sqlite", "netora.sqlite-wal"] {
            #expect(try Data(contentsOf: backup.appendingPathComponent(name)) == original[name])
        }
        // The new database works.
        var b = UsageBatch()
        b.add(usage("wifi:Home", 42))
        try store.record(b)
        #expect(try store.totals(in: day1).rxBytes == 42)
    }

    @Test func damagedPagesInARealDatabaseAreDetected() throws {
        let folder = try TempFolder()
        do {
            let store = try UsageStore(url: folder.db)
            var b = UsageBatch()
            for i in 0..<2_000 { b.add(usage("wifi:Net\(i)", UInt64(i + 1), at: "2026-12-01 10:00")) }
            try store.record(b)
        } // closing checkpoints the WAL into the main file
        var bytes = try Data(contentsOf: folder.db)
        let pageSize = 4_096
        #expect(bytes.count > pageSize * 4)
        bytes.replaceSubrange(pageSize..<(pageSize * 3), with: Data(repeating: 0xA5, count: pageSize * 2))
        try bytes.write(to: folder.db)

        let store = try UsageStore(url: folder.db)
        #expect(store.recoveredCorruptDatabaseBackup != nil)
        #expect(try store.totals(in: day1).total == 0)
    }

    @Test func failedMoveKeepsEveryFileInPlaceAndDeletesNothing() throws {
        let folder = try TempFolder()
        let original = try writeDamagedSet(in: folder)
        var fs = StoreFileSystem.standard
        let realMove = fs.moveItem
        fs.moveItem = { from, to in
            if from.hasSuffix("-wal") { throw CocoaError(.fileWriteNoPermission) }
            try realMove(from, to)
        }

        expectStoreError({ e in
            guard case .corruptDatabaseNotMoved(_, let left, _) = e else { return false }
            return left.isEmpty
        }) {
            _ = try UsageStore(url: folder.db, fileSystem: fs)
        }
        // The database that had already been moved was put back; nothing was deleted; no backup folder is left.
        #expect(try folder.contents() == original.keys.sorted())
        for name in ["netora.sqlite", "netora.sqlite-wal"] {
            #expect(try Data(contentsOf: folder.url.appendingPathComponent(name)) == original[name])
        }
    }

    @Test func integrityCheckThatCannotRunChangesNothing() throws {
        let folder = try TempFolder()
        // A healthy database in rollback-journal mode, locked exclusively by another connection,
        // so the check cannot even read it.
        var other: OpaquePointer?
        #expect(sqlite3_open(folder.db.path, &other) == SQLITE_OK)
        defer { sqlite3_close(other) }
        #expect(sqlite3_exec(other, "CREATE TABLE t(x); INSERT INTO t VALUES(1);", nil, nil, nil) == SQLITE_OK)
        let before = try Data(contentsOf: folder.db)
        #expect(sqlite3_exec(other, "BEGIN EXCLUSIVE; INSERT INTO t VALUES(2);", nil, nil, nil) == SQLITE_OK)

        expectStoreError({ e in
            if case .integrityCheckCouldNotRun = e { return true }
            return false
        }) {
            _ = try UsageStore(url: folder.db)
        }
        #expect(sqlite3_exec(other, "ROLLBACK", nil, nil, nil) == SQLITE_OK)
        // Not moved, not deleted, not rewritten.
        #expect(try folder.contents() == ["netora.sqlite"])
        #expect(try Data(contentsOf: folder.db) == before)
    }

    @Test func userFacingMessagesHaveNoSQLiteCodes() {
        let errors: [UsageStoreError] = [
            .integrityCheckCouldNotRun(detail: "SQLite error 5: database is locked"),
            .corruptDatabaseNotMoved(backupFolder: "/tmp/x", filesLeftInBackup: ["netora.sqlite"], detail: "SQLite error 11"),
            .readFailed(what: "usage totals", detail: "SQLite error 1: no such table"),
            .writeFailed(what: "the data plan", detail: "SQLite error 13: disk full"),
        ]
        for e in errors {
            let text = e.errorDescription ?? ""
            #expect(!text.isEmpty)
            #expect(!text.contains("SQLite"))
            #expect(!text.contains("error 1"))
        }
    }
}

// MARK: - S2 / S4 failures are reported, not turned into zeros

@Suite("Storage safety: failures are reported")
struct FailureReportingTests {
    /// Opens a store on a temporary file, then removes tables behind its back through a second connection.
    private func storeWithMissingTables(_ folder: TempFolder, _ tables: [String]) throws -> UsageStore {
        let store = try UsageStore(url: folder.db)
        var b = UsageBatch()
        b.add(usage("wifi:Home", 500))
        try store.record(b)
        let other = try SQLiteDatabase(path: folder.db.path)
        for t in tables { try other.execute("DROP TABLE \(t)") }
        try other.close()
        return store
    }

    @Test func readFailuresThrowInsteadOfReturningZeroOrEmpty() throws {
        let folder = try TempFolder()
        let store = try storeWithMissingTables(folder, ["usage", "app_usage", "networks", "plans", "reports", "alert_log", "meta", "checkpoints", "coverage"])
        expectStoreError(isReadFailure) { _ = try store.totals(in: day1) }
        expectStoreError(isReadFailure) { _ = try store.bucketRows(in: day1) }
        expectStoreError(isReadFailure) { _ = try store.daily(in: day1, calendar: colombo) }
        expectStoreError(isReadFailure) { _ = try store.appTotals(in: day1) }
        expectStoreError(isReadFailure) { _ = try store.networkTotals(in: day1) }
        expectStoreError(isReadFailure) { _ = try store.networks() }
        expectStoreError(isReadFailure) { _ = try store.plans() }
        expectStoreError(isReadFailure) { _ = try store.reports() }
        expectStoreError(isReadFailure) { _ = try store.hasReport(id: "weekly-2026-11-30") }
        expectStoreError(isReadFailure) { _ = try store.alertWasSent("k") }
        expectStoreError(isReadFailure) { _ = try store.meta("firstLaunch") }
        expectStoreError(isReadFailure) { _ = try store.loadCheckpoints() }
        expectStoreError(isReadFailure) { _ = try store.earliestRecord() }
        expectStoreError(isReadFailure) { _ = try store.exportUsageCSV() }
        expectStoreError(isReadFailure) { _ = try ReportBuilder(store: store, calendar: colombo).weekly(for: day1) }
    }

    @Test func unreadablePlanIsAnErrorNotAnEmptyList() throws {
        let folder = try TempFolder()
        let store = try UsageStore(url: folder.db)
        try store.savePlan(DataPlan(name: "Home", limitBytes: 1_000))
        let other = try SQLiteDatabase(path: folder.db.path)
        try other.execute("UPDATE plans SET json = '{\"broken\": true}'")
        try other.close()
        expectStoreError(isReadFailure) { _ = try store.plans() }
    }

    @Test func failedWritesThrow() throws {
        let folder = try TempFolder()
        let store = try storeWithMissingTables(folder, ["meta", "alert_log", "usage"])
        expectStoreError(isWriteFailure) { try store.setMeta("lastPrune", "1") }
        expectStoreError(isWriteFailure) { try store.markAlertSent("plan.x.1.80") }
        expectStoreError(isWriteFailure) { try store.prune(before: date("2026-12-02 00:00")) }
        var b = UsageBatch()
        b.add(usage("wifi:Home", 1))
        expectStoreError(isWriteFailure) { try store.record(b) }
    }

    @Test func failedBatchCommitsNothing() throws {
        let folder = try TempFolder()
        let store = try UsageStore(url: folder.db)
        let other = try SQLiteDatabase(path: folder.db.path)
        try other.execute("DROP TABLE networks")
        try other.close()
        var b = UsageBatch()
        b.add(usage("wifi:Home", 999))
        b.networks = [NetworkProfile(id: "wifi:Home", name: "Home", kind: .wifi, firstSeen: Date(), lastSeen: Date())]
        expectStoreError(isWriteFailure) { try store.record(b) }
        // The usage rows were in the same transaction, so they were rolled back too.
        #expect(try store.totals(in: day1).total == 0)
    }
}

// MARK: - S3 delete everything

@Suite("Storage safety: delete everything")
struct DeleteEverythingTests {
    @Test func batchCollectedBeforeDeletionIsRefused() throws {
        let store = try makeStore()
        let generation = store.dataGeneration
        var pending = UsageBatch()
        pending.add(usage("wifi:Home", 1_000))

        let newGeneration = try store.deleteAllData()
        #expect(newGeneration != generation)
        #expect(store.dataGeneration == newGeneration)

        #expect(throws: UsageStoreError.batchFromBeforeDeletion) {
            try store.record(pending, expectedGeneration: generation)
        }
        #expect(try store.totals(in: day1).total == 0)
        // A batch collected after the deletion is written normally.
        try store.record(pending, expectedGeneration: newGeneration)
        #expect(try store.totals(in: day1).rxBytes == 1_000)
    }

    @Test func deletedDataIsGoneFromTheFileAndItsWAL() throws {
        let folder = try TempFolder()
        let store = try UsageStore(url: folder.db)
        var b = UsageBatch()
        b.add(usage("wifi:SecretCafeNetwork", 1_000))
        b.networks = [NetworkProfile(id: "wifi:SecretCafeNetwork", name: "SecretCafeNetwork", kind: .wifi, firstSeen: Date(), lastSeen: Date())]
        try store.record(b)
        #expect(contains(try bytesOnDisk(folder.db), "SecretCafeNetwork"))

        try store.deleteAllData()
        #expect(!contains(try bytesOnDisk(folder.db), "SecretCafeNetwork"))
        #expect(try store.networks().isEmpty)
    }

    @Test func failedDeletionKeepsAllData() throws {
        let folder = try TempFolder()
        let store = try UsageStore(url: folder.db)
        var b = UsageBatch()
        b.add(usage("wifi:Home", 700))
        try store.record(b)
        let generation = store.dataGeneration
        // Another connection holds the write lock, so the deletion cannot start.
        let other = try SQLiteDatabase(path: folder.db.path)
        try other.execute("BEGIN IMMEDIATE")
        expectStoreError(isWriteFailure) { try store.deleteAllData() }
        try other.execute("ROLLBACK")
        try other.close()
        #expect(try store.totals(in: day1).rxBytes == 700)
        #expect(store.dataGeneration == generation)
    }
}

// MARK: - S5 profile removal and forgetting a network name

@Suite("Storage safety: forgetting a network")
struct ForgetNetworkTests {
    @Test func removingAProfileKeepsHistoryUnderItsID() throws {
        let store = try makeStore()
        var b = UsageBatch()
        b.add(usage("wifi:Example", 100))
        b.networks = [NetworkProfile(id: "wifi:Example", name: "Example", kind: .wifi, firstSeen: Date(), lastSeen: Date())]
        try store.record(b)
        try store.deleteNetworkProfile(id: "wifi:Example")
        #expect(try store.networks().isEmpty)
        #expect(try store.totals(in: day1).rxBytes == 100)
        // The ID (with the name in it) is still in history, and can be found for forgetting.
        #expect(try store.networkIDsWithoutProfile() == ["wifi:Example"])
    }

    @Test func forgetRemovesTheNameEverywhereAndKeepsTheUsage() throws {
        let folder = try TempFolder()
        let store = try UsageStore(url: folder.db)
        let secret = "ExampleCafeNet"
        let id = "wifi:" + secret
        var b = UsageBatch()
        b.add(usage(id, 1_000))
        b.add(usage("wifi:Other", 50))
        b.addCoverage(bucket: TimeBucket.start(for: date("2026-12-01 10:00")), seconds: 900)
        b.networks = [NetworkProfile(id: id, name: secret, kind: .wifi, firstSeen: date("2026-11-01 00:00"), lastSeen: date("2026-12-01 10:00"))]
        try store.record(b)
        try store.renameNetwork(id: id, to: secret + " (upstairs)")
        let plan = DataPlan(name: "Café plan", limitBytes: 123_456_789_012, resetDay: 7, warningThreshold: 0.65, criticalThreshold: 0.9,
                            networkIDs: [id, "wifi:Other"], dailyLimitBytes: 5_000)
        try store.savePlan(plan)
        let report = try ReportBuilder(store: store, calendar: colombo).weekly(for: day1, now: date("2026-12-02 08:00"), id: "daily-test")
        try store.saveReport(StoredReport(id: report.id, kind: "weekly", periodStart: day1.start, periodEnd: day1.end,
                                          generatedAt: Date(), json: try ReportExporter.json(report)))
        let usedBefore = try PlanCalculator(store: store, calendar: colombo).status(for: plan, now: date("2026-12-01 12:00")).usedBytes

        let newID = try store.forgetNetworkName(id: id)

        #expect(NetworkProfile.isForgotten(newID))
        // No usage lost.
        #expect(try store.totals(in: day1).rxBytes == 1_050)
        #expect(try store.totals(in: day1, networkIDs: [newID]).rxBytes == 1_000)
        #expect(try store.totals(in: day1, networkIDs: [id]).total == 0)
        // Profile replaced by an anonymous one of the same kind.
        let profiles = try store.networks()
        #expect(profiles.count == 1)
        #expect(profiles[0].id == newID && profiles[0].displayName == NetworkProfile.forgottenName && profiles[0].kind == .wifi)
        #expect(try store.networkTotals(in: day1).first { $0.networkID == newID }?.name == NetworkProfile.forgottenName)
        // The plan keeps counting the same traffic; everything else in it is unchanged.
        let saved = try #require(try store.plans().first)
        var expected = plan
        expected.networkIDs = [newID, "wifi:Other"]
        #expect(saved == expected)
        #expect(try PlanCalculator(store: store, calendar: colombo).status(for: saved, now: date("2026-12-01 12:00")).usedBytes == usedBefore)
        // The saved report still decodes and no longer names the network.
        let stored = try #require(try store.reports().first)
        #expect(!contains(stored.json, secret))
        let decoded = try ReportExporter.decoder().decode(WeeklyReport.self, from: stored.json)
        #expect(decoded.networks.first { $0.networkID == newID }?.name == NetworkProfile.forgottenName)
        #expect(decoded.totals == report.totals)
        // Exports and the file on disk no longer contain the name.
        #expect(!(try store.exportUsageCSV()).contains(secret))
        #expect(!contains(try bytesOnDisk(folder.db), secret))
    }

    @Test func forgetWorksForHistoryWhoseProfileWasRemoved() throws {
        let store = try makeStore()
        var b = UsageBatch()
        b.add(usage("wifi:Example", 100))
        try store.record(b)
        let newID = try store.forgetNetworkName(id: "wifi:Example")
        #expect(try store.networkIDsWithoutProfile().isEmpty)
        #expect(try store.networkTotals(in: day1).first?.name == NetworkProfile.forgottenName)
        #expect(try store.totals(in: day1, networkIDs: [newID]).rxBytes == 100)
    }
}

// MARK: - S6 hidden Wi‑Fi vs a network named "unknown"

@Suite("Storage safety: network ID namespaces")
struct NetworkNamespaceTests {
    @Test func hiddenWiFiAndANetworkNamedUnknownStaySeparate() throws {
        #expect(NetworkProfile.wifiID(ssid: nil) == NetworkProfile.hiddenWiFiID)
        #expect(NetworkProfile.wifiID(ssid: "") == NetworkProfile.hiddenWiFiID)
        #expect(NetworkProfile.wifiID(ssid: "unknown") != NetworkProfile.wifiID(ssid: nil))
        #expect(NetworkProfile.wifiID(ssid: "wifi-hidden") != NetworkProfile.hiddenWiFiID)

        let store = try makeStore()
        var b = UsageBatch()
        b.add(usage(NetworkProfile.wifiID(ssid: nil), 7))
        b.add(usage(NetworkProfile.wifiID(ssid: "unknown"), 3))
        try store.record(b)
        #expect(try store.totals(in: day1, networkIDs: [NetworkProfile.wifiID(ssid: nil)]).rxBytes == 7)
        #expect(try store.totals(in: day1, networkIDs: [NetworkProfile.wifiID(ssid: "unknown")]).rxBytes == 3)
        let plan = DataPlan(name: "Named only", limitBytes: 100, networkIDs: [NetworkProfile.wifiID(ssid: "unknown")])
        #expect(try PlanCalculator(store: store, calendar: colombo).status(for: plan, now: date("2026-12-01 12:00")).usedBytes == 3)
    }

    /// Builds a database exactly as schema version 1 left it.
    private func makeVersion1Database(at url: URL, plans: [DataPlan]) throws {
        let v1 = try SQLiteDatabase(path: url.path)
        try v1.execute(UsageStore.schemaSQL)
        try v1.setUserVersion(1)
        try v1.prepare("INSERT INTO usage(bucket, network_id, rx, tx, approx) VALUES(?,?,?,0,0)")
            .run(TimeBucket.start(for: date("2026-11-20 10:00")), "wifi:unknown", 100)
        try v1.prepare("INSERT INTO usage(bucket, network_id, rx, tx, approx) VALUES(?,?,?,0,0)")
            .run(TimeBucket.start(for: date("2026-11-20 10:00")), "wifi:Home", 50)
        try v1.prepare("INSERT INTO networks(id, name, custom_name, kind, first_seen, last_seen) VALUES(?,?,?,?,?,?)")
            .run("wifi:unknown", "Wi‑Fi (name hidden)", "Café", "wifi", date("2026-11-01 00:00"), date("2026-11-20 10:00"))
        for (i, p) in plans.enumerated() {
            try v1.prepare("INSERT INTO plans(id, sort, json) VALUES(?,?,?)")
                .run(p.id.uuidString, i, String(decoding: try JSONEncoder().encode(p), as: UTF8.self))
        }
        try v1.close()
    }

    @Test func migrationFromVersion1KeepsOldRowsWithoutGuessing() throws {
        let folder = try TempFolder()
        let mixed = DataPlan(name: "Mixed", limitBytes: 10_000, resetDay: 1, networkIDs: ["wifi:unknown", "wifi:Home"])
        let home = DataPlan(name: "Home", limitBytes: 10_000, resetDay: 1, networkIDs: ["wifi:Home"])
        try makeVersion1Database(at: folder.db, plans: [mixed, home])
        let month = DateInterval(start: date("2026-11-01 00:00"), end: date("2026-12-01 00:00"))

        do {
            let store = try UsageStore(url: folder.db)
            // Old ambiguous rows moved to their own ID; nothing is counted as either kind.
            #expect(try store.totals(in: month, networkIDs: [NetworkProfile.legacyUnknownWiFiID]).rxBytes == 100)
            #expect(try store.totals(in: month, networkIDs: ["wifi:unknown"]).total == 0)
            #expect(try store.totals(in: month, networkIDs: [NetworkProfile.hiddenWiFiID]).total == 0)
            #expect(try store.totals(in: month).rxBytes == 150)
            let legacy = try #require(try store.networks().first { $0.id == NetworkProfile.legacyUnknownWiFiID })
            #expect(legacy.name == NetworkProfile.legacyUnknownWiFiName)
            #expect(legacy.customName == "Café")
            // A plan that included the old ID still counts everything it counted before.
            let plans = try store.plans()
            #expect(plans[0].networkIDs == [NetworkProfile.legacyUnknownWiFiID, NetworkProfile.hiddenWiFiID, "wifi:unknown", "wifi:Home"])
            #expect(plans[1] == home)
            var b = UsageBatch()
            b.add(usage(NetworkProfile.wifiID(ssid: nil), 7, at: "2026-11-25 10:00"))
            b.add(usage(NetworkProfile.wifiID(ssid: "unknown"), 3, at: "2026-11-25 10:00"))
            try store.record(b)
            let used = try PlanCalculator(store: store, calendar: colombo).status(for: plans[0], now: date("2026-11-28 12:00")).usedBytes
            #expect(used == 100 + 50 + 7 + 3)
        }

        // Reopening does not migrate again.
        let reopened = try UsageStore(url: folder.db)
        #expect(try reopened.plans()[0].networkIDs == [NetworkProfile.legacyUnknownWiFiID, NetworkProfile.hiddenWiFiID, "wifi:unknown", "wifi:Home"])
        #expect(try reopened.totals(in: month, networkIDs: [NetworkProfile.legacyUnknownWiFiID]).rxBytes == 100)
        let check = try SQLiteDatabase(path: folder.db.path, readOnly: true)
        #expect(try check.userVersion() == UsageStore.schemaVersion)
        try check.close()
    }

    @Test func databaseFromANewerVersionIsLeftUntouched() throws {
        let folder = try TempFolder()
        do {
            let db = try SQLiteDatabase(path: folder.db.path)
            try db.execute(UsageStore.schemaSQL)
            try db.setUserVersion(99)
            try db.close()
        }
        #expect(throws: UsageStoreError.newerDatabaseVersion(found: 99, supported: UsageStore.schemaVersion)) {
            _ = try UsageStore(url: folder.db)
        }
        let check = try SQLiteDatabase(path: folder.db.path, readOnly: true)
        #expect(try check.userVersion() == 99)
        try check.close()
    }
}

// MARK: - S7 SQLite binding

@Suite("Storage safety: SQLite binding")
struct BindingTests {
    private func expectRangeError(sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void) {
        let error = #expect(throws: SQLiteError.self, sourceLocation: sourceLocation) { try body() }
        #expect(error?.code == SQLITE_RANGE, sourceLocation: sourceLocation)
    }

    @Test func tooManyValuesAreRejected() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        let stmt = try db.prepare("SELECT ?")
        expectRangeError { _ = try stmt.first([1, 2]) { $0.int(0) } }
    }

    @Test func tooFewValuesAreRejected() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try db.execute("CREATE TABLE t(a, b)")
        expectRangeError { try db.prepare("INSERT INTO t(a, b) VALUES(?, ?)").run(1) }
        #expect(try db.prepare("SELECT COUNT(*) FROM t").first { $0.int(0) } == 0)
    }

    @Test func correctValuesStillWork() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        let stmt = try db.prepare("SELECT ?, ?, ?, ?")
        let row = try stmt.first([Int64(7), 2.5, "text", Optional<String>.none]) { ($0.int(0), $0.double(1), $0.string(2), $0.isNull(3)) }
        #expect(row?.0 == 7 && row?.1 == 2.5 && row?.2 == "text" && row?.3 == true)
    }

    @Test func statementIsResetWhenReadingFailsHalfway() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try db.execute("CREATE TABLE t(x); INSERT INTO t VALUES(1), (2), (3);")
        struct Stop: Error {}
        let stmt = try db.prepare("SELECT x FROM t")
        #expect(throws: Stop.self) { try stmt.query { _ in throw Stop() } }
        // A statement left mid-query keeps a read open, which makes VACUUM fail with "SQL statements in progress".
        try db.execute("VACUUM")
        #expect(try stmt.map { $0.int(0) } == [1, 2, 3])
    }

    @Test func statementIsResetWhenAStepFails() throws {
        let db = try SQLiteDatabase(path: ":memory:")
        try db.execute("CREATE TABLE t(x UNIQUE); INSERT INTO t VALUES(1);")
        let insert = try db.prepare("INSERT INTO t(x) VALUES(?)")
        #expect(throws: SQLiteError.self) { try insert.run(1) }
        try db.execute("VACUUM")
        try insert.run(2)
        #expect(try db.prepare("SELECT COUNT(*) FROM t").first { $0.int(0) } == 2)
    }
}
