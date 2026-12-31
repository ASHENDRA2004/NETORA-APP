import Foundation

/// Everything collected since the last flush, written in one transaction.
/// Counter checkpoints are written in the *same* transaction as the usage they produced,
/// so a crash can never cause traffic to be counted twice or lost (within one boot).
public struct UsageBatch: Sendable {
    public var usage: [UsageBucket] = []
    public var apps: [AppBucket] = []
    /// bucket → monitored seconds
    public var coverage: [Int64: Int] = [:]
    public var checkpoints: [CounterCheckpoint] = []
    public var networks: [NetworkProfile] = []

    public init() {}

    public var isEmpty: Bool { usage.isEmpty && apps.isEmpty && coverage.isEmpty && checkpoints.isEmpty && networks.isEmpty }

    public mutating func add(_ b: UsageBucket) {
        if let i = usage.firstIndex(where: { $0.bucket == b.bucket && $0.networkID == b.networkID }) {
            usage[i].rxBytes += b.rxBytes
            usage[i].txBytes += b.txBytes
            usage[i].approximateBytes += b.approximateBytes
        } else {
            usage.append(b)
        }
    }

    public mutating func add(_ a: AppBucket) {
        if let i = apps.firstIndex(where: { $0.bucket == a.bucket && $0.app.id == a.app.id }) {
            apps[i].rxBytes += a.rxBytes
            apps[i].txBytes += a.txBytes
        } else {
            apps.append(a)
        }
    }

    public mutating func addCoverage(bucket: Int64, seconds: Int) {
        coverage[bucket, default: 0] += seconds
    }

    /// After "Forget network name": moves readings not yet saved from `id` to the anonymous `newID`, and replaces
    /// the network's profile with an anonymous one, so the next save can't write the name back.
    public mutating func forgetNetwork(id: String, as newID: String) {
        guard id != newID else { return }
        let old = usage
        usage = []
        for var u in old {
            if u.networkID == id { u.networkID = newID }
            add(u)
        }
        var profiles: [NetworkProfile] = []
        for var p in networks {
            if p.id == id {
                p.id = newID
                p.name = NetworkProfile.forgottenName
                p.customName = nil
            }
            if let i = profiles.firstIndex(where: { $0.id == p.id }) {
                profiles[i].firstSeen = min(profiles[i].firstSeen, p.firstSeen)
                profiles[i].lastSeen = max(profiles[i].lastSeen, p.lastSeen)
            } else {
                profiles.append(p)
            }
        }
        networks = profiles
    }
}

/// Every stored data plan that could be read, plus the IDs of any whose saved data couldn't be read.
/// Unreadable plans are left in the database unchanged.
public struct PlanList: Equatable, Sendable {
    public var plans: [DataPlan]
    public var unreadableIDs: [String]

    public init(plans: [DataPlan] = [], unreadableIDs: [String] = []) {
        self.plans = plans
        self.unreadableIDs = unreadableIDs
    }
}

public struct StoredReport: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var kind: String
    public var periodStart: Date
    public var periodEnd: Date
    public var generatedAt: Date
    public var json: Data

    public init(id: String, kind: String, periodStart: Date, periodEnd: Date, generatedAt: Date, json: Data) {
        self.id = id
        self.kind = kind
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.generatedAt = generatedAt
        self.json = json
    }
}

/// Why a `UsageStore` operation failed, in words that can be shown to the user as they are.
/// The technical detail (SQLite codes, file paths) is kept separately for logs.
public enum UsageStoreError: Error, LocalizedError, Equatable, Sendable {
    /// The integrity check could not run (for example the file was busy or the disk had an error). Nothing was changed.
    case integrityCheckCouldNotRun(detail: String)
    /// The database is damaged and could not be set aside. Every file is still in its original place,
    /// except those listed in `filesLeftInBackup`, which are in `backupFolder`.
    case corruptDatabaseNotMoved(backupFolder: String, filesLeftInBackup: [String], detail: String)
    case openFailed(detail: String)
    case migrationFailed(detail: String)
    /// The database was written by a newer NETORA. It is left untouched.
    case newerDatabaseVersion(found: Int, supported: Int)
    case readFailed(what: String, detail: String)
    case writeFailed(what: String, detail: String)
    /// The batch was collected before "Delete everything" ran, so it was discarded instead of written.
    case batchFromBeforeDeletion
    /// The change was saved, but leftover copies of the old data could not be cleared from the file yet.
    case savedButCleanupIncomplete(what: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .integrityCheckCouldNotRun:
            return "NETORA couldn't check its usage database, so it didn't open it. Nothing was changed. Quit and reopen NETORA to try again."
        case .corruptDatabaseNotMoved(let folder, let left, _):
            if left.isEmpty {
                return "NETORA's usage database is damaged, and NETORA couldn't move it aside to start a new one. No files were deleted."
            }
            return "NETORA's usage database is damaged, and NETORA couldn't move it aside to start a new one. No files were deleted. "
                + "Some of them (\(left.joined(separator: ", "))) are now in “\(folder)”."
        case .openFailed:
            return "NETORA couldn't open its usage database."
        case .migrationFailed:
            return "NETORA couldn't update its usage database to the new format. Your data was not changed."
        case .newerDatabaseVersion:
            return "This usage database was created by a newer version of NETORA. Update NETORA to open it. Nothing was changed."
        case .readFailed(let what, _):
            return "NETORA couldn't read \(what) from its database."
        case .writeFailed(let what, _):
            return "NETORA couldn't save \(what). Nothing was changed."
        case .batchFromBeforeDeletion:
            return "Readings taken before your data was deleted were thrown away, as intended."
        case .savedButCleanupIncomplete(let what, _):
            return "\(what) NETORA couldn't finish clearing old copies from the database file yet; they are overwritten as NETORA keeps running."
        }
    }

    /// True when the requested change itself was committed and only the follow-up clean-up of the file failed.
    public var changeWasSaved: Bool {
        if case .savedButCleanupIncomplete = self { return true }
        return false
    }

    /// Technical detail for logs (never shown to the user as is).
    public var technicalDetail: String {
        switch self {
        case .integrityCheckCouldNotRun(let d), .openFailed(let d), .migrationFailed(let d): return d
        case .corruptDatabaseNotMoved(_, _, let d): return d
        case .newerDatabaseVersion(let found, let supported): return "user_version \(found) > \(supported)"
        case .readFailed(_, let d), .writeFailed(_, let d), .savedButCleanupIncomplete(_, let d): return d
        case .batchFromBeforeDeletion: return "stale batch"
        }
    }
}

/// File operations used when a damaged database is moved aside. Tests swap in failing versions.
struct StoreFileSystem: Sendable {
    var fileExists: @Sendable (String) -> Bool
    var fileSize: @Sendable (String) throws -> UInt64
    var createDirectory: @Sendable (String) throws -> Void
    var moveItem: @Sendable (_ from: String, _ to: String) throws -> Void
    var removeEmptyDirectory: @Sendable (String) throws -> Void

    static let standard = StoreFileSystem(
        fileExists: { FileManager.default.fileExists(atPath: $0) },
        fileSize: { path in
            let size = try FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber
            return size?.uint64Value ?? 0
        },
        createDirectory: { try FileManager.default.createDirectory(atPath: $0, withIntermediateDirectories: false) },
        moveItem: { try FileManager.default.moveItem(atPath: $0, toPath: $1) },
        removeEmptyDirectory: { path in
            guard try FileManager.default.contentsOfDirectory(atPath: path).isEmpty else { return }
            try FileManager.default.removeItem(atPath: path)
        })
}

/// The single owner of NETORA's SQLite database. All access is serialised on a private queue,
/// so it is safe to call from any thread / task (never call it from the main thread in hot paths).
///
/// Every read and write throws `UsageStoreError` on failure; nothing returns a made-up zero or empty list.
///
/// Sendable: `db` and `generation` are only touched inside `queue`, and every other stored property is immutable.
/// The compiler cannot see the queue confinement, which is why this one conformance is `@unchecked`; closures
/// sent to `queue` capture `self` (Sendable) rather than the non-Sendable connection.
public final class UsageStore: @unchecked Sendable {
    /// 2: hidden Wi‑Fi has its own ID (`NetworkProfile.hiddenWiFiID`); old ambiguous rows become `legacyUnknownWiFiID`.
    public static let schemaVersion = 2
    private let db: SQLiteDatabase
    private let queue = DispatchQueue(label: "app.netora.store", qos: .utility)
    /// Bumped by `deleteAllData()`. Only read or written on `queue`.
    private var generation: UInt64 = 0
    public let url: URL?
    /// Set when the database was found damaged at launch: the folder now holding the damaged files.
    /// NETORA started with a new, empty database. Show this to the user.
    public let recoveredCorruptDatabaseBackup: URL?

    public convenience init(url: URL?) throws {
        try self.init(url: url, fileSystem: .standard)
    }

    init(url: URL?, fileSystem: StoreFileSystem) throws {
        self.url = url
        if let url {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            } catch {
                throw UsageStoreError.openFailed(detail: "creating the NETORA folder failed: \(error)")
            }
            let (opened, backup) = try Self.openVerified(path: url.path, fileSystem: fileSystem)
            db = opened
            recoveredCorruptDatabaseBackup = backup
        } else {
            do { db = try SQLiteDatabase(path: ":memory:") } catch { throw UsageStoreError.openFailed(detail: "\(error)") }
            recoveredCorruptDatabaseBackup = nil
        }
        try migrate()
    }

    /// Checks an existing file before using it. Only a *confirmed* corruption (SQLite reports problems, or says the
    /// file is damaged or not a database) moves the files aside; a check that could not run changes nothing.
    private static func openVerified(path: String, fileSystem fs: StoreFileSystem) throws -> (SQLiteDatabase, URL?) {
        var backup: URL?
        if fs.fileExists(path) {
            let verdict: IntegrityResult
            do {
                verdict = try checkIntegrity(path: path)
            } catch let e as SQLiteError where e.meansCorruptFile {
                verdict = .corrupt([e.message])
            } catch {
                throw UsageStoreError.integrityCheckCouldNotRun(detail: "\(error)")
            }
            if case .corrupt(let problems) = verdict {
                backup = try moveAsideCorrupt(path: path, problems: problems, fileSystem: fs)
            }
        }
        do {
            return (try SQLiteDatabase(path: path), backup)
        } catch {
            throw UsageStoreError.openFailed(detail: "\(error)")
        }
    }

    /// Runs the check on its own read-only connection, which does not switch the journal mode and does not checkpoint
    /// or delete the WAL when it closes. The connection is closed before returning, so the files can be moved.
    private static func checkIntegrity(path: String) throws -> IntegrityResult {
        let checker = try SQLiteDatabase(path: path, readOnly: true)
        let verdict = try checker.quickCheck()
        try checker.close()
        return verdict
    }

    /// Moves the database and its `-wal` / `-shm` files together into a new timestamped folder next to them,
    /// checking each move. If any move fails, the files already moved are put back and nothing is deleted.
    private static func moveAsideCorrupt(path: String, problems: [String], fileSystem fs: StoreFileSystem) throws -> URL {
        let dbURL = URL(fileURLWithPath: path)
        let dir = dbURL.deletingLastPathComponent()
        let name = dbURL.lastPathComponent
        let stamp = Self.backupStamp.string(from: Date())
        var folder = dir.appendingPathComponent("\(name).damaged-\(stamp)", isDirectory: true)
        var n = 2
        while fs.fileExists(folder.path) {
            folder = dir.appendingPathComponent("\(name).damaged-\(stamp)-\(n)", isDirectory: true)
            n += 1
        }
        let problemText = problems.prefix(5).joined(separator: "; ")
        do {
            try fs.createDirectory(folder.path)
        } catch {
            throw UsageStoreError.corruptDatabaseNotMoved(backupFolder: folder.path, filesLeftInBackup: [],
                                                          detail: "creating backup folder failed: \(error) (problems: \(problemText))")
        }

        var moved: [(from: String, to: String)] = []
        for suffix in ["", "-wal", "-shm"] {
            let from = path + suffix
            guard fs.fileExists(from) else { continue }
            let to = folder.appendingPathComponent(name + suffix).path
            do {
                let size = try fs.fileSize(from)
                try fs.moveItem(from, to)
                moved.append((from, to))
                guard fs.fileExists(to), !fs.fileExists(from), try fs.fileSize(to) == size else {
                    throw SQLiteError(code: 0, message: "move of \(name + suffix) could not be verified")
                }
            } catch {
                // Put everything back where it was. Anything that cannot go back stays in the backup folder.
                var stuck: [String] = []
                for m in moved.reversed() where fs.fileExists(m.to) && !fs.fileExists(m.from) {
                    do { try fs.moveItem(m.to, m.from) } catch { stuck.append(URL(fileURLWithPath: m.to).lastPathComponent) }
                }
                var detail = "moving \(name + suffix) failed: \(error) (problems: \(problemText))"
                if stuck.isEmpty {
                    do { try fs.removeEmptyDirectory(folder.path) } catch { detail += "; empty backup folder left in place: \(error)" }
                }
                throw UsageStoreError.corruptDatabaseNotMoved(backupFolder: folder.path, filesLeftInBackup: stuck, detail: detail)
            }
        }
        return folder
    }

    private static let backupStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    /// Returns cached pages to the system. Call when the UI closes and the app goes back to idling in the menu bar.
    public func releaseMemory() {
        queue.async { [self] in db.releaseMemory() }
    }

    /// Runs a read on the store queue, turning any failure into a plain-language `UsageStoreError`.
    private func read<T>(_ what: String, _ body: () throws -> T) throws -> T {
        try queue.sync {
            do { return try body() } catch let e as UsageStoreError { throw e } catch {
                throw UsageStoreError.readFailed(what: what, detail: "\(error)")
            }
        }
    }

    /// Runs a write on the store queue. When `body` returns, the change is committed.
    private func write<T>(_ what: String, _ body: () throws -> T) throws -> T {
        try queue.sync {
            do { return try body() } catch let e as UsageStoreError { throw e } catch {
                throw UsageStoreError.writeFailed(what: what, detail: "\(error)")
            }
        }
    }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("NETORA", isDirectory: true).appendingPathComponent("netora.sqlite")
    }

    public static let schemaSQL = """
    CREATE TABLE IF NOT EXISTS usage (
        bucket      INTEGER NOT NULL,          -- unix seconds, 15-minute aligned
        network_id  TEXT    NOT NULL,
        rx          INTEGER NOT NULL DEFAULT 0, -- bytes downloaded (physical interfaces only)
        tx          INTEGER NOT NULL DEFAULT 0, -- bytes uploaded
        approx      INTEGER NOT NULL DEFAULT 0, -- bytes whose time/network is approximate
        PRIMARY KEY (bucket, network_id)
    ) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS app_usage (
        bucket  INTEGER NOT NULL,
        app_id  TEXT    NOT NULL,
        rx      INTEGER NOT NULL DEFAULT 0,
        tx      INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (bucket, app_id)
    ) WITHOUT ROWID;
    CREATE INDEX IF NOT EXISTS app_usage_by_app ON app_usage(app_id, bucket);
    CREATE TABLE IF NOT EXISTS apps (
        app_id      TEXT PRIMARY KEY,
        name        TEXT NOT NULL,
        bundle_path TEXT,
        is_system   INTEGER NOT NULL DEFAULT 0,
        last_seen   REAL
    );
    CREATE TABLE IF NOT EXISTS coverage (
        bucket  INTEGER PRIMARY KEY,
        seconds INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS networks (
        id          TEXT PRIMARY KEY,
        name        TEXT NOT NULL,
        custom_name TEXT,
        kind        TEXT NOT NULL,
        first_seen  REAL NOT NULL,
        last_seen   REAL NOT NULL
    );
    CREATE TABLE IF NOT EXISTS plans (
        id   TEXT PRIMARY KEY,
        sort INTEGER NOT NULL DEFAULT 0,
        json TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS reports (
        id           TEXT PRIMARY KEY,
        kind         TEXT NOT NULL,
        period_start REAL NOT NULL,
        period_end   REAL NOT NULL,
        generated_at REAL NOT NULL,
        json         TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS alert_log (
        key     TEXT PRIMARY KEY,
        sent_at REAL NOT NULL
    );
    CREATE TABLE IF NOT EXISTS checkpoints (
        name      TEXT PRIMARY KEY,
        idx       INTEGER NOT NULL,
        rx        INTEGER NOT NULL,
        tx        INTEGER NOT NULL,
        boot_time INTEGER NOT NULL,
        saved_at  REAL NOT NULL
    );
    CREATE TABLE IF NOT EXISTS meta (
        key   TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );
    """

    private func migrate() throws {
        try queue.sync {
            do {
                var version = try db.userVersion()
                if version > Self.schemaVersion {
                    throw UsageStoreError.newerDatabaseVersion(found: version, supported: Self.schemaVersion)
                }
                if version < 1 {
                    try db.transaction {
                        try db.execute(Self.schemaSQL)
                        try db.setUserVersion(1)
                    }
                    version = 1
                }
                if version < 2 {
                    // The version is written inside the same transaction, so a failure leaves the file exactly at v1.
                    try db.transaction {
                        try migrateHiddenWiFiNamespace()
                        try db.setUserVersion(2)
                    }
                    version = 2
                }
            } catch let e as UsageStoreError {
                throw e
            } catch {
                throw UsageStoreError.migrationFailed(detail: "\(error)")
            }
        }
    }

    /// v1 used `wifi:unknown` for hidden Wi‑Fi, which is also the ID of a real network named “unknown”.
    /// Old rows cannot be told apart, so they move to their own legacy ID instead of being guessed.
    /// Plans that included the old ID keep counting exactly what they counted before: the legacy rows, new hidden
    /// Wi‑Fi traffic and new traffic on a network really named “unknown”.
    private func migrateHiddenWiFiNamespace() throws {
        let old = NetworkProfile.version1AmbiguousWiFiID
        let legacy = NetworkProfile.legacyUnknownWiFiID
        try db.prepare("UPDATE usage SET network_id = ? WHERE network_id = ?").run(legacy, old)
        try db.prepare("UPDATE networks SET id = ?, name = ? WHERE id = ?").run(legacy, NetworkProfile.legacyUnknownWiFiName, old)
        try rewritePlanNetworkIDs { ids in
            guard ids.contains(old) else { return nil }
            var out: [String] = []
            for id in ids {
                let expanded = id == old ? [legacy, NetworkProfile.hiddenWiFiID, old] : [id]
                for e in expanded where !out.contains(e) { out.append(e) }
            }
            return out
        }
    }

    /// Rewrites each plan's `networkIDs` in its stored JSON. Only plans whose list changes are written back,
    /// and nothing else in the JSON is touched. Must run on `queue`, inside a transaction.
    private func rewritePlanNetworkIDs(_ transform: ([String]) -> [String]?) throws {
        let rows = try db.prepare("SELECT id, json FROM plans").map { ($0.string(0), $0.string(1)) }
        let update = try db.prepare("UPDATE plans SET json = ? WHERE id = ?")
        for (id, json) in rows {
            var root = try JSONSerialization.jsonObject(with: Data(json.utf8))
            guard var dict = root as? [String: Any], let ids = dict["networkIDs"] as? [String],
                  let newIDs = transform(ids) else { continue }
            dict["networkIDs"] = newIDs
            root = dict
            let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
            try update.run(String(decoding: data, as: UTF8.self), id)
        }
    }

    // MARK: - Writing

    /// The current data generation. Capture it when you start collecting a batch and pass it to `record`, so a batch
    /// collected before `deleteAllData()` can never write old traffic back.
    public var dataGeneration: UInt64 { queue.sync { generation } }

    /// Writes the batch in one transaction. When this returns, the batch is committed; when it throws, nothing was.
    /// - Parameter expectedGeneration: if given and `deleteAllData()` has run since, throws `.batchFromBeforeDeletion`.
    public func record(_ batch: UsageBatch, expectedGeneration: UInt64? = nil) throws {
        guard !batch.isEmpty else { return }
        try write("the latest usage readings") {
            if let expectedGeneration, expectedGeneration != generation { throw UsageStoreError.batchFromBeforeDeletion }
            try db.transaction {
                let u = try db.prepare("""
                    INSERT INTO usage(bucket, network_id, rx, tx, approx) VALUES(?,?,?,?,?)
                    ON CONFLICT(bucket, network_id) DO UPDATE SET
                      rx = rx + excluded.rx, tx = tx + excluded.tx, approx = approx + excluded.approx
                    """)
                for b in batch.usage { try u.run(b.bucket, b.networkID, b.rxBytes, b.txBytes, b.approximateBytes) }

                let a = try db.prepare("""
                    INSERT INTO app_usage(bucket, app_id, rx, tx) VALUES(?,?,?,?)
                    ON CONFLICT(bucket, app_id) DO UPDATE SET rx = rx + excluded.rx, tx = tx + excluded.tx
                    """)
                let ai = try db.prepare("""
                    INSERT INTO apps(app_id, name, bundle_path, is_system, last_seen) VALUES(?,?,?,?,?)
                    ON CONFLICT(app_id) DO UPDATE SET name = excluded.name, bundle_path = excluded.bundle_path,
                      is_system = excluded.is_system, last_seen = excluded.last_seen
                    """)
                var seenApps = Set<String>()
                for b in batch.apps {
                    try a.run(b.bucket, b.app.id, b.rxBytes, b.txBytes)
                    if seenApps.insert(b.app.id).inserted {
                        try ai.run(b.app.id, b.app.displayName, b.app.bundlePath, b.app.isSystem, TimeBucket.date(b.bucket))
                    }
                }

                let c = try db.prepare("""
                    INSERT INTO coverage(bucket, seconds) VALUES(?,?)
                    ON CONFLICT(bucket) DO UPDATE SET seconds = MIN(900, seconds + excluded.seconds)
                    """)
                for (bucket, seconds) in batch.coverage { try c.run(bucket, min(seconds, 900)) }

                if !batch.checkpoints.isEmpty {
                    try db.execute("DELETE FROM checkpoints")
                    let cp = try db.prepare("INSERT INTO checkpoints(name, idx, rx, tx, boot_time, saved_at) VALUES(?,?,?,?,?,?)")
                    for k in batch.checkpoints { try cp.run(k.name, k.index, k.rxBytes, k.txBytes, k.bootTime, k.savedAt) }
                }

                let n = try db.prepare("""
                    INSERT INTO networks(id, name, custom_name, kind, first_seen, last_seen) VALUES(?,?,NULL,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET name = excluded.name, kind = excluded.kind,
                      last_seen = MAX(last_seen, excluded.last_seen)
                    """)
                for p in batch.networks { try n.run(p.id, p.name, p.kind.rawValue, p.firstSeen, p.lastSeen) }
            }
        }
    }

    public func loadCheckpoints() throws -> [CounterCheckpoint] {
        try read("the saved traffic counters") {
            try db.prepare("SELECT name, idx, rx, tx, boot_time, saved_at FROM checkpoints").map {
                guard let index = UInt32(exactly: $0.int(1)) else {
                    throw SQLiteError(code: 0, message: "checkpoint index \($0.int(1)) is out of range")
                }
                return CounterCheckpoint(name: $0.string(0), index: index, rxBytes: $0.uint(2), txBytes: $0.uint(3),
                                         bootTime: $0.int(4), savedAt: $0.date(5))
            }
        }
    }

    // MARK: - Reading usage

    private func networkFilter(_ ids: [String]?) -> (String, [SQLBindable]) {
        guard let ids, !ids.isEmpty else { return ("", []) }
        return (" AND network_id IN (" + ids.map { _ in "?" }.joined(separator: ",") + ")", ids)
    }

    private func bounds(_ interval: DateInterval) -> [SQLBindable] {
        [TimeBucket.start(for: interval.start), Int64(ceil(interval.end.timeIntervalSince1970))]
    }

    public func totals(in interval: DateInterval, networkIDs: [String]? = nil) throws -> Totals {
        let (clause, params) = networkFilter(networkIDs)
        return try read("usage totals") {
            let sql = "SELECT COALESCE(SUM(rx),0), COALESCE(SUM(tx),0), COALESCE(SUM(approx),0) FROM usage WHERE bucket >= ? AND bucket < ?" + clause
            guard let t = try db.prepare(sql).first(bounds(interval) + params, {
                Totals(rxBytes: $0.uint(0), txBytes: $0.uint(1), approximateBytes: $0.uint(2))
            }) else { throw SQLiteError(code: 0, message: "aggregate query returned no row") }
            return t
        }
    }

    public func bucketRows(in interval: DateInterval, networkIDs: [String]? = nil) throws -> [Aggregator.Row] {
        let (clause, params) = networkFilter(networkIDs)
        return try read("usage history") {
            let sql = "SELECT bucket, SUM(rx), SUM(tx) FROM usage WHERE bucket >= ? AND bucket < ?" + clause + " GROUP BY bucket ORDER BY bucket"
            return try db.prepare(sql).map(bounds(interval) + params) { Aggregator.Row(bucket: $0.int(0), rx: $0.uint(1), tx: $0.uint(2)) }
        }
    }

    public func coverage(in interval: DateInterval) throws -> [Int64: Int] {
        try read("monitoring coverage") {
            var out: [Int64: Int] = [:]
            try db.prepare("SELECT bucket, seconds FROM coverage WHERE bucket >= ? AND bucket < ?").query(bounds(interval)) {
                out[$0.int(0)] = Int($0.int(1))
            }
            return out
        }
    }

    public func daily(in interval: DateInterval, calendar: Calendar, networkIDs: [String]? = nil) throws -> [DayUsage] {
        Aggregator.daily(rows: try bucketRows(in: interval, networkIDs: networkIDs),
                         coverage: try coverage(in: interval), interval: interval, calendar: calendar)
    }

    public func appTotals(in interval: DateInterval, limit: Int? = nil) throws -> [AppUsage] {
        try read("app usage") {
            var sql = """
                SELECT u.app_id, COALESCE(a.name, u.app_id), a.bundle_path, COALESCE(a.is_system, 0), SUM(u.rx), SUM(u.tx)
                FROM app_usage u LEFT JOIN apps a ON a.app_id = u.app_id
                WHERE u.bucket >= ? AND u.bucket < ?
                GROUP BY u.app_id ORDER BY SUM(u.rx) + SUM(u.tx) DESC
                """
            var params = bounds(interval)
            if let limit {
                sql += " LIMIT ?"
                params.append(limit)
            }
            return try db.prepare(sql).map(params) {
                AppUsage(app: AppIdentity(id: $0.string(0), displayName: $0.string(1), bundlePath: $0.optString(2), isSystem: $0.int(3) != 0)
                            .withFriendlyName(),
                         rxBytes: $0.uint(4), txBytes: $0.uint(5))
            }
        }
    }

    public func appRows(appID: String, in interval: DateInterval) throws -> [Aggregator.Row] {
        try read("app usage history") {
            try db.prepare("SELECT bucket, rx, tx FROM app_usage WHERE app_id = ? AND bucket >= ? AND bucket < ? ORDER BY bucket")
                .map([appID] + bounds(interval)) {
                    Aggregator.Row(bucket: $0.int(0), rx: $0.uint(1), tx: $0.uint(2))
                }
        }
    }

    public func networkTotals(in interval: DateInterval) throws -> [NetworkUsage] {
        try read("usage by network") {
            try db.prepare("""
                SELECT u.network_id, COALESCE(n.custom_name, n.name, u.network_id), n.kind, SUM(u.rx), SUM(u.tx)
                FROM usage u LEFT JOIN networks n ON n.id = u.network_id
                WHERE u.bucket >= ? AND u.bucket < ?
                GROUP BY u.network_id ORDER BY SUM(u.rx) + SUM(u.tx) DESC
                """).map(bounds(interval)) {
                    let id = $0.string(0)
                    let kind: NetworkKind
                    let name: String
                    if id == NetworkProfile.unattributedID {
                        (name, kind) = ("Unattributed (gaps / sleep)", .unattributed)
                    } else if $0.isNull(2) {
                        // No profile. A removed profile keeps showing its ID (see `deleteNetworkProfile`);
                        // a forgotten network never shows its anonymous ID.
                        (name, kind) = (NetworkProfile.isForgotten(id) ? NetworkProfile.forgottenName : $0.string(1), .unattributed)
                    } else {
                        (name, kind) = ($0.string(1), NetworkKind(rawValue: $0.string(2)) ?? .other)
                    }
                    return NetworkUsage(networkID: id, name: name, kind: kind, rxBytes: $0.uint(3), txBytes: $0.uint(4))
                }
        }
    }

    public func earliestRecord() throws -> Date? {
        try read("the start of your history") {
            let v: Int64?? = try db.prepare("SELECT MIN(bucket) FROM usage").first { $0.isNull(0) ? nil : $0.int(0) }
            guard let b = v ?? nil else { return nil }
            return TimeBucket.date(b)
        }
    }

    // MARK: - Networks

    public func networks() throws -> [NetworkProfile] {
        try read("your networks") {
            try db.prepare("SELECT id, name, custom_name, kind, first_seen, last_seen FROM networks ORDER BY last_seen DESC").map {
                NetworkProfile(id: $0.string(0), name: $0.string(1), customName: $0.optString(2),
                               kind: NetworkKind(rawValue: $0.string(3)) ?? .other, firstSeen: $0.date(4), lastSeen: $0.date(5))
            }
        }
    }

    /// Network IDs that have usage history but no profile (for example after "Remove profile").
    /// These IDs can still contain a Wi‑Fi name; pass them to `forgetNetworkName(id:)` to anonymise them.
    public func networkIDsWithoutProfile() throws -> [String] {
        try read("your networks") {
            try db.prepare("""
                SELECT DISTINCT u.network_id FROM usage u LEFT JOIN networks n ON n.id = u.network_id
                WHERE n.id IS NULL AND u.network_id <> ? ORDER BY u.network_id
                """).map([NetworkProfile.unattributedID]) { $0.string(0) }
                .filter { !NetworkProfile.isForgotten($0) }
        }
    }

    public func renameNetwork(id: String, to name: String?) throws {
        try write("the network name") {
            let value = name?.trimmingCharacters(in: .whitespaces)
            try db.prepare("UPDATE networks SET custom_name = ? WHERE id = ?").run(value?.isEmpty == true ? nil : value, id)
        }
    }

    /// Removes the profile only. Its historical usage stays in totals, reports and plans under the same network ID,
    /// which for Wi‑Fi contains the network name. Use `forgetNetworkName(id:)` to remove the name from history.
    public func deleteNetworkProfile(id: String) throws {
        try write("the change to your networks") { try db.prepare("DELETE FROM networks WHERE id = ?").run(id) }
    }

    /// Removes a network's name and ID from everything NETORA has stored, without losing any usage:
    /// history rows, the profile, data plans' network lists and saved reports all move to a new anonymous ID
    /// labelled “Forgotten network”. Plans that included the network keep counting its traffic.
    /// Runs in one transaction. Returns the new anonymous ID (or `id` itself when there is no name to forget).
    ///
    /// Readings collected but not yet saved still carry `id`: the caller must move them to the returned ID
    /// (`UsageBatch.forgetNetwork(id:as:)`) before they are recorded. Pass `newID` to know the ID in advance, which
    /// matters when this throws `.savedButCleanupIncomplete`: the change was committed under that ID.
    @discardableResult
    public func forgetNetworkName(id: String, as newID: String = NetworkProfile.newForgottenID()) throws -> String {
        guard id != NetworkProfile.unattributedID, !NetworkProfile.isForgotten(id) else { return id }
        guard NetworkProfile.isForgotten(newID) else {
            throw UsageStoreError.writeFailed(what: "the change to your networks", detail: "replacement ID \(newID) is not anonymous")
        }
        try write("the change to your networks") {
            try db.transaction {
                try db.prepare("UPDATE usage SET network_id = ? WHERE network_id = ?").run(newID, id)
                let profile = try db.prepare("SELECT kind, first_seen, last_seen FROM networks WHERE id = ?")
                    .first([id]) { ($0.string(0), $0.double(1), $0.double(2)) }
                try db.prepare("DELETE FROM networks WHERE id = ?").run(id)
                if let p = profile {
                    try db.prepare("INSERT INTO networks(id, name, custom_name, kind, first_seen, last_seen) VALUES(?,?,NULL,?,?,?)")
                        .run(newID, NetworkProfile.forgottenName, p.0, p.1, p.2)
                }
                try rewritePlanNetworkIDs { ids in
                    ids.contains(id) ? ids.map { $0 == id ? newID : $0 } : nil
                }
                try rewriteReports(forgetting: id, as: newID)
            }
        }
        try clearOldPageCopies(after: "The network name was removed.")
        return newID
    }

    /// Replaces the network everywhere inside saved report JSON. Must run on `queue`, inside a transaction.
    private func rewriteReports(forgetting id: String, as newID: String) throws {
        let rows = try db.prepare("SELECT id, json FROM reports").map { ($0.string(0), $0.string(1)) }
        let update = try db.prepare("UPDATE reports SET json = ? WHERE id = ?")
        for (reportID, json) in rows {
            let root = try JSONSerialization.jsonObject(with: Data(json.utf8))
            var changed = false
            let rewritten = Self.anonymise(root, id: id, newID: newID, changed: &changed)
            guard changed else { continue }
            let data = try JSONSerialization.data(withJSONObject: rewritten, options: [.prettyPrinted, .sortedKeys])
            try update.run(String(decoding: data, as: UTF8.self), reportID)
        }
    }

    /// Walks decoded JSON: any string equal to `id` becomes `newID`, and any object whose `networkID` is `id`
    /// also gets `name` set to “Forgotten network”.
    static func anonymise(_ value: Any, id: String, newID: String, changed: inout Bool) -> Any {
        if let s = value as? String {
            if s == id { changed = true; return newID }
            return s
        }
        if let array = value as? [Any] {
            return array.map { anonymise($0, id: id, newID: newID, changed: &changed) }
        }
        if var dict = value as? [String: Any] {
            let isThisNetwork = (dict["networkID"] as? String) == id
            for (k, v) in dict { dict[k] = anonymise(v, id: id, newID: newID, changed: &changed) }
            if isThisNetwork, dict["name"] != nil {
                dict["name"] = NetworkProfile.forgottenName
                changed = true
            }
            return dict
        }
        return value
    }

    /// After a privacy change: deleted content is already zeroed (`secure_delete`); this also empties the WAL,
    /// which can still hold the previous versions of changed pages.
    private func clearOldPageCopies(after what: String) throws {
        try queue.sync {
            do {
                let busy = try db.prepare("PRAGMA wal_checkpoint(TRUNCATE)").first { $0.int(0) }
                if db.path != ":memory:", busy != 0 {
                    throw SQLiteError(code: 5, message: "checkpoint could not complete (busy)")
                }
            } catch {
                throw UsageStoreError.savedButCleanupIncomplete(what: what, detail: "\(error)")
            }
        }
    }

    // MARK: - Plans

    /// Every plan, or an error if any stored plan can't be read. Use `loadPlans()` to get the readable plans
    /// even when one of them is damaged.
    public func plans() throws -> [DataPlan] {
        let list = try loadPlans()
        if let bad = list.unreadableIDs.first {
            throw UsageStoreError.readFailed(what: "your data plans", detail: "plan \(bad) could not be decoded")
        }
        return list.plans
    }

    /// Reads plans one row at a time: a plan whose saved data can't be decoded is reported in `unreadableIDs`
    /// instead of hiding every other plan. Nothing is changed in the database. Throws only if the table can't be read.
    public func loadPlans() throws -> PlanList {
        try read("your data plans") {
            var list = PlanList()
            let decoder = JSONDecoder()
            try db.prepare("SELECT id, json FROM plans ORDER BY sort, rowid").query { row in
                do {
                    list.plans.append(try decoder.decode(DataPlan.self, from: Data(row.string(1).utf8)))
                } catch {
                    NSLog("NETORA: data plan %@ could not be read and was skipped: %@", row.string(0), "\(error)")
                    list.unreadableIDs.append(row.string(0))
                }
            }
            return list
        }
    }

    public func savePlan(_ plan: DataPlan, sort: Int = 0) throws {
        let json: String
        do { json = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self) } catch {
            throw UsageStoreError.writeFailed(what: "the data plan", detail: "\(error)")
        }
        try write("the data plan") {
            try db.prepare("INSERT INTO plans(id, sort, json) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET json = excluded.json, sort = excluded.sort")
                .run(plan.id.uuidString, sort, json)
        }
    }

    public func deletePlan(id: UUID) throws {
        try write("the change to your data plans") { try db.prepare("DELETE FROM plans WHERE id = ?").run(id.uuidString) }
    }

    // MARK: - Reports

    public func saveReport(_ r: StoredReport) throws {
        try write("the report") {
            try db.prepare("""
                INSERT INTO reports(id, kind, period_start, period_end, generated_at, json) VALUES(?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET generated_at = excluded.generated_at, json = excluded.json
                """).run(r.id, r.kind, r.periodStart, r.periodEnd, r.generatedAt, String(decoding: r.json, as: UTF8.self))
        }
    }

    public func reports(kind: String? = nil) throws -> [StoredReport] {
        try read("your saved reports") {
            let sql = "SELECT id, kind, period_start, period_end, generated_at, json FROM reports"
                + (kind == nil ? "" : " WHERE kind = ?") + " ORDER BY period_start DESC"
            let params: [SQLBindable] = kind.map { [$0] } ?? []
            return try db.prepare(sql).map(params) {
                StoredReport(id: $0.string(0), kind: $0.string(1), periodStart: $0.date(2), periodEnd: $0.date(3),
                             generatedAt: $0.date(4), json: Data($0.string(5).utf8))
            }
        }
    }

    /// One saved report, or nil when none is stored under `id`. Reads only that record.
    public func report(id: String) throws -> StoredReport? {
        try read("the saved report") {
            try db.prepare("SELECT id, kind, period_start, period_end, generated_at, json FROM reports WHERE id = ?").first([id]) {
                StoredReport(id: $0.string(0), kind: $0.string(1), periodStart: $0.date(2), periodEnd: $0.date(3),
                             generatedAt: $0.date(4), json: Data($0.string(5).utf8))
            }
        }
    }

    public func hasReport(id: String) throws -> Bool {
        try read("your saved reports") { try db.prepare("SELECT 1 FROM reports WHERE id = ?").first([id]) { _ in true } ?? false }
    }

    // MARK: - Alerts & meta

    public func alertWasSent(_ key: String) throws -> Bool {
        try read("the alert history") { try db.prepare("SELECT 1 FROM alert_log WHERE key = ?").first([key]) { _ in true } ?? false }
    }

    public func lastAlert(_ key: String) throws -> Date? {
        try read("the alert history") { try db.prepare("SELECT sent_at FROM alert_log WHERE key = ?").first([key]) { $0.date(0) } }
    }

    public func markAlertSent(_ key: String, at date: Date = Date()) throws {
        try write("the alert history") {
            try db.prepare("INSERT INTO alert_log(key, sent_at) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET sent_at = excluded.sent_at")
                .run(key, date)
        }
    }

    public func meta(_ key: String) throws -> String? {
        try read("NETORA's saved state") { try db.prepare("SELECT value FROM meta WHERE key = ?").first([key]) { $0.string(0) } }
    }

    public func setMeta(_ key: String, _ value: String) throws {
        try write("NETORA's saved state") {
            try db.prepare("INSERT INTO meta(key, value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value = excluded.value").run(key, value)
        }
    }

    // MARK: - Maintenance & privacy

    /// Deletes detailed records older than `date` (history retention). Throws if nothing was committed.
    public func prune(before date: Date) throws {
        let b = TimeBucket.start(for: date)
        try write("the history clean-up") {
            try db.transaction {
                try db.prepare("DELETE FROM usage WHERE bucket < ?").run(b)
                try db.prepare("DELETE FROM app_usage WHERE bucket < ?").run(b)
                try db.prepare("DELETE FROM coverage WHERE bucket < ?").run(b)
                try db.prepare("DELETE FROM alert_log WHERE sent_at < ?").run(date)
            }
        }
    }

    /// Erases all history, profiles, plans and reports in one transaction on the store queue, and moves to a new
    /// data generation so batches collected earlier are refused by `record(_:expectedGeneration:)`.
    /// Returns the new generation. If it throws `.savedButCleanupIncomplete`, the data *was* deleted.
    @discardableResult
    public func deleteAllData() throws -> UInt64 {
        let newGeneration: UInt64 = try write("the deletion") {
            try db.transaction {
                for t in ["usage", "app_usage", "apps", "coverage", "networks", "plans", "reports", "alert_log", "checkpoints", "meta"] {
                    try db.execute("DELETE FROM \(t)")
                }
            }
            generation &+= 1
            return generation
        }
        // Shrink the file and empty the WAL so the deleted rows are gone from disk, not just unreachable.
        try queue.sync {
            do { try db.execute("VACUUM") } catch {
                throw UsageStoreError.savedButCleanupIncomplete(what: "Your data was deleted.", detail: "VACUUM: \(error)")
            }
        }
        try clearOldPageCopies(after: "Your data was deleted.")
        return newGeneration
    }

    /// Size of the database and its `-wal` / `-shm` files. Files that don't exist count as zero.
    public func databaseSizeBytes() throws -> UInt64 {
        guard let url else { return 0 }
        let paths = [url.path, url.path + "-wal", url.path + "-shm"]
        do {
            return try paths.reduce(UInt64(0)) { sum, p in
                guard FileManager.default.fileExists(atPath: p) else { return sum }
                return sum + (try StoreFileSystem.standard.fileSize(p))
            }
        } catch {
            throw UsageStoreError.readFailed(what: "the database size", detail: "\(error)")
        }
    }

    /// Full history export (CSV) — one row per 15-minute bucket and network.
    public func exportUsageCSV() throws -> String {
        try read("your usage history") {
            var lines = ["bucket_start_utc,network_id,network_name,downloaded_bytes,uploaded_bytes,approximate_bytes"]
            let iso = ISO8601DateFormatter()
            try db.prepare("""
                SELECT u.bucket, u.network_id, COALESCE(n.custom_name, n.name, ''), u.rx, u.tx, u.approx
                FROM usage u LEFT JOIN networks n ON n.id = u.network_id ORDER BY u.bucket
                """).query {
                    let id = $0.string(1)
                    let name = NetworkProfile.isForgotten(id) && $0.string(2).isEmpty ? NetworkProfile.forgottenName : $0.string(2)
                    lines.append([iso.string(from: TimeBucket.date($0.int(0))), CSV.escape(id), CSV.escape(name),
                                  String($0.uint(3)), String($0.uint(4)), String($0.uint(5))].joined(separator: ","))
                }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    public func exportAppUsageCSV() throws -> String {
        try read("your app history") {
            var lines = ["bucket_start_utc,app_id,app_name,downloaded_bytes,uploaded_bytes"]
            let iso = ISO8601DateFormatter()
            try db.prepare("""
                SELECT u.bucket, u.app_id, COALESCE(a.name, ''), u.rx, u.tx FROM app_usage u
                LEFT JOIN apps a ON a.app_id = u.app_id ORDER BY u.bucket
                """).query {
                    lines.append([iso.string(from: TimeBucket.date($0.int(0))), CSV.escape($0.string(1)), CSV.escape($0.string(2)),
                                  String($0.uint(3)), String($0.uint(4))].joined(separator: ","))
                }
            return lines.joined(separator: "\n") + "\n"
        }
    }
}

public enum CSV {
    public static func escape(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        // Neutralise spreadsheet formula injection.
        if let f = s.first, "=+-@".contains(f) { return "'" + s }
        return s
    }
}
