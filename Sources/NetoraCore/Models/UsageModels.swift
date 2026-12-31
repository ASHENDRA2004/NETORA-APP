import Foundation

/// Kind of network a profile represents.
public enum NetworkKind: String, Codable, CaseIterable, Sendable {
    case wifi, ethernet, hotspot, other, unattributed

    public var symbol: String {
        switch self {
        case .wifi: return "wifi"
        case .ethernet: return "cable.connector.horizontal"
        case .hotspot: return "personalhotspot"
        case .other: return "network"
        case .unattributed: return "questionmark.circle"
        }
    }
}

/// A network NETORA has seen. `id` is derived from evidence the OS gives us
/// (Wi‑Fi SSID, or the wired interface), never guessed.
public struct NetworkProfile: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var customName: String?
    public var kind: NetworkKind
    public var firstSeen: Date
    public var lastSeen: Date

    public init(id: String, name: String, customName: String? = nil, kind: NetworkKind, firstSeen: Date, lastSeen: Date) {
        self.id = id
        self.name = name
        self.customName = customName
        self.kind = kind
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
    }

    public var displayName: String { customName?.isEmpty == false ? customName! : name }

    public static let unattributedID = "unattributed"

    /// Wi‑Fi whose name macOS did not reveal. Its own namespace (no `wifi:` prefix), so it can never equal the ID of a
    /// real network, whatever that network is called.
    public static let hiddenWiFiID = "wifi-hidden"

    /// History recorded before schema version 2 under `wifi:unknown`, which then meant *either* hidden Wi‑Fi *or* a
    /// network really named “unknown”. The two cannot be told apart afterwards, so they keep this separate ID.
    public static let legacyUnknownWiFiID = "wifi-legacy:unknown"
    public static let legacyUnknownWiFiName = "Hidden Wi‑Fi or a network named “unknown” (recorded by an earlier version of NETORA)"
    /// The ambiguous ID written by schema version 1. Only the migration uses it.
    static let version1AmbiguousWiFiID = "wifi:unknown"

    /// Prefix of IDs that replaced a network's real ID after "Forget network name".
    public static let forgottenIDPrefix = "forgotten:"
    public static let forgottenName = "Forgotten network"
    public static func isForgotten(_ id: String) -> Bool { id.hasPrefix(forgottenIDPrefix) }
    /// A new anonymous ID for a network whose name is being forgotten.
    public static func newForgottenID() -> String { forgottenIDPrefix + UUID().uuidString }

    /// A readable name for a network ID that has history but no profile (its profile was removed):
    /// the part after `wifi:`, `hotspot:` or `ethernet:`, or a fixed label for hidden, legacy and forgotten networks.
    public static func nameForRemovedNetwork(id: String) -> String {
        if id == hiddenWiFiID { return "Hidden Wi‑Fi" }
        if id == legacyUnknownWiFiID { return legacyUnknownWiFiName }
        if isForgotten(id) { return forgottenName }
        if id == unattributedID { return "Unattributed (gaps / sleep)" }
        guard let colon = id.firstIndex(of: ":") else { return id }
        let rest = id[id.index(after: colon)...]
        return rest.isEmpty ? id : String(rest)
    }

    /// ID for a named Wi‑Fi network (`wifi:<SSID>`), or `hiddenWiFiID` when there is no name.
    public static func wifiID(ssid: String?) -> String {
        guard let ssid, !ssid.isEmpty else { return hiddenWiFiID }
        return "wifi:" + ssid
    }
}

/// Aggregate row stored per 15-minute bucket.
public struct UsageBucket: Equatable, Sendable {
    public var bucket: Int64
    public var networkID: String
    public var rxBytes: UInt64
    public var txBytes: UInt64
    /// Bytes in this row whose timing / network is approximate (resumed after a gap).
    public var approximateBytes: UInt64

    public init(bucket: Int64, networkID: String, rxBytes: UInt64, txBytes: UInt64, approximateBytes: UInt64 = 0) {
        self.bucket = bucket
        self.networkID = networkID
        self.rxBytes = rxBytes
        self.txBytes = txBytes
        self.approximateBytes = approximateBytes
    }

    public var total: UInt64 { rxBytes + txBytes }
}

public struct AppBucket: Equatable, Sendable {
    public var bucket: Int64
    public var app: AppIdentity
    public var rxBytes: UInt64
    public var txBytes: UInt64

    public init(bucket: Int64, app: AppIdentity, rxBytes: UInt64, txBytes: UInt64) {
        self.bucket = bucket
        self.app = app
        self.rxBytes = rxBytes
        self.txBytes = txBytes
    }
}

public struct Totals: Codable, Equatable, Sendable {
    public var rxBytes: UInt64 = 0
    public var txBytes: UInt64 = 0
    public var approximateBytes: UInt64 = 0

    public init(rxBytes: UInt64 = 0, txBytes: UInt64 = 0, approximateBytes: UInt64 = 0) {
        self.rxBytes = rxBytes
        self.txBytes = txBytes
        self.approximateBytes = approximateBytes
    }

    public var total: UInt64 { rxBytes + txBytes }

    public static func + (a: Totals, b: Totals) -> Totals {
        Totals(rxBytes: a.rxBytes + b.rxBytes, txBytes: a.txBytes + b.txBytes, approximateBytes: a.approximateBytes + b.approximateBytes)
    }
}

public struct DayUsage: Identifiable, Codable, Equatable, Sendable {
    public var day: Date
    public var rxBytes: UInt64
    public var txBytes: UInt64
    /// Seconds of this day during which NETORA was actively sampling.
    public var monitoredSeconds: Int

    public init(day: Date, rxBytes: UInt64, txBytes: UInt64, monitoredSeconds: Int) {
        self.day = day
        self.rxBytes = rxBytes
        self.txBytes = txBytes
        self.monitoredSeconds = monitoredSeconds
    }

    public var id: Date { day }
    public var total: UInt64 { rxBytes + txBytes }
}

public struct AppUsage: Identifiable, Codable, Equatable, Sendable {
    public var app: AppIdentity
    public var rxBytes: UInt64
    public var txBytes: UInt64

    public init(app: AppIdentity, rxBytes: UInt64, txBytes: UInt64) {
        self.app = app
        self.rxBytes = rxBytes
        self.txBytes = txBytes
    }

    public var id: String { app.id }
    public var total: UInt64 { rxBytes + txBytes }
}

public struct NetworkUsage: Identifiable, Codable, Equatable, Sendable {
    public var networkID: String
    public var name: String
    public var kind: NetworkKind
    public var rxBytes: UInt64
    public var txBytes: UInt64

    public init(networkID: String, name: String, kind: NetworkKind, rxBytes: UInt64, txBytes: UInt64) {
        self.networkID = networkID
        self.name = name
        self.kind = kind
        self.rxBytes = rxBytes
        self.txBytes = txBytes
    }

    public var id: String { networkID }
    public var total: UInt64 { rxBytes + txBytes }
}

/// 7×24 matrix of usage by weekday and hour.
public struct HeatmapCell: Identifiable, Codable, Equatable, Sendable {
    /// 0 = first weekday of the calendar (Monday by default).
    public var weekdayIndex: Int
    public var hour: Int
    public var bytes: UInt64
    public var id: Int { weekdayIndex * 24 + hour }
}
