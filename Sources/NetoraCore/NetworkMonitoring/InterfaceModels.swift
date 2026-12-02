import Foundation

/// How NETORA treats an interface when summing traffic.
public enum InterfaceRole: String, Codable, Sendable {
    /// Physical link carrying real traffic (Wi‑Fi, Ethernet, USB/Bluetooth tethering). Counted.
    case physical
    /// VPN / tunnel (utun, ipsec, ppp). Its bytes are already carried by a physical
    /// interface in encrypted form, so it is tracked for display only — never added to totals.
    case tunnel
    /// Loopback (127.0.0.1). Never counted.
    case loopback
    /// Apple peer-to-peer links (AWDL / AirDrop, LLW). Local-only; not counted.
    case peerToPeer
    /// Bridges, virtual machine and other virtual interfaces. Not counted (would double count).
    case virtual

    public var isCounted: Bool { self == .physical }
}

public enum InterfaceClassifier {
    public static func role(forBSDName name: String) -> InterfaceRole {
        let lower = name.lowercased()
        func has(_ p: String) -> Bool { lower.hasPrefix(p) }
        if has("lo") { return .loopback }
        if has("utun") || has("ipsec") || has("ppp") || has("tun") || has("tap") || has("gif") || has("stf") {
            return .tunnel
        }
        if has("awdl") || has("llw") { return .peerToPeer }
        if has("en") || has("bnep") || has("pdp_ip") { return .physical }
        // bridge*, anpi*, ap*, vmenet*, feth*, XHC*, etc.
        return .virtual
    }
}

/// One reading of an interface's OS counters.
public struct InterfaceSnapshot: Equatable, Sendable {
    public var name: String
    public var index: UInt32
    public var rxBytes: UInt64
    public var txBytes: UInt64
    public var isUp: Bool
    public var width: CounterWidth

    public init(name: String, index: UInt32, rxBytes: UInt64, txBytes: UInt64, isUp: Bool = true, width: CounterWidth = .bits64) {
        self.name = name
        self.index = index
        self.rxBytes = rxBytes
        self.txBytes = txBytes
        self.isUp = isUp
        self.width = width
    }

    public var role: InterfaceRole { InterfaceClassifier.role(forBSDName: name) }
}

extension CounterWidth: Equatable {}

/// Persisted counter state used to resume accounting after the app restarts within the same boot.
public struct CounterCheckpoint: Codable, Equatable, Sendable {
    public var name: String
    public var index: UInt32
    public var rxBytes: UInt64
    public var txBytes: UInt64
    public var bootTime: Int64
    public var savedAt: Date

    public init(name: String, index: UInt32, rxBytes: UInt64, txBytes: UInt64, bootTime: Int64, savedAt: Date) {
        self.name = name
        self.index = index
        self.rxBytes = rxBytes
        self.txBytes = txBytes
        self.bootTime = bootTime
        self.savedAt = savedAt
    }
}
