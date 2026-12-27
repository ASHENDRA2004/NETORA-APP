import Foundation

/// One row of `nettop -P -L 1 -x -J bytes_in,bytes_out` output: cumulative bytes of a live process.
public struct ProcessCounter: Equatable, Sendable {
    public var name: String
    public var pid: Int32
    public var rxBytes: UInt64
    public var txBytes: UInt64

    public init(name: String, pid: Int32, rxBytes: UInt64, txBytes: UInt64) {
        self.name = name
        self.pid = pid
        self.rxBytes = rxBytes
        self.txBytes = txBytes
    }
}

/// Parses nettop CSV. Rows look like `Google Chrome H.1234,5120,880,` — the process name
/// (truncated by nettop, may contain dots and spaces) and the PID are joined by the *last* dot.
public enum NettopParser {
    public static func parse(_ output: String) -> [ProcessCounter] {
        var rows: [ProcessCounter] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix(",") || line.hasPrefix("time,") { continue }
            let fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 3 else { continue }
            let ident = fields[0]
            guard let dot = ident.lastIndex(of: "."),
                  let pid = Int32(ident[ident.index(after: dot)...]),
                  let rx = UInt64(fields[1].trimmingCharacters(in: .whitespaces)),
                  let tx = UInt64(fields[2].trimmingCharacters(in: .whitespaces)) else { continue }
            let name = String(ident[..<dot]).trimmingCharacters(in: .whitespaces)
            rows.append(ProcessCounter(name: name, pid: pid, rxBytes: rx, txBytes: tx))
        }
        return rows
    }
}

/// A process instance. PIDs are reused by the kernel, so identity = PID + start time.
public struct ProcessKey: Hashable, Sendable {
    public var pid: Int32
    public var startTime: UInt64
    public init(pid: Int32, startTime: UInt64) { self.pid = pid; self.startTime = startTime }
}

public struct ProcessDelta: Equatable, Sendable {
    public var pid: Int32
    public var name: String
    public var rxBytes: UInt64
    public var txBytes: UInt64
}

/// Layer 2 of NETORA's accounting: per-process attribution from cumulative nettop counters.
///
/// * A process already running when monitoring began is baselined (its earlier traffic is not claimed).
/// * A process that started after the previous sample contributes its full counter.
/// * A PID whose start time changed is a *different* process (PID reuse) and is treated as new.
/// * Traffic of a process that exits between two samples cannot be read and stays unattributed.
public final class ProcessAccountant {
    private var last: [ProcessKey: ProcessCounter] = [:]
    public private(set) var lastSampleTime: Date?
    private let monitoringStart: Date

    public init(monitoringStart: Date = Date()) {
        self.monitoringStart = monitoringStart
    }

    /// - Parameter startTimeOf: returns the process start time in seconds since 1970, or nil if unknown.
    public func ingest(_ rows: [ProcessCounter], at now: Date, startTimeOf: (Int32) -> UInt64?) -> [ProcessDelta] {
        let previousSample = lastSampleTime
        var next: [ProcessKey: ProcessCounter] = [:]
        var deltas: [ProcessDelta] = []

        for row in rows {
            let start = startTimeOf(row.pid) ?? 0
            let key = ProcessKey(pid: row.pid, startTime: start)
            next[key] = row
            var rx: UInt64 = 0
            var tx: UInt64 = 0
            if let old = last[key] {
                // Same process instance. Counters are cumulative; a decrease means nettop lost the flow
                // state — count nothing rather than guess.
                rx = row.rxBytes >= old.rxBytes ? row.rxBytes - old.rxBytes : 0
                tx = row.txBytes >= old.txBytes ? row.txBytes - old.txBytes : 0
            } else if let prev = previousSample, start > 0, TimeInterval(start) >= prev.timeIntervalSince1970.rounded(.down) {
                // Started since our previous sample: everything it did is new.
                rx = row.rxBytes
                tx = row.txBytes
            } else {
                // Baseline: process predates our observation window (or start time unknown).
                continue
            }
            if rx > 0 || tx > 0 {
                deltas.append(ProcessDelta(pid: row.pid, name: row.name, rxBytes: rx, txBytes: tx))
            }
        }
        last = next
        lastSampleTime = now
        _ = monitoringStart
        return deltas
    }

    /// Forget state (e.g. after sleep, when nettop's flow table may have been rebuilt).
    public func reset() {
        last.removeAll()
        lastSampleTime = nil
    }
}

/// Groups helper processes under their parent application using the executable path:
/// `/Applications/Google Chrome.app/Contents/Frameworks/…/Google Chrome Helper.app/Contents/MacOS/…`
/// belongs to the outermost bundle, `Google Chrome.app`.
public struct AppIdentity: Hashable, Codable, Sendable {
    public var id: String
    public var displayName: String
    public var bundlePath: String?
    public var isSystem: Bool

    public init(id: String, displayName: String, bundlePath: String?, isSystem: Bool) {
        self.id = id
        self.displayName = displayName
        self.bundlePath = bundlePath
        self.isSystem = isSystem
    }

    public static func resolve(executablePath: String?, processName: String) -> AppIdentity {
        if let path = executablePath, !path.isEmpty {
            let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            if let appIndex = components.firstIndex(where: { $0.hasSuffix(".app") }) {
                let bundle = "/" + components[...appIndex].joined(separator: "/")
                let name = String(components[appIndex].dropLast(4))
                let system = bundle.hasPrefix("/System/")
                return AppIdentity(id: "app:" + bundle, displayName: name, bundlePath: bundle, isSystem: system)
            }
            let system = path.hasPrefix("/System/") || path.hasPrefix("/usr/") || path.hasPrefix("/sbin/") || path.hasPrefix("/bin/")
                || path.hasPrefix("/Library/Apple/")
            let exe = components.last ?? processName
            return AppIdentity(id: "proc:" + path, displayName: exe, bundlePath: nil, isSystem: system).withFriendlyName()
        }
        // Path unavailable (process already exited or not readable): fall back to the nettop name.
        return AppIdentity(id: "name:" + processName, displayName: processName, bundlePath: nil, isSystem: false).withFriendlyName()
    }

    /// Pseudo-application for traffic measured on interfaces but not attributable to a process.
    public static let unattributed = AppIdentity(id: "unattributed", displayName: "Unattributed traffic", bundlePath: nil, isSystem: true)
}
