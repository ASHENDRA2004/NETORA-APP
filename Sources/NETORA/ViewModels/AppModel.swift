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
        } catch {
            opened = try! UsageStore(url: nil)
            storeError = "The usage database could not be opened (\(error)). NETORA is running with temporary in-memory storage."
        }
        store = opened
        monitor = MonitorService(store: opened, network: network)
    }

    var calendar: Calendar { settings.calendar }

    var primaryPlan: PlanStatus? {
        planStatuses.first { $0.plan.id.uuidString == settings.primaryPlanID } ?? planStatuses.first
    }

    func start() {
        if store.meta("firstLaunch") == nil { store.setMeta("firstLaunch", String(Date().timeIntervalSince1970)) }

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
            let plans = store.plans()
            let calc = PlanCalculator(store: store, calendar: cal)
            let result = (
                today: store.totals(in: todayI),
                week: store.totals(in: weekI),
                month: store.totals(in: monthI),
                days: store.daily(in: last7, calendar: cal),
                apps: store.appTotals(in: todayI, limit: 25),
                plans: plans,
                statuses: plans.filter(\.isEnabled).map { calc.status(for: $0, now: now) },
                networks: store.networks(),
                heatmap: Aggregator.heatmap(rows: store.bucketRows(in: DateInterval(start: cal.date(byAdding: .day, value: -27, to: todayI.start)!, end: todayI.end)), calendar: cal)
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
        }
    }

    // MARK: - Alerts & reports

    private func deliver(_ alert: AlertCandidate, userInfo: [String: String] = [:]) {
        guard !store.alertWasSent(alert.key) else { return }
        store.markAlertSent(alert.key)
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
            let since = store.meta("firstLaunch").flatMap(Double.init).map(Date.init(timeIntervalSince1970:)) ?? now
            let builder = ReportBuilder(store: store, calendar: cal)

            // Reports (including any missed while asleep or closed).
            for week in ReportScheduler.dueWeeks(now: now, schedule: schedule, calendar: cal, trackingSince: since, isGenerated: store.hasReport) {
                let r = builder.weekly(for: week, now: now)
                if let json = try? ReportExporter.json(r) {
                    try? store.saveReport(StoredReport(id: r.id, kind: ReportKind.weekly.rawValue, periodStart: r.periodStart,
                                                       periodEnd: r.periodEnd, generatedAt: now, json: json))
                    if prefs.reportAlerts {
                        alerts.append((AlertCandidate(key: "report." + r.id, title: "Weekly report ready",
                                                      body: "You used \(ByteFormatter.string(r.totals.total)) last week."
                                                        + (r.changeFraction.map { String(format: " %@%.0f%% vs the week before.", $0 >= 0 ? "+" : "", $0 * 100) } ?? ""),
                                                      category: .report), ["reportID": r.id]))
                    }
                }
            }
            for month in ReportScheduler.dueMonths(now: now, schedule: schedule, calendar: cal, trackingSince: since, isGenerated: store.hasReport) {
                let r = builder.monthly(for: month, now: now)
                if let json = try? ReportExporter.json(r) {
                    try? store.saveReport(StoredReport(id: r.id, kind: ReportKind.monthly.rawValue, periodStart: r.periodStart,
                                                       periodEnd: r.periodEnd, generatedAt: now, json: json))
                    if prefs.reportAlerts {
                        alerts.append((AlertCandidate(key: "report." + r.id, title: "Monthly report ready",
                                                      body: "You used \(ByteFormatter.string(r.totals.total)) last month.", category: .report), ["reportID": r.id]))
                    }
                }
            }

            // Plan alerts.
            let calc = PlanCalculator(store: store, calendar: cal)
            for plan in store.plans() where plan.isEnabled {
                let status = calc.status(for: plan, now: now)
                if prefs.allowanceAlerts,
                   let a = AlertEngine.allowance(status: status,
                                                 thresholds: Array(Set(prefs.thresholds + [Int(plan.warningThreshold * 100), Int(plan.criticalThreshold * 100)])),
                                                 wasSent: store.alertWasSent) {
                    alerts.append((a, [:]))
                }
                if prefs.dailyLimitAlerts, let a = AlertEngine.dailyLimit(plan: plan, todayBytes: status.todayBytes, now: now, calendar: cal) {
                    alerts.append((a, [:]))
                }
                let cycleKey = "plan.cycle." + plan.id.uuidString
                let cycleStart = String(Int(status.cycle.start.timeIntervalSince1970))
                if let previous = store.meta(cycleKey), previous != cycleStart, prefs.cycleResetAlerts {
                    alerts.append((AlertEngine.cycleReset(plan: plan, cycle: status.cycle), [:]))
                }
                store.setMeta(cycleKey, cycleStart)
            }

            // Unusual usage vs. the previous 14 monitored days.
            if prefs.unusualUsageAlerts {
                let todayI = cal.dayInterval(containing: now)
                let past = DateInterval(start: cal.date(byAdding: .day, value: -14, to: todayI.start)!, end: todayI.start)
                let measured = store.daily(in: past, calendar: cal).filter { $0.monitoredSeconds > 3_600 }
                if measured.count >= 3 {
                    let avg = Double(measured.reduce(0) { $0 + $1.total }) / Double(measured.count)
                    if let a = AlertEngine.unusualUsage(todayBytes: store.totals(in: todayI).total, recentDailyAverage: avg, now: now, calendar: cal) {
                        alerts.append((a, [:]))
                    }
                }
            }

            // Retention (once a day).
            if retention > 0 {
                let key = "lastPrune"
                let last = store.meta(key).flatMap(Double.init) ?? 0
                if now.timeIntervalSince1970 - last > 86_400 {
                    try? store.prune(before: cal.date(byAdding: .day, value: -retention, to: now)!)
                    store.setMeta(key, String(now.timeIntervalSince1970))
                }
            }

            let pending = alerts
            await MainActor.run {
                for (a, info) in pending {
                    if notify || a.category == .report { self.deliver(a, userInfo: info) } else { store.markAlertSent(a.key) }
                }
                self.refresh()
            }
        }
    }

    // MARK: - Mutations

    func savePlan(_ plan: DataPlan) {
        try? store.savePlan(plan, sort: plans.firstIndex { $0.id == plan.id } ?? plans.count)
        if settings.primaryPlanID.isEmpty { settings.primaryPlanID = plan.id.uuidString }
        refresh()
        housekeeping()
    }

    func deletePlan(_ plan: DataPlan) {
        try? store.deletePlan(id: plan.id)
        if settings.primaryPlanID == plan.id.uuidString { settings.primaryPlanID = "" }
        refresh()
    }

    func renameNetwork(_ id: String, to name: String) {
        try? store.renameNetwork(id: id, to: name)
        refresh()
    }

    func deleteNetworkProfile(_ id: String) {
        try? store.deleteNetworkProfile(id: id)
        refresh()
    }

    func deleteAllData() {
        monitor.flushNow()
        try? store.deleteAllData()
        store.setMeta("firstLaunch", String(Date().timeIntervalSince1970))
        history.removeAll()
        refresh()
    }

    func flushAndRefresh() {
        monitor.flushNow()
        refresh()
    }
}
