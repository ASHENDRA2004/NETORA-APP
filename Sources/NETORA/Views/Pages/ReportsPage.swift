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

    @Published var mode: Mode = .weekly { didSet { loadList() } }
    @Published var entries: [Entry] = []
    @Published var selectedID: String? { didSet { loadSelected() } }
    @Published var display: ReportDisplay?
    @Published var weekly: WeeklyReport?
    @Published var monthly: MonthlyReport?
    @Published var day = Date() { didSet { if mode == .daily { loadSelected() } } }
    @Published var customStart = Calendar.current.date(byAdding: .day, value: -13, to: Date())!
    @Published var customEnd = Date()
    @Published var loading = false
    weak var model: AppModel?

    func loadList() {
        guard let model else { return }
        let store = model.store
        let cal = model.calendar
        let now = Date()
        let mode = self.mode
        display = nil
        weekly = nil
        monthly = nil
        guard mode == .weekly || mode == .monthly else {
            entries = []
            selectedID = nil
            loadSelected()
            return
        }
        Task.detached(priority: .userInitiated) {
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
                    self.entries = result
                    let pending = model.pendingReportID
                    if let pending, result.contains(where: { $0.id == pending }) {
                        self.selectedID = pending
                        model.pendingReportID = nil
                    } else if self.selectedID == nil || !result.contains(where: { $0.id == self.selectedID }) {
                        self.selectedID = result.first?.id
                    } else {
                        self.loadSelected()
                    }
                }
            } catch {
                // Keep the list that was last read successfully.
                StoreLog.failed("Loading the list of reports", error)
            }
        }
    }

    func loadSelected() {
        guard let model else { return }
        let store = model.store
        let cal = model.calendar
        let now = Date()
        let mode = self.mode
        let entry = entries.first { $0.id == selectedID }
        let day = self.day
        let custom = DateInterval(start: cal.startOfDay(for: customStart), end: cal.dayInterval(containing: max(customEnd, customStart)).end)
        loading = true
        Task.detached(priority: .userInitiated) {
            do {
                let builder = ReportBuilder(store: store, calendar: cal)
                var display: ReportDisplay?
                var weekly: WeeklyReport?
                var monthly: MonthlyReport?
                switch mode {
                case .weekly:
                    if let entry {
                        if entry.stored, let r = try store.reports().first(where: { $0.id == entry.id }),
                           let w = try? ReportExporter.decoder().decode(WeeklyReport.self, from: r.json) {
                            weekly = w
                        } else {
                            weekly = try builder.weekly(for: entry.interval, now: now)
                        }
                        display = ReportDisplay(weekly: weekly!, title: "Weekly Report")
                    }
                case .monthly:
                    if let entry {
                        if entry.stored, let r = try store.reports().first(where: { $0.id == entry.id }),
                           let m = try? ReportExporter.decoder().decode(MonthlyReport.self, from: r.json) {
                            monthly = m
                        } else {
                            monthly = try builder.monthly(for: entry.interval, now: now)
                        }
                        display = ReportDisplay(monthly: monthly!, title: "Monthly Report")
                    }
                case .daily:
                    let interval = cal.dayInterval(containing: day)
                    let r = try builder.weekly(for: interval, now: now, id: "daily-" + Fmt.date.string(from: day))
                    weekly = r
                    var d = ReportDisplay(weekly: r, title: "Daily Report", previousLabel: "previous day")
                    d.hourly = Aggregator.hourly(rows: try store.bucketRows(in: interval), calendar: cal)
                    d.highestDay = nil
                    d.lowestDay = nil
                    d.trend = nil
                    display = d
                case .custom:
                    let r = try builder.weekly(for: custom, now: now, id: "custom-" + Fmt.date.string(from: custom.start))
                    weekly = r
                    display = ReportDisplay(weekly: r, title: "Usage Report", previousLabel: "previous \(cal.dayStarts(in: custom).count) days")
                }
                let (d, w, m) = (display, weekly, monthly)
                await MainActor.run {
                    self.display = d
                    self.weekly = w
                    self.monthly = m
                    self.loading = false
                }
            } catch {
                // Keep the report that was last shown rather than an empty one.
                StoreLog.failed("Loading the report", error)
                await MainActor.run { self.loading = false }
            }
        }
    }

    var fileBaseName: String {
        guard let d = display else { return "NETORA Report" }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return "NETORA \(d.title) \(f.string(from: d.interval.start))"
    }

    func exportCSV() {
        guard let model else { return }
        let csv: String
        if let m = monthly, mode == .monthly { csv = ReportExporter.csv(m, calendar: model.calendar) }
        else if let w = weekly { csv = ReportExporter.csv(w, calendar: model.calendar) }
        else { return }
        ExportService.save(data: Data(csv.utf8), suggestedName: fileBaseName + ".csv", type: .commaSeparatedText)
    }

    func exportJSON() {
        let data: Data?
        if let m = monthly, mode == .monthly { data = try? ReportExporter.json(m) }
        else if let w = weekly { data = try? ReportExporter.json(w) }
        else { data = nil }
        if let data { ExportService.save(data: data, suggestedName: fileBaseName + ".json", type: .json) }
    }

    func exportPDF(unit: UnitStyle) {
        guard let d = display else { return }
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
                .disabled(vm.display == nil)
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
                    Card(vm.display.map { "\($0.title) · \(Fmt.range($0.interval))" } ?? "Report", symbol: "doc.richtext",
                         trailing: vm.loading ? AnyView(ProgressView().controlSize(.small)) : nil) {
                        if let d = vm.display {
                            ReportContentView(report: d, unit: settings.unitStyle)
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
