import Foundation
import Network
import CoreWLAN
import CoreLocation
import SystemConfiguration
import NetoraCore

/// What NETORA currently knows about connectivity. All fields come from OS APIs; nothing is inferred.
struct ConnectivityState: Equatable {
    var isConnected = false
    var primaryInterface: String?
    var primaryKind: NetworkKind = .other
    var isExpensive = false
    var isConstrained = false
    var wifiInterface: String?
    var wifiPoweredOn = false
    var wifiAssociated = false
    var ssid: String?
    var vpnActive = false
    var activeInterfaces: [String] = []
    var interfaceDisplayNames: [String: String] = [:]
    var locationAuthorized = false

    var primaryNetworkName: String {
        guard isConnected else { return "Offline" }
        if primaryKind == .wifi || primaryKind == .hotspot {
            return ssid ?? (locationAuthorized ? "Wi‑Fi" : "Wi‑Fi (name hidden)")
        }
        if let i = primaryInterface { return interfaceDisplayNames[i] ?? i }
        return "Connected"
    }
}

/// Tracks connectivity with NWPathMonitor + CoreWLAN, and maps interfaces to network profiles.
///
/// SSID access: since macOS 14 (Sonoma), `CWInterface.ssid()` returns nil unless the app has
/// Location Services permission. NETORA asks for it only to read the Wi‑Fi name; it never reads
/// or stores your location. Without permission, Wi‑Fi traffic is recorded under "Wi‑Fi (name hidden)".
final class NetworkInfoService: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _state = ConnectivityState()
    private let pathMonitor = NWPathMonitor()
    private let pathQueue = DispatchQueue(label: "app.netora.path")
    private var locationManager: CLLocationManager?
    var onChange: ((ConnectivityState) -> Void)?

    var state: ConnectivityState {
        lock.lock(); defer { lock.unlock() }
        return _state
    }

    func start() {
        pathMonitor.pathUpdateHandler = { [weak self] path in self?.handle(path) }
        pathMonitor.start(queue: pathQueue)
        DispatchQueue.main.async {
            let manager = CLLocationManager()
            manager.delegate = self
            self.locationManager = manager
            self.updateLocationAuth(manager.authorizationStatus)
        }
        refreshWiFi()
    }

    /// Prompts for Location permission (only used to read the Wi‑Fi network name).
    func requestSSIDAccess() {
        DispatchQueue.main.async {
            guard let m = self.locationManager else { return }
            if m.authorizationStatus == .notDetermined {
                m.requestWhenInUseAuthorization()
            }
            m.startUpdatingLocation() // required on some macOS versions to trigger the prompt
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { m.stopUpdatingLocation() }
        }
    }

    var locationAuthorizationStatus: CLAuthorizationStatus { locationManager?.authorizationStatus ?? .notDetermined }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        updateLocationAuth(manager.authorizationStatus)
    }

    private func updateLocationAuth(_ status: CLAuthorizationStatus) {
        let ok = status == .authorizedAlways || status == .authorized
        mutate { $0.locationAuthorized = ok }
        refreshWiFi()
    }

    private func handle(_ path: NWPath) {
        let interfaces = path.availableInterfaces
        mutate { s in
            s.isConnected = path.status == .satisfied
            s.isExpensive = path.isExpensive
            s.isConstrained = path.isConstrained
            s.primaryInterface = interfaces.first?.name
            s.activeInterfaces = interfaces.map(\.name)
            // A tunnel interface in the path's usable interfaces means traffic is being routed through a VPN.
            s.vpnActive = interfaces.contains { InterfaceClassifier.role(forBSDName: $0.name) == .tunnel }
            if let first = interfaces.first {
                switch first.type {
                case .wifi: s.primaryKind = path.isExpensive ? .hotspot : .wifi
                case .wiredEthernet: s.primaryKind = .ethernet
                case .cellular: s.primaryKind = .hotspot
                default: s.primaryKind = .other
                }
            }
        }
        refreshDisplayNames()
        refreshWiFi()
    }

    private func refreshDisplayNames() {
        var names: [String: String] = [:]
        if let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for i in all {
                if let bsd = SCNetworkInterfaceGetBSDName(i) as String?,
                   let display = SCNetworkInterfaceGetLocalizedDisplayName(i) as String? {
                    names[bsd] = display
                }
            }
        }
        mutate { $0.interfaceDisplayNames = names }
    }

    /// Cheap; called each monitoring tick so SSID changes are detected promptly.
    func refreshWiFi() {
        let client = CWWiFiClient.shared()
        let iface = client.interface()
        let ssid = iface?.ssid()
        let powered = iface?.powerOn() ?? false
        let associated = powered && (iface?.wlanChannel() != nil || ssid != nil)
        mutate { s in
            s.wifiInterface = iface?.interfaceName
            s.wifiPoweredOn = powered
            s.wifiAssociated = associated
            s.ssid = ssid
        }
    }

    private func mutate(_ body: (inout ConnectivityState) -> Void) {
        lock.lock()
        let old = _state
        body(&_state)
        let new = _state
        lock.unlock()
        if old != new { onChange?(new) }
    }

    /// The network an interface is on *right now*, or nil when there is not enough evidence.
    func profile(forInterface bsd: String, at date: Date) -> NetworkProfile? {
        let s = state
        if bsd == s.wifiInterface {
            guard s.wifiAssociated else { return nil }
            let kind: NetworkKind = (s.isExpensive && s.primaryInterface == bsd) ? .hotspot : .wifi
            if let ssid = s.ssid, !ssid.isEmpty {
                return NetworkProfile(id: NetworkProfile.wifiID(ssid: ssid), name: ssid, kind: kind, firstSeen: date, lastSeen: date)
            }
            return NetworkProfile(id: NetworkProfile.unknownWiFiID, name: "Wi‑Fi (name hidden)", kind: kind, firstSeen: date, lastSeen: date)
        }
        let display = s.interfaceDisplayNames[bsd] ?? bsd
        let lower = display.lowercased()
        if lower.contains("iphone") || lower.contains("ipad") || lower.contains("bluetooth pan") {
            return NetworkProfile(id: "hotspot:\(display)", name: display, kind: .hotspot, firstSeen: date, lastSeen: date)
        }
        if lower.contains("thunderbolt bridge") { return nil }
        return NetworkProfile(id: "ethernet:\(bsd)", name: "\(display) (\(bsd))", kind: .ethernet, firstSeen: date, lastSeen: date)
    }
}
