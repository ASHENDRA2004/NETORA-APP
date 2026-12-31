import AppKit
import NetoraCore

struct LiveAppActivity: Identifiable, Equatable {
    var app: AppIdentity
    var downloadRate: Double
    var uploadRate: Double
    var sessionRx: UInt64
    var sessionTx: UInt64
    var id: String { app.id }
}

struct InterfaceStatus: Identifiable, Equatable {
    var name: String
    var displayName: String
    var role: InterfaceRole
    var isUp: Bool
    var downloadRate: Double
    var uploadRate: Double
    var id: String { name }
}

struct MonitorUpdate {
    var sample: LiveSample?
    var session: Totals
    var interfaces: [InterfaceStatus]
    var apps: [LiveAppActivity]?
    var flushed: Bool
}

/// Owns the sampling loop. Runs entirely on a private utility queue with a coalescing timer
/// (leeway lets macOS batch wake-ups for energy efficiency). Never touches the main thread except
/// to publish a compact update.
final class MonitorService: @unchecked Sendable {
    let store: UsageStore
    let network: NetworkInfoService
    private let queue = DispatchQueue(label: "app.netora.monitor", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let engine = UsageEngine()
    private let processes = ProcessAccountant()
    private let resolver = ProcessResolver()
    private let bootTime = InterfaceReader.bootTime()
    private var lastFlush = Date()
    private var lastAppSample = Date.distantPast
    private var lastNetworkIDs: [String: String] = [:]
    private var appSession: [String: (app: AppIdentity, rx: UInt64, tx: UInt64)] = [:]
    private var lastLiveApps: [LiveAppActivity] = []
    private var bgTracker = SustainedRateTracker()

    var interval: TimeInterval = 2 { didSet { queue.async { self.reschedule() } } }
    var perAppEnabled = true
    var flushInterval: TimeInterval = 30
    var alertPrefs = AlertPreferences()
    var onUpdate: ((MonitorUpdate) -> Void)?
    var onBackgroundAlert: ((AlertCandidate) -> Void)?
    private(set) var sessionStart = Date()
    private let frontLock = NSLock()
    private var _frontmost: String?
    /// Updated from the main thread on app activation; read on the monitor queue (never blocks on main).
    var frontmostBundlePath: String? {
        get { frontLock.lock(); defer { frontLock.unlock() }; return _frontmost }
        set { frontLock.lock(); _frontmost = newValue; frontLock.unlock() }
    }

    init(store: UsageStore, network: NetworkInfoService) {
        self.store = store
        self.network = network
    }

    func start() {
        queue.async {
            let checkpoints: [CounterCheckpoint]
            do {
                checkpoints = try self.store.loadCheckpoints()
            } catch {
                // Without the saved counters, traffic since the last save can't be measured, so it is not claimed.
                StoreLog.failed("Loading the saved traffic counters", error)
                checkpoints = []
            }
            let resumed = self.engine.resume(from: checkpoints, bootTime: self.bootTime)
            if !resumed {
                // First run of this boot: baseline now. Anything before cannot be measured, and is not claimed.
                _ = self.engine.ingest(InterfaceReader.read(), at: Date()) { _ in nil }
            }
            self.reschedule()
            self.tick()
        }
    }

    private func reschedule() {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        let leeway = DispatchTimeInterval.milliseconds(Int(interval * 100))
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: leeway)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
        engine.accountant.gapThreshold = max(30, interval * 5)
    }

    // MARK: - Lifecycle events

    func willSleep() {
        queue.sync {
            self.tick()
            self.flush()
        }
    }

    func didWake() {
        queue.async {
            self.engine.accountant.markDiscontinuity()
            self.processes.reset()
            self.tick()
        }
    }

    func networkChanged() {
        // Sample immediately so traffic before the switch stays with the previous network.
        queue.async { self.tick() }
    }

    func flushNow() { queue.sync { self.flush() } }

    // MARK: - Sampling

    private func tick() {
        let now = Date()
        network.refreshWiFi()
        let snaps = InterfaceReader.read()

        let sample = engine.ingest(snaps, at: now) { [self] bsd in
            let profile = network.profile(forInterface: bsd, at: now)
            let newID = profile?.id ?? ""
            defer { lastNetworkIDs[bsd] = newID }
            // If the interface changed network during this interval we cannot tell which network
            // carried the bytes: leave them unattributed rather than guess.
            if let old = lastNetworkIDs[bsd], old != newID { return nil }
            return profile
        }

        var apps: [LiveAppActivity]?
        if perAppEnabled, now.timeIntervalSince(lastAppSample) >= max(interval, 2) - 0.05 {
            apps = sampleApps(at: now)
        }

        var flushed = false
        if now.timeIntervalSince(lastFlush) >= flushInterval {
            flush()
            flushed = true
        }

        let state = network.state
        let statuses = snaps
            .filter { $0.role == .physical || ($0.role == .tunnel && $0.isUp && (sample?.perInterface[$0.name].map { $0.rx + $0.tx > 0 } ?? false)) }
            .filter { $0.isUp }
            .map { s in
                InterfaceStatus(name: s.name, displayName: state.interfaceDisplayNames[s.name] ?? s.name, role: s.role, isUp: s.isUp,
                                downloadRate: sample?.perInterface[s.name]?.rx ?? 0, uploadRate: sample?.perInterface[s.name]?.tx ?? 0)
            }
        let update = MonitorUpdate(sample: sample, session: engine.session, interfaces: statuses, apps: apps, flushed: flushed)
        DispatchQueue.main.async { self.onUpdate?(update) }
    }

    private func sampleApps(at now: Date) -> [LiveAppActivity]? {
        let elapsed = lastAppSample == .distantPast ? 0 : now.timeIntervalSince(lastAppSample)
        lastAppSample = now
        guard let rows = NettopSampler.sample() else { return nil }
        let deltas = processes.ingest(rows, at: now) { [resolver] pid in resolver.startTime(of: pid) }

        var grouped: [String: (app: AppIdentity, rx: UInt64, tx: UInt64)] = [:]
        for d in deltas {
            let app = resolver.identity(pid: d.pid, name: d.name)
            var g = grouped[app.id] ?? (app, 0, 0)
            g.rx += d.rxBytes
            g.tx += d.txBytes
            grouped[app.id] = g
        }
        engine.addApps(grouped.values.map { ($0.app, $0.rx, $0.tx) }, at: now)

        for (id, g) in grouped {
            var s = appSession[id] ?? (g.app, 0, 0)
            s.rx += g.rx
            s.tx += g.tx
            appSession[id] = s
        }

        let frontmost = frontmostBundlePath
        var live: [LiveAppActivity] = []
        for (id, s) in appSession {
            let g = grouped[id]
            let rxRate = elapsed > 0 ? Double(g?.rx ?? 0) / elapsed : 0
            let txRate = elapsed > 0 ? Double(g?.tx ?? 0) / elapsed : 0
            live.append(LiveAppActivity(app: s.app, downloadRate: rxRate, uploadRate: txRate, sessionRx: s.rx, sessionTx: s.tx))

            if alertPrefs.backgroundDownloadAlerts {
                let isFront = s.app.bundlePath != nil && s.app.bundlePath == frontmost
                let sustained = bgTracker.update(appID: id, rate: isFront ? 0 : rxRate,
                                                 threshold: alertPrefs.backgroundRateBytesPerSecond, now: now)
                if let alert = AlertEngine.backgroundDownload(appID: id, appName: s.app.displayName, sustainedSeconds: sustained,
                                                              rate: rxRate, prefs: alertPrefs, now: now) {
                    onBackgroundAlert?(alert)
                }
            }
        }
        live.sort { ($0.downloadRate + $0.uploadRate, $0.sessionRx + $0.sessionTx) > ($1.downloadRate + $1.uploadRate, $1.sessionRx + $1.sessionTx) }
        lastLiveApps = Array(live.prefix(60))
        return lastLiveApps
    }

    private func flush() {
        lastFlush = Date()
        let batch = engine.takeBatch(bootTime: bootTime, at: Date())
        do {
            try store.record(batch)
        } catch {
            NSLog("NETORA: database write failed, will retry: \(error)")
            engine.restore(batch)
        }
    }
}
