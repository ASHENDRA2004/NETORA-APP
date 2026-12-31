import AppKit
import NetoraCore

typealias LiveAppActivity = LiveAppRate

struct InterfaceStatus: Identifiable, Equatable, Sendable {
    var name: String
    var displayName: String
    var role: InterfaceRole
    var isUp: Bool
    var downloadRate: Double
    var uploadRate: Double
    var id: String { name }
}

/// Monitoring settings. The main thread builds a new value whenever a setting changes and hands it to the
/// monitor queue, which is the only place it is read. Nothing is shared between the two threads.
struct MonitorConfig: Equatable, Sendable {
    var interval: TimeInterval = 2
    var perAppEnabled = true
    var flushInterval: TimeInterval = 30
    var alertPrefs = AlertPreferences()
}

struct MonitorUpdate: Sendable {
    /// nil when there is no new interface reading (the read failed, or this update is about apps only).
    var sample: LiveSample?
    var session: Totals
    /// nil when the interfaces could not be read: keep showing the previous list.
    var interfaces: [InterfaceStatus]?
    var apps: [LiveAppActivity]?
    /// True when pending readings were committed to the database.
    var flushed: Bool
    /// True right after "delete everything" succeeded: live charts and session totals start again.
    var dataWasReset = false
    /// IDs of the networks the Mac is on right now (nil when the interfaces could not be read).
    var networksInUse: Set<String>?
}

/// Why "Forget network name" was refused before anything was changed.
enum ForgetNetworkError: LocalizedError, Equatable {
    /// Its traffic would keep being recorded under the name, so the name would come straight back.
    case networkInUse
    /// The network counters couldn't be read, so NETORA can't tell whether the Mac is still on this network.
    case couldNotCheckConnection

    var errorDescription: String? {
        switch self {
        case .networkInUse: return "You're connected to this network. Disconnect from it first, then forget its name."
        case .couldNotCheckConnection:
            return "NETORA couldn't check which network your Mac is on right now, so the name wasn't forgotten. Nothing was changed. Try again in a moment."
        }
    }
}

/// Usage measured since launch, from memory (not rounded to 15-minute buckets).
struct SessionSnapshot: Sendable {
    var start: Date
    var totals: Totals
    var apps: [AppUsage]
}

/// Owns the sampling loop. All mutable state below is used only on `queue`, a private utility queue with a
/// coalescing timer (leeway lets macOS batch wake-ups for energy efficiency). nettop runs on its own queue, so a
/// slow nettop never holds up the interface counters, database writes or anything waiting for them. The main
/// thread never waits for either queue: it sends work with `async` and gets results back on the main queue.
final class MonitorService: @unchecked Sendable {
    let store: UsageStore
    let network: NetworkInfoService
    private let queue = DispatchQueue(label: "app.netora.monitor", qos: .utility)
    private let samplerQueue = DispatchQueue(label: "app.netora.nettop", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let engine = UsageEngine()
    private let apps: AppActivityTracker
    private let resolver = ProcessResolver()
    private let bootTime = InterfaceReader.bootTime()
    private var config: MonitorConfig
    private var flushSchedule: FlushSchedule
    private var generation: UInt64 = 0
    private var started = false
    private var appSampleInFlight = false
    private var lastNetworkIDs: [String: String] = [:]
    /// Networks the Mac was on at the last successful reading. Only used on `queue`.
    private var networksInUse: Set<String> = []
    private var frontmostBundlePath: String?
    private var sessionStart = Date()
    private var interfaceReadFailures = 0
    private var appSampleFailures = 0
    private var onUpdate: (@MainActor @Sendable (MonitorUpdate) -> Void)?
    private var onBackgroundAlert: (@MainActor @Sendable (AlertCandidate) -> Void)?

    init(store: UsageStore, network: NetworkInfoService, config: MonitorConfig = MonitorConfig()) {
        self.store = store
        self.network = network
        self.config = config
        apps = AppActivityTracker(enabled: config.perAppEnabled)
        flushSchedule = FlushSchedule(interval: config.flushInterval, startingAt: Date())
    }

    func start(config: MonitorConfig, onUpdate: @escaping @MainActor @Sendable (MonitorUpdate) -> Void,
               onBackgroundAlert: @escaping @MainActor @Sendable (AlertCandidate) -> Void) {
        queue.async {
            self.onUpdate = onUpdate
            self.onBackgroundAlert = onBackgroundAlert
            self.generation = self.store.dataGeneration
            self.sessionStart = Date()
            self.applyOnQueue(config)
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
                // If the read fails, the first tick that reads successfully becomes the baseline instead.
                do {
                    _ = self.engine.ingest(try InterfaceReader.read(), at: Date()) { _ in nil }
                } catch {
                    self.noteInterfaceReadFailure(error)
                }
            }
            self.started = true
            self.reschedule()
            self.tick()
        }
    }

    /// Applies new settings on the monitor queue.
    func apply(_ newConfig: MonitorConfig) {
        queue.async { self.applyOnQueue(newConfig) }
    }

    func setFrontmostBundlePath(_ path: String?) {
        queue.async { self.frontmostBundlePath = path }
    }

    private func applyOnQueue(_ newConfig: MonitorConfig) {
        let old = config
        config = newConfig
        apps.configure(sampleInterval: newConfig.interval)
        flushSchedule.interval = newConfig.flushInterval
        // Turning per-app monitoring off or on resets baselines, timing and alert timers and starts a new epoch,
        // so a nettop sample still running from before the change is thrown away when it returns.
        apps.setEnabled(newConfig.perAppEnabled)
        if old.perAppEnabled != newConfig.perAppEnabled {
            publish(MonitorUpdate(sample: nil, session: engine.session, interfaces: nil,
                                  apps: newConfig.perAppEnabled ? apps.liveRows() : [], flushed: false))
        }
        if started, old.interval != newConfig.interval { reschedule() }
    }

    private func reschedule() {
        timer?.cancel()
        let interval = config.interval
        let t = DispatchSource.makeTimerSource(queue: queue)
        let leeway = DispatchTimeInterval.milliseconds(Int(interval * 100))
        t.schedule(deadline: .now() + interval, repeating: interval, leeway: leeway)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
        engine.accountant.gapThreshold = max(30, interval * 5)
    }

    // MARK: - Lifecycle events

    /// Takes a last reading and saves it. Doesn't block the caller; macOS gives apps time after this notice.
    func willSleep() {
        queue.async {
            self.tick()
            _ = self.flushOnQueue(at: Date())
        }
    }

    func didWake() {
        queue.async {
            self.engine.accountant.markDiscontinuity()
            self.apps.resetBaselines()
            self.tick()
        }
    }

    func networkChanged() {
        // Sample immediately so traffic before the switch stays with the previous network.
        queue.async { self.tick() }
    }

    /// Saves pending readings. `done` runs on the main queue with true if they were committed.
    func flush(_ done: @escaping @MainActor @Sendable (Bool) -> Void) {
        queue.async {
            let saved = self.flushOnQueue(at: Date())
            DispatchQueue.main.async { done(saved) }
        }
    }

    func flush() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.flushOnQueue(at: Date())) }
        }
    }

    func sessionSnapshot() async -> SessionSnapshot {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: SessionSnapshot(start: self.sessionStart, totals: self.engine.session,
                                                               apps: self.apps.sessionUsage()))
            }
        }
    }

    /// Deletes all stored data, in order with sampling (it runs on the monitor queue, between two readings).
    /// Readings not yet saved are only thrown away once the deletion succeeded; if it fails, nothing in memory
    /// changes and they are saved as usual. Returns nil on success, otherwise the error.
    func deleteAllData() async -> Error? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.deleteAllOnQueue()) }
        }
    }

    private func deleteAllOnQueue() -> Error? {
        let now = Date()
        // Take a reading first, so traffic up to this moment belongs to the data being deleted.
        _ = ingestInterfaces(at: now)
        do {
            do {
                generation = try store.deleteAllData()
            } catch let e as UsageStoreError where e.changeWasSaved {
                // The data was deleted; only shrinking the file did not finish.
                StoreLog.failed("Shrinking the database after deleting everything", e)
                generation = store.dataGeneration
            }
        } catch {
            StoreLog.failed("Deleting all data", error)
            return error
        }
        engine.discardPending()
        engine.resetSession()
        apps.resetSession()
        sessionStart = now
        flushSchedule.succeeded(at: now)
        publish(MonitorUpdate(sample: nil, session: engine.session, interfaces: nil, apps: [], flushed: false, dataWasReset: true))
        return nil
    }

    /// Forgets a network's name, in order with sampling (on the monitor queue, between two readings), so no
    /// save can run in between. Refused when the Mac is on that network right now. Readings not yet saved are moved
    /// to the new anonymous ID, so they can't write the name back. Returns nil on success, otherwise the error.
    func forgetNetworkName(id: String) async -> Error? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.forgetNetworkNameOnQueue(id)) }
        }
    }

    private func forgetNetworkNameOnQueue(_ id: String) -> Error? {
        let now = Date()
        // Take a reading first: traffic up to now joins the pending readings (and is anonymised with them),
        // and `networksInUse` is current.
        let reading = ingestInterfaces(at: now)
        // Without a reading NETORA can't tell whether the Mac is still on this network, so it doesn't risk it.
        guard reading != nil else { return ForgetNetworkError.couldNotCheckConnection }
        guard !networksInUse.contains(id) else { return ForgetNetworkError.networkInUse }
        // Unattributed traffic and already-forgotten networks have no name to forget: nothing is changed.
        guard id != NetworkProfile.unattributedID, !NetworkProfile.isForgotten(id) else { return nil }
        let newID = NetworkProfile.newForgottenID()
        do {
            try store.forgetNetworkName(id: id, as: newID)
        } catch let e as UsageStoreError where e.changeWasSaved {
            // The name is gone from every record; only old copies in the file still wait to be overwritten.
            StoreLog.failed("Clearing old copies after forgetting a network", e)
        } catch {
            StoreLog.failed("Forgetting a network name", error)
            return error
        }
        engine.forgetNetwork(id: id, as: newID)
        for (bsd, last) in lastNetworkIDs where last == id { lastNetworkIDs[bsd] = newID }
        return nil
    }

    // MARK: - Sampling

    private func tick() {
        let now = Date()
        let reading = ingestInterfaces(at: now)

        var liveApps: [LiveAppActivity]?
        if apps.expireStaleRates(at: now) { liveApps = apps.liveRows() }
        startAppSampleIfDue(at: now)

        var flushed = false
        if flushSchedule.isDue(at: now) { flushed = flushOnQueue(at: now) }

        publish(MonitorUpdate(sample: reading?.sample, session: engine.session, interfaces: reading?.statuses,
                              apps: liveApps, flushed: flushed, networksInUse: reading == nil ? nil : networksInUse))
    }

    /// Reads the interface counters. Returns nil if the read failed: the failed interval is then not credited
    /// as monitored time, and the next good reading measures everything since the last good one.
    private func ingestInterfaces(at now: Date) -> (sample: LiveSample?, statuses: [InterfaceStatus])? {
        network.refreshWiFi()
        let snaps: [InterfaceSnapshot]
        do {
            snaps = try InterfaceReader.read()
        } catch {
            engine.accountant.noteFailedRead()
            noteInterfaceReadFailure(error)
            return nil
        }
        if interfaceReadFailures > 0 {
            NSLog("NETORA: reading the network counters works again after %d failed attempts.", interfaceReadFailures)
            interfaceReadFailures = 0
        }

        var inUse = currentNetworkIDs(at: now)
        let sample = engine.ingest(snaps, at: now) { [self] bsd in
            let profile = network.profile(forInterface: bsd, at: now)
            let newID = profile?.id ?? ""
            if !newID.isEmpty { inUse.insert(newID) }
            defer { lastNetworkIDs[bsd] = newID }
            // If the interface changed network during this interval we cannot tell which network
            // carried the bytes: leave them unattributed rather than guess.
            if let old = lastNetworkIDs[bsd], old != newID { return nil }
            return profile
        }

        networksInUse = inUse

        let state = network.state
        let statuses = snaps
            .filter { $0.role == .physical || ($0.role == .tunnel && $0.isUp && (sample?.perInterface[$0.name].map { $0.rx + $0.tx > 0 } ?? false)) }
            .filter { $0.isUp }
            .map { s in
                InterfaceStatus(name: s.name, displayName: state.interfaceDisplayNames[s.name] ?? s.name, role: s.role, isUp: s.isUp,
                                downloadRate: sample?.perInterface[s.name]?.rx ?? 0, uploadRate: sample?.perInterface[s.name]?.tx ?? 0)
            }
        return (sample, statuses)
    }

    /// The networks of the interfaces macOS reports as usable now (and the Wi‑Fi network, while associated).
    private func currentNetworkIDs(at now: Date) -> Set<String> {
        let state = network.state
        var interfaces = Set(state.activeInterfaces)
        if state.wifiAssociated, let wifi = state.wifiInterface { interfaces.insert(wifi) }
        return Set(interfaces.compactMap { network.profile(forInterface: $0, at: now)?.id })
    }

    private func noteInterfaceReadFailure(_ error: Error) {
        interfaceReadFailures += 1
        // Log the first failure and then every few minutes, not every tick.
        guard interfaceReadFailures == 1 || interfaceReadFailures % 100 == 0 else { return }
        let detail = (error as? InterfaceReader.ReadError)?.technicalDetail ?? "\(error)"
        NSLog("NETORA: reading the network counters failed (%d in a row). This time is not counted as monitored. [%@]",
              interfaceReadFailures, detail)
    }

    private func startAppSampleIfDue(at now: Date) {
        guard !appSampleInFlight, apps.isDue(at: now, interval: config.interval) else { return }
        let epoch = apps.beginAttempt(at: now)
        appSampleInFlight = true
        samplerQueue.async {
            let result = NettopSampler.sample()
            let finished = Date()
            self.queue.async { self.finishAppSample(result, epoch: epoch, at: finished) }
        }
    }

    private func finishAppSample(_ result: Result<[ProcessCounter], NettopSampler.SampleError>, epoch: UInt64, at time: Date) {
        appSampleInFlight = false
        switch result {
        case .failure(let error):
            guard apps.recordFailure(epoch: epoch) else { return }
            appSampleFailures += 1
            if appSampleFailures == 1 || appSampleFailures % 100 == 0 {
                NSLog("NETORA: per-app sample failed (%d in a row): %@", appSampleFailures, error.description)
            }
        case .success(let rows):
            let resolver = self.resolver
            guard let outcome = apps.ingest(rows, epoch: epoch, at: time,
                                            startTimeOf: { resolver.startTime(of: $0) },
                                            identify: { resolver.identity(pid: $0, name: $1) },
                                            frontmostBundlePath: frontmostBundlePath, alertPrefs: config.alertPrefs) else {
                return // started before monitoring was switched off/on, the Mac slept, or data was deleted
            }
            if appSampleFailures > 0 {
                NSLog("NETORA: per-app sampling works again after %d failed attempts.", appSampleFailures)
                appSampleFailures = 0
            }
            engine.addApps(outcome.deltas, from: outcome.spansGap ? nil : outcome.intervalStart, to: outcome.intervalEnd)
            publish(MonitorUpdate(sample: nil, session: engine.session, interfaces: nil, apps: outcome.live, flushed: false))
            if let handler = onBackgroundAlert {
                for alert in outcome.alerts { DispatchQueue.main.async { handler(alert) } }
            }
        }
    }

    /// Writes pending readings. Success markers only move after the write committed; on failure the readings
    /// stay pending and the write is retried with backoff.
    private func flushOnQueue(at now: Date) -> Bool {
        let batch = engine.takeBatch(bootTime: bootTime, at: now)
        do {
            try store.record(batch, expectedGeneration: generation)
            if flushSchedule.consecutiveFailures > 0 {
                NSLog("NETORA: saving usage works again after %d failed attempts.", flushSchedule.consecutiveFailures)
            }
            flushSchedule.succeeded(at: now)
            return true
        } catch let e as UsageStoreError where e == .batchFromBeforeDeletion {
            // Collected before the data was deleted: it must never be written back.
            NSLog("NETORA: discarded readings collected before all data was deleted.")
            generation = store.dataGeneration
            flushSchedule.succeeded(at: now)
            return false
        } catch {
            StoreLog.failed("Saving the latest usage readings", error)
            engine.restore(batch)
            flushSchedule.failed(at: now)
            return false
        }
    }

    private func publish(_ update: MonitorUpdate) {
        guard let handler = onUpdate else { return }
        DispatchQueue.main.async { handler(update) }
    }
}
