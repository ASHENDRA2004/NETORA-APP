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

/// The single owner of NETORA's SQLite database. All access is serialised on a private queue,
/// so it is safe to call from any thread / task (never call it from the main thread in hot paths).
public final class UsageStore: @unchecked Sendable {
    public static let schemaVersion = 1
    private let db: SQLiteDatabase
    private let queue = DispatchQueue(label: "app.netora.store", qos: .utility)
    public let url: URL?

    public init(url: URL?) throws {
        self.url = url
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let path = url?.path ?? ":memory:"
        var opened = try SQLiteDatabase(path: path)
        if url != nil, !opened.integrityOK() {
            // Corrupt database: keep the damaged file for inspection and start fresh rather than crash.
            let backup = path + ".corrupt-\(Int(Date().timeIntervalSince1970))"
            try? FileManager.default.moveItem(atPath: path, toPath: backup)
            try? FileManager.default.removeItem(atPath: path + "-wal")
            try? FileManager.default.removeItem(atPath: path + "-shm")
            opened = try SQLiteDatabase(path: path)
        }
        db = opened
        try migrate()
    }

    /// Returns cached pages to the system. Call when the UI closes and the app goes back to idling in the menu bar.
    public func releaseMemory() {
        queue.async { [db] in db.releaseMemory() }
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
            if db.userVersion < 1 {
                try db.transaction { try db.execute(Self.schemaSQL) }
                try db.setUserVersion(Self.schemaVersion)
            }
        }
    }

    // MARK: - Writing

    public func record(_ batch: UsageBatch) throws {
        guard !batch.isEmpty else { return }
        try queue.sync {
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

    public func loadCheckpoints() -> [CounterCheckpoint] {
        queue.sync {
            (try? db.prepare("SELECT name, idx, rx, tx, boot_time, saved_at FROM checkpoints").map {
                CounterCheckpoint(name: $0.string(0), index: UInt32($0.int(1)), rxBytes: $0.uint(2), txBytes: $0.uint(3),
                                  bootTime: $0.int(4), savedAt: $0.date(5))
            }) ?? []
        }
    }

    // MARK: - Reading usage

    private func networkFilter(_ ids: [String]?) -> (String, [SQLBindable]) {
        guard let ids, !ids.isEmpty else { return ("", []) }
        return (" AND network_id IN (" + ids.map { _ in "?" }.joined(separator: ",") + ")", ids)
    }

    public func totals(in interval: DateInterval, networkIDs: [String]? = nil) -> Totals {
        let (clause, params) = networkFilter(networkIDs)
        return queue.sync {
            let sql = "SELECT COALESCE(SUM(rx),0), COALESCE(SUM(tx),0), COALESCE(SUM(approx),0) FROM usage WHERE bucket >= ? AND bucket < ?" + clause
            let values: [SQLBindable] = [TimeBucket.start(for: interval.start), Int64(ceil(interval.end.timeIntervalSince1970))] + params
            return (try? db.prepare(sql).first(values) { Totals(rxBytes: $0.uint(0), txBytes: $0.uint(1), approximateBytes: $0.uint(2)) }) ?? Totals()
        } ?? Totals()
    }

    public func bucketRows(in interval: DateInterval, networkIDs: [String]? = nil) -> [Aggregator.Row] {
        let (clause, params) = networkFilter(networkIDs)
        return queue.sync {
            let sql = "SELECT bucket, SUM(rx), SUM(tx) FROM usage WHERE bucket >= ? AND bucket < ?" + clause + " GROUP BY bucket ORDER BY bucket"
            let values: [SQLBindable] = [TimeBucket.start(for: interval.start), Int64(ceil(interval.end.timeIntervalSince1970))] + params
            return (try? db.prepare(sql).map(values) { Aggregator.Row(bucket: $0.int(0), rx: $0.uint(1), tx: $0.uint(2)) }) ?? []
        }
    }

    public func coverage(in interval: DateInterval) -> [Int64: Int] {
        queue.sync {
            var out: [Int64: Int] = [:]
            try? db.prepare("SELECT bucket, seconds FROM coverage WHERE bucket >= ? AND bucket < ?")
                .query([TimeBucket.start(for: interval.start), Int64(ceil(interval.end.timeIntervalSince1970))]) {
                    out[$0.int(0)] = Int($0.int(1))
                }
            return out
        }
    }

    public func daily(in interval: DateInterval, calendar: Calendar, networkIDs: [String]? = nil) -> [DayUsage] {
        Aggregator.daily(rows: bucketRows(in: interval, networkIDs: networkIDs),
                         coverage: coverage(in: interval), interval: interval, calendar: calendar)
    }

    public func appTotals(in interval: DateInterval, limit: Int? = nil) -> [AppUsage] {
        queue.sync {
            var sql = """
                SELECT u.app_id, COALESCE(a.name, u.app_id), a.bundle_path, COALESCE(a.is_system, 0), SUM(u.rx), SUM(u.tx)
                FROM app_usage u LEFT JOIN apps a ON a.app_id = u.app_id
                WHERE u.bucket >= ? AND u.bucket < ?
                GROUP BY u.app_id ORDER BY SUM(u.rx) + SUM(u.tx) DESC
                """
            if let limit { sql += " LIMIT \(limit)" }
            return (try? db.prepare(sql).map([TimeBucket.start(for: interval.start), Int64(ceil(interval.end.timeIntervalSince1970))]) {
                AppUsage(app: AppIdentity(id: $0.string(0), displayName: $0.string(1), bundlePath: $0.optString(2), isSystem: $0.int(3) != 0)
                            .withFriendlyName(),
                         rxBytes: $0.uint(4), txBytes: $0.uint(5))
            }) ?? []
        }
    }

    public func appRows(appID: String, in interval: DateInterval) -> [Aggregator.Row] {
        queue.sync {
            (try? db.prepare("SELECT bucket, rx, tx FROM app_usage WHERE app_id = ? AND bucket >= ? AND bucket < ? ORDER BY bucket")
                .map([appID, TimeBucket.start(for: interval.start), Int64(ceil(interval.end.timeIntervalSince1970))]) {
                    Aggregator.Row(bucket: $0.int(0), rx: $0.uint(1), tx: $0.uint(2))
                }) ?? []
        }
    }

    public func networkTotals(in interval: DateInterval) -> [NetworkUsage] {
        queue.sync {
            (try? db.prepare("""
                SELECT u.network_id, COALESCE(n.custom_name, n.name, u.network_id), COALESCE(n.kind, 'unattributed'), SUM(u.rx), SUM(u.tx)
                FROM usage u LEFT JOIN networks n ON n.id = u.network_id
                WHERE u.bucket >= ? AND u.bucket < ?
                GROUP BY u.network_id ORDER BY SUM(u.rx) + SUM(u.tx) DESC
                """).map([TimeBucket.start(for: interval.start), Int64(ceil(interval.end.timeIntervalSince1970))]) {
                    let id = $0.string(0)
                    let name = id == NetworkProfile.unattributedID ? "Unattributed (gaps / sleep)" : $0.string(1)
                    return NetworkUsage(networkID: id, name: name, kind: NetworkKind(rawValue: $0.string(2)) ?? .other,
                                        rxBytes: $0.uint(3), txBytes: $0.uint(4))
                }) ?? []
        }
    }

    public func earliestRecord() -> Date? {
        queue.sync {
            let v: Int64?? = try? db.prepare("SELECT MIN(bucket) FROM usage").first { $0.isNull(0) ? nil : $0.int(0) }
            guard let b = (v ?? nil) ?? nil else { return nil }
            return TimeBucket.date(b)
        }
    }

    // MARK: - Networks

    public func networks() -> [NetworkProfile] {
        queue.sync {
            (try? db.prepare("SELECT id, name, custom_name, kind, first_seen, last_seen FROM networks ORDER BY last_seen DESC").map {
                NetworkProfile(id: $0.string(0), name: $0.string(1), customName: $0.optString(2),
                               kind: NetworkKind(rawValue: $0.string(3)) ?? .other, firstSeen: $0.date(4), lastSeen: $0.date(5))
            }) ?? []
        }
    }

    public func renameNetwork(id: String, to name: String?) throws {
        try queue.sync {
            let value = name?.trimmingCharacters(in: .whitespaces)
            try db.prepare("UPDATE networks SET custom_name = ? WHERE id = ?").run(value?.isEmpty == true ? nil : value, id)
        }
    }

    /// Removes the profile only; its historical usage remains in totals.
    public func deleteNetworkProfile(id: String) throws {
        try queue.sync { try db.prepare("DELETE FROM networks WHERE id = ?").run(id) }
    }

    // MARK: - Plans

    public func plans() -> [DataPlan] {
        queue.sync {
            (try? db.prepare("SELECT json FROM plans ORDER BY sort, rowid").map {
                try JSONDecoder().decode(DataPlan.self, from: Data($0.string(0).utf8))
            }) ?? []
        }
    }

    public func savePlan(_ plan: DataPlan, sort: Int = 0) throws {
        let json = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
        try queue.sync {
            try db.prepare("INSERT INTO plans(id, sort, json) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET json = excluded.json, sort = excluded.sort")
                .run(plan.id.uuidString, sort, json)
        }
    }

    public func deletePlan(id: UUID) throws {
        try queue.sync { try db.prepare("DELETE FROM plans WHERE id = ?").run(id.uuidString) }
    }

    // MARK: - Reports

    public func saveReport(_ r: StoredReport) throws {
        try queue.sync {
            try db.prepare("""
                INSERT INTO reports(id, kind, period_start, period_end, generated_at, json) VALUES(?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET generated_at = excluded.generated_at, json = excluded.json
                """).run(r.id, r.kind, r.periodStart, r.periodEnd, r.generatedAt, String(decoding: r.json, as: UTF8.self))
        }
    }

    public func reports(kind: String? = nil) -> [StoredReport] {
        queue.sync {
            let sql = "SELECT id, kind, period_start, period_end, generated_at, json FROM reports"
                + (kind == nil ? "" : " WHERE kind = ?") + " ORDER BY period_start DESC"
            let params: [SQLBindable] = kind.map { [$0] } ?? []
            return (try? db.prepare(sql).map(params) {
                StoredReport(id: $0.string(0), kind: $0.string(1), periodStart: $0.date(2), periodEnd: $0.date(3),
                             generatedAt: $0.date(4), json: Data($0.string(5).utf8))
            }) ?? []
        }
    }

    public func hasReport(id: String) -> Bool {
        queue.sync { ((try? db.prepare("SELECT 1 FROM reports WHERE id = ?").first([id]) { _ in true }) ?? nil) ?? false }
    }

    // MARK: - Alerts & meta

    public func alertWasSent(_ key: String) -> Bool {
        queue.sync { ((try? db.prepare("SELECT 1 FROM alert_log WHERE key = ?").first([key]) { _ in true }) ?? nil) ?? false }
    }

    public func lastAlert(_ key: String) -> Date? {
        queue.sync { ((try? db.prepare("SELECT sent_at FROM alert_log WHERE key = ?").first([key]) { $0.date(0) }) ?? nil) }
    }

    public func markAlertSent(_ key: String, at date: Date = Date()) {
        queue.sync {
            try? db.prepare("INSERT INTO alert_log(key, sent_at) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET sent_at = excluded.sent_at")
                .run(key, date)
        }
    }

    public func meta(_ key: String) -> String? {
        queue.sync { ((try? db.prepare("SELECT value FROM meta WHERE key = ?").first([key]) { $0.string(0) }) ?? nil) }
    }

    public func setMeta(_ key: String, _ value: String) {
        queue.sync {
            try? db.prepare("INSERT INTO meta(key, value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value = excluded.value").run(key, value)
        }
    }

    // MARK: - Maintenance & privacy

    /// Deletes detailed records older than `date` (history retention).
    public func prune(before date: Date) throws {
        let b = TimeBucket.start(for: date)
        try queue.sync {
            try db.transaction {
                try db.prepare("DELETE FROM usage WHERE bucket < ?").run(b)
                try db.prepare("DELETE FROM app_usage WHERE bucket < ?").run(b)
                try db.prepare("DELETE FROM coverage WHERE bucket < ?").run(b)
                try db.prepare("DELETE FROM alert_log WHERE sent_at < ?").run(date)
            }
        }
    }

    /// Erases all history, profiles, plans and reports.
    public func deleteAllData() throws {
        try queue.sync {
            try db.transaction {
                for t in ["usage", "app_usage", "apps", "coverage", "networks", "plans", "reports", "alert_log", "checkpoints", "meta"] {
                    try db.execute("DELETE FROM \(t)")
                }
            }
            try? db.execute("VACUUM")
        }
    }

    public func databaseSizeBytes() -> UInt64 {
        guard let url else { return 0 }
        let paths = [url.path, url.path + "-wal", url.path + "-shm"]
        return paths.reduce(0) { sum, p in
            sum + ((try? FileManager.default.attributesOfItem(atPath: p)[.size] as? NSNumber)?.uint64Value ?? 0)
        }
    }

    /// Full history export (CSV) — one row per 15-minute bucket and network.
    public func exportUsageCSV() -> String {
        queue.sync {
            var lines = ["bucket_start_utc,network_id,network_name,downloaded_bytes,uploaded_bytes,approximate_bytes"]
            let iso = ISO8601DateFormatter()
            try? db.prepare("""
                SELECT u.bucket, u.network_id, COALESCE(n.custom_name, n.name, ''), u.rx, u.tx, u.approx
                FROM usage u LEFT JOIN networks n ON n.id = u.network_id ORDER BY u.bucket
                """).query {
                    lines.append([iso.string(from: TimeBucket.date($0.int(0))), CSV.escape($0.string(1)), CSV.escape($0.string(2)),
                                  String($0.uint(3)), String($0.uint(4)), String($0.uint(5))].joined(separator: ","))
                }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    public func exportAppUsageCSV() -> String {
        queue.sync {
            var lines = ["bucket_start_utc,app_id,app_name,downloaded_bytes,uploaded_bytes"]
            let iso = ISO8601DateFormatter()
            try? db.prepare("""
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
