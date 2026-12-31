import SwiftUI
import UniformTypeIdentifiers
import NetoraCore

@MainActor
final class ReportsViewModel: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case weekly = "Weekly", monthly = "Monthly", daily = "Daily", custom = "Custom Range"
        var id: String { rawValue }
    }

    struct Entry: Identifiable, Hashable {
        var id: String
        var title: String
        var subtitle: String
        var interval: DateInterval
        var stored: Bool
    }

    /// The report on screen, kept together with the data it was built from so exports always match the display.
    enum Loaded {
        case weekly(WeeklyReport, ReportPeriod, ReportDisplay)
        case monthly(MonthlyReport, ReportDisplay)

        var display: ReportDisplay {
            switch self {
            case .weekly(_, _, let d), .monthly(_, let d): return d
            }
        }
    }

    /// A saved report that couldn't be shown as saved. The user decides whether to rebuild it from current data.
    struct SavedReportProblem: Equatable {
        var entryID: String
        var message: String
    }

    @Published var mode: Mode = .weekly { didSet { if mode != oldValue { loadList() } } }
    @Published var entries: [Entry] = []
    @Published var selectedID: String? { didSet { if selectedID != oldValue { loadSelected() } } }
    @Published private(set) var loaded: Loaded?
    @Published private(set) var loading = false
    /// Plain-language message when the report or list could not be read.
    @Published private(set) var loadError: String?
    @Published private(set) var savedReportProblem: SavedReportProblem?
    @Published var day = Date() { didSet { if mode == .daily { loadSelected() } } }
    @Published var customStart = Calendar.current.date(byAdding: .day, value: -13, to: Date())!
    @Published var customEnd = Date()
    weak var model: AppModel?

    private var listRequests = LatestRequest()
    private var reportRequests = LatestRequest()
    private var listTask: Task<Void, Never>?
    private var reportTask: Task<Void, Never>?
    private var loadedKey: String?

    var display: ReportDisplay? { loaded?.display }
    /// Export only what is on screen, and never while a different report is still loading.
    var canExport: Bool { loaded != nil && !loading }

    func loadList() {
        guard let model else { return }
        let store = model.store
        let cal = model.calendar
        let now = Date()
        let mode = self.mode
        listTask?.cancel()
        let ticket = listRequests.begin()
        // Anything still loading belongs to the previous mode.
        reportTask?.cancel()
        reportRequests.invalidate()
        loaded = nil
        loadedKey = nil
        loadError = nil
        savedReportProblem = nil
        loading = false
        guard mode == .weekly || mode == .monthly else {
            entries = []
            if selectedID == nil { loadSelected() } else { selectedID = nil } // didSet loads
            return
        }
        listTask = Task.detached(priority: .userInitiated) {
            do {
                var list: [Entry] = []
                if mode == .weekly {
                    let current = cal.weekInterval(containing: now)
                    list.append(Entry(id: "live-week", title: "This week (so far)", subtitle: Fmt.range(current), interval: current, stored: false))
                    for r in try store.reports(kind: ReportKind.weekly.rawValue) {
                        let i = DateInterval(start: r.periodStart, end: r.periodEnd)
                        list.append(Entry(id: r.id, title: "Week of " + Fmt.date.string(from: r.periodStart), subtitle: Fmt.range(i), interval: i, stored: true))
                    }
                    let prev = cal.weekInterval(containing: current.start.addingTimeInterval(-1))
                    if !list.contains(where: { $0.id == ReportBuilder.weeklyID(start: prev.start, calendar: cal) }) {
                        list.insert(Entry(id: "live-prevweek", title: "Last week", subtitle: Fmt.range(prev) + " · not yet generated", interval: prev, stored: false), at: 1)
                    }
                } else {
                    let current = cal.monthInterval(containing: now)
                    list.append(Entry(id: "live-month", title: Fmt.month.string(from: now) + " (so far)", subtitle: "In progress", interval: current, stored: false))
                    for r in try store.reports(kind: ReportKind.monthly.rawValue) {
                        list.append(Entry(id: r.id, title: Fmt.month.string(from: r.periodStart), subtitle: "Generated " + Fmt.date.string(from: r.generatedAt),
                                          interval: DateInterval(start: r.periodStart, end: r.periodEnd), stored: true))
                    }
                    let prev = cal.monthInterval(containing: current.start.addingTimeInterval(-1))
                    if !list.contains(where: { $0.id == ReportBuilder.monthlyID(start: prev.start, calendar: cal) }) {
                        list.insert(Entry(id: "live-prevmonth", title: Fmt.month.string(from: prev.start), subtitle: "Not yet generated", interval: prev, stored: false), at: 1)
                    }
                }
                let result = list
                await MainActor.run {
                    guard self.listRequests.isCurrent(ticket) else { return }
                    self.entries = result
                    let pending = model.pendingReportID
                    let previous = self.selectedID
                    if let pending, result.contains(where: { $0.id == pending }) {
                        self.selectedID = pending
                        model.pendingReportID = nil
                    } else if previous == nil || !result.contains(where: { $0.id == previous }) {
                        self.selectedID = result.first?.id
                    }
                    // Same selection as before (didSet doesn't fire): load it again for the new list.
                    if self.selectedID == previous { self.loadSelected() }
                }
            } catch {
                StoreLog.failed("Loading the list of reports", error)
                let message = (error as? LocalizedError)?.errorDescription ?? "NETORA couldn’t read your saved reports."
                await MainActor.run {
                    guard self.listRequests.isCurrent(ticket) else { return }
                    // Keep the list that was last read successfully.
                    self.loadError = message
                }
            }
        }
    }

    /// Loads the selected report. A saved report is shown as saved; if its copy can't be used, the problem is
    /// shown and nothing is rebuilt unless `rebuild` is true (the user asked for it).
    func loadSelected(rebuild: Bool = false) {
        guard let model else { return }
        let store = model.store
        let cal = model.calendar
        let now = Date()
        let mode = self.mode
        let entry = entries.first { $0.id == selectedID }
        let day = self.day
        let custom = DateInterval(start: cal.startOfDay(for: customStart), end: cal.dayInterval(containing: max(customEnd, customStart)).end)
        // What is being loaded. A report for something else is cleared at once, so it is never shown
        // (or exported) under the new selection; reloading the same report keeps it on screen meanwhile.
        let key: String
        switch mode {
        case .weekly, .monthly: key = "\(mode.rawValue)|\(entry?.id ?? "-")"
        case .daily: key = "daily|\(cal.startOfDay(for: day).timeIntervalSince1970)"
        case .custom: key = "custom|\(custom.start.timeIntervalSince1970)|\(custom.end.timeIntervalSince1970)"
        }
        if key != loadedKey { loaded = nil }
        reportTask?.cancel()
        let ticket = reportRequests.begin()
        loading = true
        loadError = nil
        savedReportProblem = nil
        reportTask = Task.detached(priority: .userInitiated) {
            enum Outcome {
                case loaded(Loaded?)
                case savedProblem(SavedReportProblem)
            }
            func publish(_ outcome: Outcome) async {
                await MainActor.run {
                    guard self.reportRequests.isCurrent(ticket) else { return }
                    switch outcome {
                    case .loaded(let l): self.loaded = l
                    case .savedProblem(let p):
                        self.loaded = nil
                        self.savedReportProblem = p
                    }
                    self.loadedKey = key
                    self.loading = false
                }
            }
            do {
                let builder = ReportBuilder(store: store, calendar: cal)
                switch mode {
                case .weekly:
                    guard let entry else { await publish(.loaded(nil)); return }
                    if entry.stored && !rebuild {
                        do {
                            let w = try SavedReport.weekly(try store.report(id: entry.id))
                            await publish(.loaded(.weekly(w, .weekly, ReportDisplay(weekly: w, period: .weekly, source: .saved))))
                        } catch let e as SavedReportError {
                            StoreLog.failed("Opening the saved report \(entry.id)", e)
                            await publish(.savedProblem(SavedReportProblem(entryID: entry.id, message: e.errorDescription ?? "")))
                        }
                    } else {
                        let w = try builder.weekly(for: entry.interval, now: now)
                        let source: ReportDisplay.Source = entry.stored ? .rebuilt(at: now) : .live
                        await publish(.loaded(.weekly(w, .weekly, ReportDisplay(weekly: w, period: .weekly, source: source))))
                    }
                case .monthly:
                    guard let entry else { await publish(.loaded(nil)); return }
                    if entry.stored && !rebuild {
                        do {
                            let m = try SavedReport.monthly(try store.report(id: entry.id))
                            await publish(.loaded(.monthly(m, ReportDisplay(monthly: m, source: .saved))))
                        } catch let e as SavedReportError {
                            StoreLog.failed("Opening the saved report \(entry.id)", e)
                            await publish(.savedProblem(SavedReportProblem(entryID: entry.id, message: e.errorDescription ?? "")))
                        }
                    } else {
                        let m = try builder.monthly(for: entry.interval, now: now)
                        let source: ReportDisplay.Source = entry.stored ? .rebuilt(at: now) : .live
                        await publish(.loaded(.monthly(m, ReportDisplay(monthly: m, source: source))))
                    }
                case .daily:
                    let interval = cal.dayInterval(containing: day)
                    let r = try builder.weekly(for: interval, now: now, id: "daily-" + Fmt.date.string(from: day))
                    var d = ReportDisplay(weekly: r, period: .daily, source: .live)
                    d.hourly = Aggregator.hourly(rows: try store.bucketRows(in: DateInterval(start: interval.start, end: max(interval.start, min(interval.end, now)))),
                                                 calendar: cal)
                    d.highestDay = nil
                    d.lowestDay = nil
                    d.trend = nil
                    await publish(.loaded(.weekly(r, .daily, d)))
                case .custom:
                    let period = ReportPeriod.custom(days: cal.dayStarts(in: custom).count)
                    let r = try builder.weekly(for: custom, now: now, id: "custom-" + Fmt.date.string(from: custom.start))
                    await publish(.loaded(.weekly(r, period, ReportDisplay(weekly: r, period: period, source: .live))))
                }
            } catch {
                StoreLog.failed("Loading the report", error)
                let message = (error as? LocalizedError)?.errorDescription ?? "NETORA couldn’t build this report."
                await MainActor.run {
                    guard self.reportRequests.isCurrent(ticket) else { return }
                    // Keep the report that was last shown rather than an empty one, and say why it didn't change.
                    self.loadError = message
                    self.loading = false
                }
            }
        }
    }

    var fileBaseName: String {
        guard let d = display else { return "NETORA Report" }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return "NETORA \(d.title)\(d.source == .saved || d.source == .live ? "" : " (rebuilt)") \(f.string(from: d.interval.start))"
    }

    func exportCSV() {
        guard let model, canExport, let loaded else { return }
        let csv: String
        switch loaded {
        case .weekly(let w, let period, _): csv = ReportExporter.csv(w, period: period, calendar: model.calendar)
        case .monthly(let m, _): csv = ReportExporter.csv(m, calendar: model.calendar)
        }
        ExportService.save(data: Data(csv.utf8), suggestedName: fileBaseName + ".csv", type: .commaSeparatedText)
    }

    func exportJSON() {
        guard canExport, let loaded else { return }
        let data: Data
        do {
            switch loaded {
            case .weekly(let w, _, _): data = try ReportExporter.json(w)
            case .monthly(let m, _): data = try ReportExporter.json(m)
            }
        } catch {
            StoreLog.failed("Preparing the JSON export", error)
            ExportService.presentError(NSError(domain: "NETORA", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "NETORA couldn’t prepare the JSON file.",
                NSLocalizedRecoverySuggestionErrorKey: "Nothing was saved. Try exporting again, or choose CSV or PDF."]))
            return
        }
        ExportService.save(data: data, suggestedName: fileBaseName + ".json", type: .json)
    }

    func exportPDF(unit: UnitStyle) {
        guard canExport, let d = display else { return }
        ExportService.savePDF(report: d, unit: unit, suggestedName: fileBaseName + ".pdf")
    }
}

struct ReportsPage: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var settings: SettingsStore
    @StateObject private var vm = ReportsViewModel()

    var body: some View {
        PageScroll {
            HStack(alignment: .bottom) {
                PageHeader(title: "Reports", subtitle: scheduleText)
                Menu {
                    Button("PDF…") { vm.exportPDF(unit: settings.unitStyle) }
                    Button("CSV…") { vm.exportCSV() }
                    Button("JSON…") { vm.exportJSON() }
                } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .menuStyle(.borderedButton)
                .frame(width: 110)
                .disabled(!vm.canExport)
            }

            if let problem = model.housekeepingProblems[.reports] {
                NoticeBanner(symbol: "exclamationmark.triangle", text: HousekeepingTask.reports.failureSummary + " " + problem)
            }

            if let error = vm.loadError {
                NoticeBanner(symbol: "exclamationmark.triangle", text: error + (vm.display == nil ? "" : " The report below is the last one that loaded."))
            }

            Picker("Report type", selection: $vm.mode) {
                ForEach(ReportsViewModel.Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 480)

            HStack(alignment: .top, spacing: 14) {
                if vm.mode == .weekly || vm.mode == .monthly {
                    Card("Reports", symbol: "tray.full") {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(vm.entries) { e in
                                Button { vm.selectedID = e.id } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 4) {
                                            Text(e.title).font(.system(size: 12, weight: .medium))
                                            if e.stored { Image(systemName: "checkmark.seal").font(.system(size: 9)).foregroundStyle(.secondary) }
                                        }
                                        Text(e.subtitle).font(.system(size: 10)).foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                                    .background(vm.selectedID == e.id ? Color.primary.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(width: 240)
                }

                VStack(alignment: .leading, spacing: 14) {
                    if vm.mode == .daily {
                        DatePicker("Day", selection: $vm.day, in: ...Date(), displayedComponents: .date).frame(width: 220)
                    }
                    if vm.mode == .custom {
                        HStack {
                            DatePicker("From", selection: $vm.customStart, displayedComponents: .date)
                            DatePicker("To", selection: $vm.customEnd, in: vm.customStart..., displayedComponents: .date)
                            Button("Build report") { vm.loadSelected() }
                        }
                        .frame(maxWidth: 560)
                    }
                    Card(vm.display.map { "\($0.fullTitle) · \(Fmt.range($0.interval))" } ?? "Report", symbol: "doc.richtext",
                         trailing: vm.loading ? AnyView(ProgressView().controlSize(.small)) : nil) {
                        if let problem = vm.savedReportProblem {
                            VStack(alignment: .leading, spacing: 10) {
                                NoticeBanner(symbol: "exclamationmark.triangle", text: problem.message)
                                Text("You can rebuild this report from the usage history NETORA has now. The rebuilt report is labelled as rebuilt and may differ from the original.")
                                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                Button("Rebuild from current data") { vm.loadSelected(rebuild: true) }
                            }
                        } else if let d = vm.display {
                            ReportContentView(report: d, unit: settings.unitStyle)
                        } else if vm.loading {
                            EmptyStateView(symbol: "hourglass", title: "Loading report…", message: "Reading your usage history.")
                        } else {
                            EmptyStateView(symbol: "doc.text.magnifyingglass", title: "No report selected", message: "Choose a report or a period.")
                        }
                    }
                }
            }
        }
        .onAppear { vm.model = model; vm.loadList() }
        .onChange(of: model.pendingReportID) { id in if id != nil { vm.mode = id!.hasPrefix("monthly") ? .monthly : .weekly; vm.loadList() } }
    }

    private var scheduleText: String {
        let s = settings.reportSchedule
        let day = Calendar.current.weekdaySymbols[(s.weekday - 1 + 7) % 7]
        return s.weeklyEnabled
            ? "Weekly reports are generated every \(day) at \(String(format: "%02d:%02d", s.hour, s.minute)) for the previous Monday–Sunday. Missed reports are created at next launch or wake."
            : "Automatic weekly reports are off."
    }
}
