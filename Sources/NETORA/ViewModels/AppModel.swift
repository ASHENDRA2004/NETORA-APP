import SwiftUI
import Combine
import NetoraCore

struct RatePoint: Identifiable, Equatable {
    var time: Date
    var download: Double
    var upload: Double
    var id: Date { time }
}

enum DashboardPage: String, CaseIterable, Identifiable, Hashable {
    case overview, live, applications, networks, reports, plans, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return "Overview"
        case .live: return "Live Monitor"
        case .applications: return "Applications"
        case .networks: return "Networks"
        case .reports: return "Reports"
        case .plans: return "Data Plans"
        case .settings: return "Settings"
        }
    }
    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .live: return "waveform.path.ecg"
        case .applications: return "app.badge"
        case .networks: return "wifi"
        case .reports: return "doc.text.magnifyingglass"
        case .plans: return "gauge.with.dots.needle.33percent"
        case .settings: return "gearshape"
        }
    }
}

/// Logs a failed database operation. The message is plain language; the technical detail is for diagnosis only.
enum StoreLog {
    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "Something went wrong with NETORA's database."
    }

    static func failed(_ action: String, _ error: Error) {
        let detail = (error as? UsageStoreError)?.technicalDetail ?? "\(error)"
        NSLog("NETORA: %@ failed. %@ [%@]", action, message(error), detail)
    }
}

/// Central, main-actor view model. Live values come from `MonitorService`; history comes from SQLite
/// via background queries. Views never touch the database directly.
@MainActor
final class AppModel: ObservableObject {
    let settings: SettingsStore
    let store: UsageStore
    let network = NetworkInfoService()
    let monitor: MonitorService
    @Published var storeError: String?

    // Live
    @Published var downloadRate: Double = 0
    @Published var uploadRate: Double = 0
    @Published var vpnDownloadRate: Double = 0
    @Published var vpnUploadRate: Double = 0
    @Published var history: [RatePoint] = []
    @Published var session = Totals()
    @Published var interfaces: [InterfaceStatus] = []
    @Published var liveApps: [LiveAppActivity] = []
    @Published var connectivity = ConnectivityState()
    @Published var perAppAvailable = NettopSampler.isAvailable

    // History
    @Published var today = Totals()
    @Published var week = Totals()
    @Published var month = Totals()
    @Published var weekDays: [DayUsage] = []
    @Published var todayApps: [AppUsage] = []
    @Published var planStatuses: [PlanStatus] = []
    @Published var plans: [DataPlan] = []
    @Published var networks: [NetworkProfile] = []
    @Published var heatmap: [HeatmapCell] = []
    @Published var lastRefresh = Date.distantPast

    @Published var page: DashboardPage? = .overview
    @Published var pendingReportID: String?

    private var timers: [Timer] = []
    private var cancellables: Set<AnyCancellable> = []
    private var refreshInFlight = false
    let sessionStart = Date()

    init(settings: SettingsStore) {
        self.settings = settings
        var opened: UsageStore
        do {
            opened = try UsageStore(url: UsageStore.defaultURL())
            if let backup = opened.recoveredCorruptDatabaseBackup {
                storeError = "NETORA's usage database was damaged, so NETORA moved it to “\(backup.path)” and started a new one."
            }
        } catch {
            StoreLog.failed("Opening the usage database", error)
            opened = try! UsageStore(url: nil)
            storeError = StoreLog.message(error) + " NETORA is using temporary storage for now, so new usage won't be kept after you quit."
        }
        store = opened
        monitor = MonitorService(store: opened, network: network)
    }

    var calendar: Calendar { settings.calendar }

    var primaryPlan: PlanStatus? {
        planStatuses.first { $0.plan.id.uuidString == settings.primaryPlanID } ?? planStatuses.first
    }

    func start() {
        do {
            if try store.meta("firstLaunch") == nil { try store.setMeta("firstLaunch", String(Date().timeIntervalSince1970)) }
        } catch {
            StoreLog.failed("Recording the first launch date", error)
        }

        network.onChange = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                let changed = self.connectivity.ssid != state.ssid || self.connectivity.primaryInterface != state.primaryInterface
                self.connectivity = state
                if changed { self.monitor.networkChanged() }
            }
        }
        network.start()
        connectivity = network.state

        monitor.interval = settings.sampleInterval
        monitor.perAppEnabled = settings.perAppMonitoring && perAppAvailable
        monitor.alertPrefs = settings.alertPrefs
        monitor.onUpdate = { [weak self] u in self?.apply(u) }
        monitor.onBackgroundAlert = { [weak self] alert in
            DispatchQueue.main.async { self?.deliver(alert) }
        }
        monitor.start()

        settings.$sampleInterval.dropFirst().sink { [weak self] v in self?.monitor.interval = v }.store(in: &cancellables)
        settings.$perAppMonitoring.dropFirst().sink { [weak self] v in
            guard let self else { return }
            self.monitor.perAppEnabled = v && self.perAppAvailable
            if !v { self.liveApps = [] }
        }.store(in: &cancellables)
        settings.$alertPrefs.dropFirst().sink { [weak self] v in self?.monitor.alertPrefs = v }.store(in: &cancellables)
        settings.$unitStyle.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)

        refresh()
        timers.append(Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        })
        timers.append(Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.housekeeping() }
        })
        timers.forEach { $0.tolerance = 5 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.housekeeping() }
    }

    func shutdown() {
        monitor.flushNow()
    }

    private func apply(_ u: MonitorUpdate) {
        if let s = u.sample {
            downloadRate = s.downloadRate
            uploadRate = s.uploadRate
            vpnDownloadRate = s.vpnDownloadRate
            vpnUploadRate = s.vpnUploadRate
            if !s.isDiscontinuous {
                history.append(RatePoint(time: s.timestamp, download: s.downloadRate, upload: s.uploadRate))
                if history.count > 300 { history.removeFirst(history.count - 300) }
            }
        }
        session = u.session
        interfaces = u.interfaces
        if let apps = u.apps { liveApps = apps }
        if u.flushed { refresh() }
    }

    /// Today's total including traffic not yet flushed to disk.
    var todayLive: Totals { today }

    func refresh() {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        let store = self.store
        let cal = calendar
        let now = Date()
        Task.detached(priority: .utility) {
            let todayI = cal.dayInterval(containing: now)
            let weekI = cal.weekInterval(containing: now)
            let monthI = cal.monthInterval(containing: now)
            let last7 = UsagePeriod.last7Days.interval(now: now, calendar: cal)
            do {
                let plans = try store.plans()
                let calc = PlanCalculator(store: store, calendar: cal)
                let result = (
                    today: try store.totals(in: todayI),
                    week: try store.totals(in: weekI),
                    month: try store.totals(in: monthI),
                    days: try store.daily(in: last7, calendar: cal),
                    apps: try store.appTotals(in: todayI, limit: 25),
                    plans: plans,
                    statuses: try plans.filter(\.isEnabled).map { try calc.status(for: $0, now: now) },
                    networks: try store.networks(),
                    heatmap: Aggregator.heatmap(rows: try store.bucketRows(in: DateInterval(start: cal.date(byAdding: .day, value: -27, to: todayI.start)!, end: todayI.end)), calendar: cal)
                )
                await MainActor.run {
                    self.today = result.today
                    self.week = result.week
                    self.month = result.month
                    self.weekDays = result.days
                    self.todayApps = result.apps
                    self.plans = result.plans
                    self.planStatuses = result.statuses
                    self.networks = result.networks
                    self.heatmap = result.heatmap
                    self.lastRefresh = now
                    self.refreshInFlight = false
                }
            } catch {
                // Keep the last figures that were read successfully rather than showing zeros.
                StoreLog.failed("Refreshing usage history", error)
                await MainActor.run { self.refreshInFlight = false }
            }
        }
    }

    // MARK: - Alerts & reports

    private func deliver(_ alert: AlertCandidate, userInfo: [String: String] = [:]) {
        do {
            guard try !store.alertWasSent(alert.key) else { return }
            try store.markAlertSent(alert.key)
        } catch {
            // Without a saved record the alert would repeat every minute, so it is held back until saving works.
            StoreLog.failed("Recording the alert “\(alert.title)”", error)
            return
        }
        if settings.notificationsEnabled { NotificationService.shared.post(alert, userInfo: userInfo) }
    }

    func housekeeping() {
        let store = self.store
        let cal = calendar
        let prefs = settings.alertPrefs
        let schedule = settings.reportSchedule
        let retention = settings.retentionDays
        let notify = settings.notificationsEnabled
        Task.detached(priority: .utility) {
            let now = Date()
            var alerts: [(AlertCandidate, [String: String])] = []
            let builder = ReportBuilder(store: store, calendar: cal)

            // Reports (including any missed while asleep or closed). A report is only announced once it is saved.
            do {
                let since = try store.meta("firstLaunch").flatMap(Double.init).map(Date.init(timeIntervalSince1970:)) ?? now
                for week in try ReportScheduler.dueWeeks(now: now, schedule: schedule, calendar: cal, trackingSince: since, isGenerated: store.hasReport) {
                    let r = try builder.weekly(for: week, now: now)
                    let json = try ReportExporter.json(r)
                    try store.saveReport(StoredReport(id: r.id, kind: ReportKind.weekly.rawValue, periodStart: r.periodStart,
                                                      periodEnd: r.periodEnd, generatedAt: now, json: json))
                    if prefs.reportAlerts {
                        alerts.append((AlertCandidate(key: "report." + r.id, title: "Weekly report ready",
                                                      body: "You used \(ByteFormatter.string(r.totals.total)) last week."
                                                        + (r.changeFraction.map { String(format: " %@%.0f%% vs the week before.", $0 >= 0 ? "+" : "", $0 * 100) } ?? ""),
                                                      category: .report), ["reportID": r.id]))
                    }
                }
                for month in try ReportScheduler.dueMonths(now: now, schedule: schedule, calendar: cal, trackingSince: since, isGenerated: store.hasReport) {
                    let r = try builder.monthly(for: month, now: now)
                    let json = try ReportExporter.json(r)
                    try store.saveReport(StoredReport(id: r.id, kind: ReportKind.monthly.rawValue, periodStart: r.periodStart,
                                                      periodEnd: r.periodEnd, generatedAt: now, json: json))
                    if prefs.reportAlerts {
                        alerts.append((AlertCandidate(key: "report." + r.id, title: "Monthly report ready",
                                                      body: "You used \(ByteFormatter.string(r.totals.total)) last month.", category: .report), ["reportID": r.id]))
                    }
                }
            } catch {
                StoreLog.failed("Generating scheduled reports", error)
            }

            // Plan alerts.
            do {
                let calc = PlanCalculator(store: store, calendar: cal)
                for plan in try store.plans() where plan.isEnabled {
                    let status = try calc.status(for: plan, now: now)
                    if prefs.allowanceAlerts,
                       let a = try AlertEngine.allowance(status: status,
                                                         thresholds: Array(Set(prefs.thresholds + [Int(plan.warningThreshold * 100), Int(plan.criticalThreshold * 100)])),
                                                         wasSent: store.alertWasSent) {
                        alerts.append((a, [:]))
                    }
                    if prefs.dailyLimitAlerts, let a = AlertEngine.dailyLimit(plan: plan, todayBytes: status.todayBytes, now: now, calendar: cal) {
                        alerts.append((a, [:]))
                    }
                    let cycleKey = "plan.cycle." + plan.id.uuidString
                    let cycleStart = String(Int(status.cycle.start.timeIntervalSince1970))
                    if let previous = try store.meta(cycleKey), previous != cycleStart, prefs.cycleResetAlerts {
                        alerts.append((AlertEngine.cycleReset(plan: plan, cycle: status.cycle), [:]))
                    }
                    try store.setMeta(cycleKey, cycleStart)
                }
            } catch {
                StoreLog.failed("Checking data plan alerts", error)
            }

            // Unusual usage vs. the previous 14 monitored days.
            if prefs.unusualUsageAlerts {
                do {
                    let todayI = cal.dayInterval(containing: now)
                    let past = DateInterval(start: cal.date(byAdding: .day, value: -14, to: todayI.start)!, end: todayI.start)
                    let measured = try store.daily(in: past, calendar: cal).filter { $0.monitoredSeconds > 3_600 }
                    if measured.count >= 3 {
                        let avg = Double(measured.reduce(0) { $0 + $1.total }) / Double(measured.count)
                        if let a = AlertEngine.unusualUsage(todayBytes: try store.totals(in: todayI).total, recentDailyAverage: avg, now: now, calendar: cal) {
                            alerts.append((a, [:]))
                        }
                    }
                } catch {
                    StoreLog.failed("Checking for unusual usage", error)
                }
            }

            // Retention (once a day). The last-run marker only moves after the clean-up is committed.
            if retention > 0 {
                do {
                    let key = "lastPrune"
                    let last = try store.meta(key).flatMap(Double.init) ?? 0
                    if now.timeIntervalSince1970 - last > 86_400 {
                        try store.prune(before: cal.date(byAdding: .day, value: -retention, to: now)!)
                        try store.setMeta(key, String(now.timeIntervalSince1970))
                    }
                } catch {
                    StoreLog.failed("Removing history older than the retention period", error)
                }
            }

            let pending = alerts
            await MainActor.run {
                for (a, info) in pending {
                    if notify || a.category == .report {
                        self.deliver(a, userInfo: info)
                    } else {
                        do { try store.markAlertSent(a.key) } catch { StoreLog.failed("Recording the alert “\(a.title)”", error) }
                    }
                }
                self.refresh()
            }
        }
    }

    // MARK: - Mutations

    func savePlan(_ plan: DataPlan) {
        do {
            try store.savePlan(plan, sort: plans.firstIndex { $0.id == plan.id } ?? plans.count)
        } catch {
            StoreLog.failed("Saving the data plan “\(plan.name)”", error)
            return
        }
        if settings.primaryPlanID.isEmpty { settings.primaryPlanID = plan.id.uuidString }
        refresh()
        housekeeping()
    }

    func deletePlan(_ plan: DataPlan) {
        do {
            try store.deletePlan(id: plan.id)
        } catch {
            StoreLog.failed("Deleting the data plan “\(plan.name)”", error)
            return
        }
        if settings.primaryPlanID == plan.id.uuidString { settings.primaryPlanID = "" }
        refresh()
    }

    func renameNetwork(_ id: String, to name: String) {
        do { try store.renameNetwork(id: id, to: name) } catch { StoreLog.failed("Renaming a network", error) }
        refresh()
    }

    func deleteNetworkProfile(_ id: String) {
        do { try store.deleteNetworkProfile(id: id) } catch { StoreLog.failed("Removing a network profile", error) }
        refresh()
    }

    /// Removes the network's name from history, plans and saved reports. Returns a message for the user if it failed.
    func forgetNetworkName(_ id: String) -> String? {
        var failure: String?
        do {
            try store.forgetNetworkName(id: id)
        } catch let e as UsageStoreError where e.changeWasSaved {
            // The name is gone from every record; only old copies in the file still wait to be overwritten.
            StoreLog.failed("Clearing old copies after forgetting a network", e)
        } catch {
            StoreLog.failed("Forgetting a network name", error)
            failure = StoreLog.message(error)
        }
        refresh()
        return failure
    }

    func deleteAllData() {
        monitor.flushNow()
        do {
            try store.deleteAllData()
        } catch let e as UsageStoreError where e.changeWasSaved {
            // The data was deleted; only shrinking the file did not finish.
            StoreLog.failed("Shrinking the database after deleting everything", e)
        } catch {
            StoreLog.failed("Deleting all data", error)
            refresh()
            return
        }
        do { try store.setMeta("firstLaunch", String(Date().timeIntervalSince1970)) } catch {
            StoreLog.failed("Recording the new tracking start date", error)
        }
        history.removeAll()
        refresh()
    }

    func flushAndRefresh() {
        monitor.flushNow()
        refresh()
    }
}
