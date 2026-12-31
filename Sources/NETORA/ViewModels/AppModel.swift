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

/// A failed action, shown to the user as an alert in plain language.
struct ActionError: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var message: String
}

enum HistoryExport: Sendable {
    case usage, apps
}

/// The background checks NETORA runs every minute.
enum HousekeepingTask: String, CaseIterable, Sendable {
    case reports, planAlerts, unusualUsage, retention

    /// What didn't happen, in plain language.
    var failureSummary: String {
        switch self {
        case .reports: return "Scheduled reports couldn't be created."
        case .planAlerts: return "Data plan alerts couldn't be checked."
        case .unusualUsage: return "Unusual-usage alerts couldn't be checked."
        case .retention: return "History older than your history setting couldn't be removed."
        }
    }
}

/// What one housekeeping run produced: alerts to show, and the checks that failed (with a plain-language reason).
struct HousekeepingResult: Sendable {
    var alerts: [(AlertCandidate, [String: String])] = []
    var failures: [HousekeepingTask: String] = [:]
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
    /// An edit or action that failed. Shown as an alert; the change was not made.
    @Published var actionError: ActionError?
    @Published private(set) var isDeletingData = false
    /// Plain-language message when the latest history figures couldn't be read. nil after a successful read.
    @Published private(set) var refreshError: String?
    /// False until history has been read successfully once: until then the figures are unknown, not zero.
    @Published private(set) var historyLoaded = false
    /// When the figures on screen were read.
    @Published private(set) var historyReadAt: Date?
    /// Number of saved data plans that couldn't be read. They are kept unchanged, but not shown or counted.
    @Published private(set) var unreadablePlanCount = 0
    /// Background checks that have failed several times in a row, with the reason, in plain language.
    @Published private(set) var housekeepingProblems: [HousekeepingTask: String] = [:]
    /// The networks the Mac is on right now, as the monitor last saw them.
    @Published private(set) var networksInUse: Set<String> = []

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

    /// When NETORA started. The Applications page reads exact session figures from the monitor instead.
    let sessionStart = Date()
    private var timers: [Timer] = []
    private var cancellables: Set<AnyCancellable> = []
    private var refreshInFlight = false
    private var refreshAgain = false
    /// Changes when all data is deleted, so a history query that started before cannot publish old figures.
    private var dataEpoch = 0
    /// Background jobs that read and write history (scheduled reports, alerts, retention, "delete everything")
    /// run one after another in this chain, never at the same time.
    private var jobs: Task<Void, Never>?
    private var alertsInFlight: Set<String> = []
    private var alertsHandled: Set<String> = []
    private var alertRetryAfter: [String: Date] = [:]
    /// Consecutive failed runs per housekeeping check. A check is reported once it fails this many times in a row,
    /// so a single busy moment doesn't raise a warning.
    private var housekeepingFailureRuns: [HousekeepingTask: Int] = [:]
    private static let housekeepingFailuresBeforeNotice = 2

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
        monitor = MonitorService(store: opened, network: network, config: Self.monitorConfig(settings))
    }

    private static func monitorConfig(_ settings: SettingsStore) -> MonitorConfig {
        MonitorConfig(interval: settings.sampleInterval, perAppEnabled: settings.perAppMonitoring && NettopSampler.isAvailable,
                      alertPrefs: settings.alertPrefs)
    }

    var calendar: Calendar { settings.calendar }

    /// One banner for the dashboard and the popover: history that couldn't be read and checks that keep failing.
    var historyNotice: String? {
        var parts: [String] = []
        if let refreshError {
            if historyLoaded, let at = historyReadAt {
                parts.append(refreshError + " The figures shown are from \(Fmt.dateTime.string(from: at)). NETORA keeps trying.")
            } else {
                parts.append(refreshError + " Your usage figures will appear as soon as NETORA can read them. NETORA keeps trying.")
            }
        }
        if unreadablePlanCount > 0 {
            parts.append(Self.unreadablePlansMessage(unreadablePlanCount))
        }
        for task in HousekeepingTask.allCases {
            if let reason = housekeepingProblems[task] { parts.append(task.failureSummary + " " + reason) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    static func unreadablePlansMessage(_ count: Int) -> String {
        count == 1
            ? "1 saved data plan couldn't be read, so it isn't shown or counted. NETORA has kept it unchanged."
            : "\(count) saved data plans couldn't be read, so they aren't shown or counted. NETORA has kept them unchanged."
    }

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

        monitor.start(config: Self.monitorConfig(settings),
                      onUpdate: { [weak self] u in self?.apply(u) },
                      onBackgroundAlert: { [weak self] alert in self?.deliver(alert) })

        // Settings are handed to the monitor as one immutable value; the monitor applies it on its own queue.
        let available = perAppAvailable
        Publishers.CombineLatest3(settings.$sampleInterval, settings.$perAppMonitoring, settings.$alertPrefs)
            .dropFirst()
            .map { MonitorConfig(interval: $0, perAppEnabled: $1 && available, alertPrefs: $2) }
            .removeDuplicates()
            .sink { [weak self] config in
                guard let self else { return }
                self.monitor.apply(config)
                if !config.perAppEnabled { self.liveApps = [] }
            }
            .store(in: &cancellables)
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

    /// Saves pending readings before quitting, without blocking the main thread. `done` runs afterwards.
    func shutdown(_ done: @escaping @MainActor @Sendable () -> Void) {
        monitor.flush { saved in
            if !saved { NSLog("NETORA: the last readings could not be saved before quitting.") }
            done()
        }
    }

    private func apply(_ u: MonitorUpdate) {
        if u.dataWasReset {
            history.removeAll()
            liveApps = []
        }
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
        if let i = u.interfaces { interfaces = i }
        if let apps = u.apps { liveApps = apps }
        if let inUse = u.networksInUse, inUse != networksInUse { networksInUse = inUse }
        if u.flushed { refresh() }
    }

    /// Today's total including traffic not yet flushed to disk.
    var todayLive: Totals { today }

    func refresh() {
        guard !refreshInFlight else {
            // Run once more when the current one finishes, so a change that was just saved is shown.
            refreshAgain = true
            return
        }
        refreshInFlight = true
        refreshAgain = false
        let store = self.store
        let cal = calendar
        let now = Date()
        let epoch = dataEpoch
        Task.detached(priority: .utility) {
            let todayI = cal.dayInterval(containing: now)
            let weekI = cal.weekInterval(containing: now)
            let monthI = cal.monthInterval(containing: now)
            let last7 = UsagePeriod.last7Days.interval(now: now, calendar: cal)
            do {
                let planList = try store.loadPlans()
                let plans = planList.plans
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
                    self.refreshInFlight = false
                    // Started before "delete everything": these figures are gone, read again.
                    guard epoch == self.dataEpoch else { self.refresh(); return }
                    self.today = result.today
                    self.week = result.week
                    self.month = result.month
                    self.weekDays = result.days
                    self.todayApps = result.apps
                    self.plans = result.plans
                    self.planStatuses = result.statuses
                    self.networks = result.networks
                    self.heatmap = result.heatmap
                    self.unreadablePlanCount = planList.unreadableIDs.count
                    self.refreshError = nil
                    self.historyLoaded = true
                    self.historyReadAt = now
                    self.lastRefresh = now
                    if self.refreshAgain { self.refresh() }
                }
            } catch {
                // Keep the last figures that were read successfully rather than showing zeros, and say so.
                StoreLog.failed("Refreshing usage history", error)
                let message = StoreLog.message(error)
                await MainActor.run {
                    self.refreshInFlight = false
                    if epoch == self.dataEpoch { self.refreshError = message }
                    if self.refreshAgain || epoch != self.dataEpoch { self.refresh() }
                }
            }
        }
    }

    /// Adds a job to the serial chain and returns its task.
    @discardableResult
    private func enqueueJob<T: Sendable>(_ body: @escaping @Sendable () async -> T) -> Task<T, Never> {
        let previous = jobs
        let task = Task.detached(priority: .utility) { () -> T in
            await previous?.value
            return await body()
        }
        jobs = Task.detached(priority: .utility) { _ = await task.value }
        return task
    }

    // MARK: - Alerts & reports

    /// Shows an alert once. The key is only stored after macOS accepted the notification (or NETORA decided not
    /// to show it because notifications are off), so a failed notification is not counted as delivered.
    private func deliver(_ alert: AlertCandidate, userInfo: [String: String] = [:]) {
        let key = alert.key
        guard !alertsInFlight.contains(key), !alertsHandled.contains(key) else { return }
        if let retry = alertRetryAfter[key], retry > Date() { return }
        do {
            if try store.alertWasSent(key) {
                remember(key)
                return
            }
        } catch {
            // Without being able to check, the alert could repeat every minute, so it is held back until reading works.
            StoreLog.failed("Checking whether a \(alert.category.rawValue) alert was already shown", error)
            return
        }
        guard settings.notificationsEnabled else {
            finish(alert, .suppressed(reason: "notifications are turned off in NETORA"))
            return
        }
        alertsInFlight.insert(key)
        NotificationService.shared.post(alert, userInfo: userInfo) { [weak self] outcome in
            guard let self else { return }
            self.alertsInFlight.remove(key)
            self.finish(alert, outcome)
        }
    }

    private func finish(_ alert: AlertCandidate, _ outcome: AlertOutcome) {
        NSLog("NETORA: %@ alert %@.", alert.category.rawValue, outcome.logLabel)
        guard outcome.recordsKey else {
            // Try again at the next check, but not more than once a minute.
            if alertRetryAfter.count > 200 { alertRetryAfter.removeAll() }
            alertRetryAfter[alert.key] = Date().addingTimeInterval(60)
            return
        }
        alertRetryAfter[alert.key] = nil
        remember(alert.key)
        do {
            try store.markAlertSent(alert.key)
        } catch {
            // It won't repeat while NETORA keeps running (remembered above), but may once after a restart.
            StoreLog.failed("Recording that a \(alert.category.rawValue) alert was handled", error)
        }
    }

    private func remember(_ key: String) {
        if alertsHandled.count >= 500 { alertsHandled.removeAll() }
        alertsHandled.insert(key)
    }

    func housekeeping() {
        let store = self.store
        let cal = calendar
        let prefs = settings.alertPrefs
        let schedule = settings.reportSchedule
        let retention = settings.retentionDays
        enqueueJob { [weak self] in
            let result = AppModel.runHousekeeping(store: store, calendar: cal, prefs: prefs, schedule: schedule, retention: retention)
            await self?.finishHousekeeping(result)
        }
    }

    private func finishHousekeeping(_ result: HousekeepingResult) {
        for (a, info) in result.alerts { deliver(a, userInfo: info) }
        var problems: [HousekeepingTask: String] = [:]
        for task in HousekeepingTask.allCases {
            if let reason = result.failures[task] {
                let runs = housekeepingFailureRuns[task, default: 0] + 1
                housekeepingFailureRuns[task] = runs
                if runs >= Self.housekeepingFailuresBeforeNotice { problems[task] = reason + " NETORA tries again every minute." }
            } else {
                housekeepingFailureRuns[task] = 0
            }
        }
        if problems != housekeepingProblems { housekeepingProblems = problems }
        refresh()
    }

    /// Scheduled reports, plan alerts, unusual-usage alerts and retention. Runs in the job chain, off the main thread.
    nonisolated private static func runHousekeeping(store: UsageStore, calendar cal: Calendar, prefs: AlertPreferences,
                                                    schedule: ReportSchedule, retention: Int) -> HousekeepingResult {
        let now = Date()
        var alerts: [(AlertCandidate, [String: String])] = []
        var failures: [HousekeepingTask: String] = [:]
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
            failures[.reports] = StoreLog.message(error)
        }

        // Plan alerts.
        do {
            let calc = PlanCalculator(store: store, calendar: cal)
            // Plans that can't be read are reported on the Data Plans page; the others are still checked.
            for plan in try store.loadPlans().plans where plan.isEnabled {
                let status = try calc.status(for: plan, now: now)
                if prefs.allowanceAlerts,
                   let a = try AlertEngine.allowance(status: status, thresholds: AlertEngine.thresholds(global: prefs.thresholds, plan: plan),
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
            failures[.planAlerts] = StoreLog.message(error)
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
                failures[.unusualUsage] = StoreLog.message(error)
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
                failures[.retention] = StoreLog.message(error)
            }
        }
        return HousekeepingResult(alerts: alerts, failures: failures)
    }

    // MARK: - Mutations

    /// Saves a plan. Returns true once it is committed; on failure the user is told and nothing changes.
    @discardableResult
    func savePlan(_ plan: DataPlan) -> Bool {
        do {
            try store.savePlan(plan, sort: plans.firstIndex { $0.id == plan.id } ?? plans.count)
        } catch {
            StoreLog.failed("Saving a data plan", error)
            actionError = ActionError(title: "Couldn't save “\(plan.name)”", message: StoreLog.message(error))
            return false
        }
        if settings.primaryPlanID.isEmpty { settings.primaryPlanID = plan.id.uuidString }
        refresh()
        housekeeping()
        return true
    }

    @discardableResult
    func deletePlan(_ plan: DataPlan) -> Bool {
        do {
            try store.deletePlan(id: plan.id)
        } catch {
            StoreLog.failed("Deleting a data plan", error)
            actionError = ActionError(title: "Couldn't delete “\(plan.name)”", message: StoreLog.message(error))
            return false
        }
        if settings.primaryPlanID == plan.id.uuidString { settings.primaryPlanID = "" }
        refresh()
        return true
    }

    @discardableResult
    func renameNetwork(_ id: String, to name: String) -> Bool {
        do {
            try store.renameNetwork(id: id, to: name)
        } catch {
            StoreLog.failed("Renaming a network", error)
            actionError = ActionError(title: "Couldn't rename the network", message: StoreLog.message(error))
            return false
        }
        refresh()
        return true
    }

    @discardableResult
    func deleteNetworkProfile(_ id: String) -> Bool {
        do {
            try store.deleteNetworkProfile(id: id)
        } catch {
            StoreLog.failed("Removing a network profile", error)
            actionError = ActionError(title: "Couldn't remove the network profile", message: StoreLog.message(error))
            return false
        }
        refresh()
        return true
    }

    /// True while the Mac is on this network: its name can't be forgotten then, because new traffic would bring it back.
    func isNetworkInUse(_ id: String) -> Bool {
        if networksInUse.contains(id) { return true }
        let c = connectivity
        return c.wifiAssociated && id == NetworkProfile.wifiID(ssid: c.ssid)
    }

    /// Removes the network's name from history, plans, saved reports and readings not yet saved.
    /// Runs after any report or alert job, and in order with sampling. Returns a message for the user if it failed.
    func forgetNetworkName(_ id: String) async -> String? {
        let monitor = self.monitor
        let error = await enqueueJob({ await monitor.forgetNetworkName(id: id) }).value
        refresh()
        return error.map(StoreLog.message)
    }

    /// Deletes all data. Waits for any running report or alert job, then deletes in order with sampling.
    /// Session totals, app lists and charts are only cleared once the deletion succeeded.
    /// Returns a message for the user if it failed.
    func deleteAllData() async -> String? {
        guard !isDeletingData else { return nil }
        isDeletingData = true
        defer { isDeletingData = false }
        let monitor = self.monitor
        if let error = await enqueueJob({ await monitor.deleteAllData() }).value {
            refresh()
            return StoreLog.message(error)
        }
        dataEpoch += 1
        history.removeAll()
        liveApps = []
        session = Totals()
        today = Totals()
        week = Totals()
        month = Totals()
        weekDays = []
        todayApps = []
        plans = []
        planStatuses = []
        networks = []
        heatmap = []
        alertsHandled.removeAll()
        alertRetryAfter.removeAll()
        do { try store.setMeta("firstLaunch", String(Date().timeIntervalSince1970)) } catch {
            StoreLog.failed("Recording the new tracking start date", error)
        }
        refresh()
        return nil
    }

    /// Saves pending readings, then builds the CSV off the main thread. Returns the file's data, or a message.
    func exportCSV(_ kind: HistoryExport) async -> (data: Data?, message: String?) {
        let saved = await monitor.flush()
        let store = self.store
        let result: Result<Data, Error> = await Task.detached(priority: .userInitiated) {
            do {
                let csv = kind == .usage ? try store.exportUsageCSV() : try store.exportAppUsageCSV()
                return .success(Data(csv.utf8))
            } catch {
                return .failure(error)
            }
        }.value
        refresh()
        switch result {
        case .success(let data):
            return (data, saved ? nil : "The last few seconds of usage couldn't be saved yet, so they aren't in this file.")
        case .failure(let error):
            StoreLog.failed(kind == .usage ? "Exporting usage history" : "Exporting app history", error)
            return (nil, StoreLog.message(error) + " Nothing was exported.")
        }
    }

    /// Saves pending readings, then refreshes the figures. Never blocks the main thread.
    func flushAndRefresh() {
        monitor.flush { [weak self] _ in self?.refresh() }
    }
}
