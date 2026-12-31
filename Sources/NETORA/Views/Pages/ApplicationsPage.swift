import SwiftUI
import Charts
import NetoraCore

@MainActor
final class ApplicationsViewModel: ObservableObject {
    enum SortKey: String, CaseIterable, Identifiable {
        case total = "Total", download = "Download", upload = "Upload", name = "Name"
        var id: String { rawValue }
    }

    @Published var option: PeriodOption = .today { didSet { load() } }
    @Published var customStart = Calendar.current.date(byAdding: .day, value: -7, to: Date())! { didSet { if option == .custom { load() } } }
    @Published var customEnd = Date() { didSet { if option == .custom { load() } } }
    @Published var sort: SortKey = .total
    @Published var search = ""
    @Published var showSystem = true
    @Published private(set) var apps: [AppUsage] = []
    @Published private(set) var interfaceTotal = Totals()
    @Published private(set) var interval = DateInterval()
    @Published var selected: AppUsage? { didSet { loadHistory() } }
    @Published private(set) var history: [DayUsage] = []
    @Published private(set) var loading = false

    weak var model: AppModel?

    var attributed: UInt64 { apps.reduce(0) { $0 + $1.total } }
    var unattributed: UInt64 { interfaceTotal.total.minusClamped(attributed) }

    var visible: [AppUsage] {
        var list = apps.filter { showSystem || !$0.app.isSystem }
        if !search.isEmpty { list = list.filter { $0.app.displayName.localizedCaseInsensitiveContains(search) } }
        switch sort {
        case .total: list.sort { $0.total > $1.total }
        case .download: list.sort { $0.rxBytes > $1.rxBytes }
        case .upload: list.sort { $0.txBytes > $1.txBytes }
        case .name: list.sort { $0.app.displayName.localizedCaseInsensitiveCompare($1.app.displayName) == .orderedAscending }
        }
        return list
    }

    func load() {
        guard let model else { return }
        let store = model.store
        let cal = model.calendar
        let custom = DateInterval(start: cal.startOfDay(for: customStart), end: cal.dayInterval(containing: max(customEnd, customStart)).end)
        let firstRecord: Date?
        do {
            firstRecord = try store.earliestRecord()
        } catch {
            StoreLog.failed("Loading app usage", error)
            return
        }
        let period = option.period(sessionStart: model.sessionStart, firstRecord: firstRecord, custom: custom)
        let interval = period.interval(now: Date(), calendar: cal)
        loading = true
        Task.detached(priority: .userInitiated) {
            do {
                let apps = try store.appTotals(in: interval)
                let totals = try store.totals(in: interval)
                await MainActor.run {
                    self.interval = interval
                    self.apps = apps
                    self.interfaceTotal = totals
                    self.loading = false
                    if let s = self.selected { self.selected = apps.first { $0.id == s.id } }
                }
            } catch {
                // Keep the list that was last read successfully.
                StoreLog.failed("Loading app usage", error)
                await MainActor.run { self.loading = false }
            }
        }
    }

    private func loadHistory() {
        guard let model, let app = selected else { history = []; return }
        let store = model.store
        let cal = model.calendar
        var range = interval
        if cal.dayStarts(in: range).count < 7 { range = UsagePeriod.last7Days.interval(now: Date(), calendar: cal) }
        Task.detached(priority: .userInitiated) {
            do {
                let rows = try store.appRows(appID: app.app.id, in: range)
                let days = Aggregator.daily(rows: rows, coverage: [:], interval: range, calendar: cal)
                await MainActor.run { self.history = days }
            } catch {
                StoreLog.failed("Loading the app's usage history", error)
            }
        }
    }
}

struct ApplicationsPage: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var settings: SettingsStore
    @StateObject private var vm = ApplicationsViewModel()

    var body: some View {
        PageScroll {
            HStack(alignment: .bottom) {
                PageHeader(title: "Applications", subtitle: Fmt.range(vm.interval))
                PeriodPicker(option: $vm.option, customStart: $vm.customStart, customEnd: $vm.customEnd)
            }

            if !settings.perAppMonitoring {
                NoticeBanner(symbol: "app.dashed", text: "Per-app monitoring is turned off — only previously recorded app data is shown.")
            }

            HStack(alignment: .top, spacing: 14) {
                Card("Share of attributed traffic", symbol: "chart.pie") {
                    if vm.apps.isEmpty {
                        EmptyStateView(symbol: "app.dashed", title: "No application data", message: "Nothing was attributed to apps in this period.")
                    } else {
                        DonutChart(slices: slices, centerTitle: settings.bytes(vm.attributed), centerCaption: "attributed")
                    }
                }
                Card("Attribution", symbol: "checkmark.seal") {
                    VStack(alignment: .leading, spacing: 10) {
                        StatValue(value: settings.bytes(vm.interfaceTotal.total), caption: "Measured on network interfaces", size: 20)
                        StatValue(value: settings.bytes(vm.attributed), caption: "Attributed to applications", size: 16)
                        StatValue(value: settings.bytes(vm.unattributed), caption: "Unattributed", size: 16)
                        Text("Unattributed traffic includes processes that ended between samples, kernel/system traffic and anything recorded while per-app monitoring was off.")
                            .font(.system(size: 10)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(width: 300)
            }

            Card("All applications", symbol: "list.bullet") {
                HStack {
                    TextField("Search applications", text: $vm.search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                    Picker("Sort", selection: $vm.sort) { ForEach(ApplicationsViewModel.SortKey.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).frame(width: 300)
                    Toggle("System services", isOn: $vm.showSystem).toggleStyle(.checkbox)
                    Spacer()
                    if vm.loading { ProgressView().controlSize(.small) }
                }
                appsTable
            }

            if let app = vm.selected {
                Card("\(app.app.displayName) — daily usage", symbol: "chart.bar.xaxis") {
                    HStack(spacing: 24) {
                        StatValue(value: settings.bytes(app.total), caption: "Total in period", size: 18)
                        StatValue(value: settings.bytes(app.rxBytes), caption: "Downloaded", size: 18)
                        StatValue(value: settings.bytes(app.txBytes), caption: "Uploaded", size: 18)
                        if let live = model.liveApps.first(where: { $0.id == app.id }) {
                            StatValue(value: "↓ \(settings.rate(live.downloadRate))", caption: "Now", size: 18)
                        }
                        Spacer()
                        Button("Close") { vm.selected = nil }
                    }
                    DailyUsageChart(days: vm.history, unit: settings.unitStyle, height: 180)
                    if let path = app.app.bundlePath ?? (app.app.id.hasPrefix("proc:") ? String(app.app.id.dropFirst(5)) : nil) {
                        Text(path).font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary).textSelection(.enabled)
                    }
                }
            }
        }
        .onAppear {
            vm.model = model
            vm.load()
        }
        .onChange(of: model.lastRefresh) { _ in vm.load() }
    }

    private var slices: [DonutChart.Slice] {
        let top = vm.apps.prefix(6)
        var s = top.map { DonutChart.Slice(id: $0.id, label: $0.app.displayName, value: Double($0.total)) }
        let rest = vm.apps.dropFirst(6).reduce(0) { $0 + $1.total }
        if rest > 0 { s.append(.init(id: "others", label: "Others", value: Double(rest))) }
        return s
    }

    private var appsTable: some View {
        let list = vm.visible
        let total = Double(max(vm.interfaceTotal.total, vm.attributed, 1))
        return VStack(spacing: 0) {
            HStack {
                Text("Application").frame(maxWidth: .infinity, alignment: .leading)
                Text("Downloaded").frame(width: 100, alignment: .trailing)
                Text("Uploaded").frame(width: 100, alignment: .trailing)
                Text("Total").frame(width: 100, alignment: .trailing)
                Text("Share").frame(width: 120, alignment: .trailing)
                Text("Now").frame(width: 90, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).padding(.vertical, 6)
            ForEach(list) { a in
                row(a, share: Double(a.total) / total)
            }
            if vm.unattributed > 0 && vm.search.isEmpty {
                row(AppUsage(app: .unattributed, rxBytes: 0, txBytes: 0), share: Double(vm.unattributed) / total, totalOverride: vm.unattributed)
                    .foregroundStyle(.secondary)
            }
            if list.isEmpty && !vm.loading {
                EmptyStateView(symbol: "magnifyingglass", title: "No matching applications", message: "Try another period or search term.")
            }
        }
    }

    private func row(_ a: AppUsage, share: Double, totalOverride: UInt64? = nil) -> some View {
        let live = model.liveApps.first { $0.id == a.id }
        return Button {
            if a.app.id != AppIdentity.unattributed.id { vm.selected = a }
        } label: {
            HStack {
                HStack(spacing: 8) {
                    AppIconView(app: a.app, size: 20)
                    Text(a.app.displayName).lineLimit(1)
                    if a.app.isSystem && a.app.id != AppIdentity.unattributed.id { Pill(text: "System") }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(totalOverride == nil ? settings.bytes(a.rxBytes) : "—").frame(width: 100, alignment: .trailing)
                Text(totalOverride == nil ? settings.bytes(a.txBytes) : "—").frame(width: 100, alignment: .trailing).foregroundStyle(.secondary)
                Text(settings.bytes(totalOverride ?? a.total)).fontWeight(.medium).frame(width: 100, alignment: .trailing)
                HStack(spacing: 6) {
                    UsageBar(fraction: share, height: 4).frame(width: 60)
                    Text(Fmt.percent(share, digits: 1)).frame(width: 46, alignment: .trailing)
                }
                .frame(width: 120, alignment: .trailing)
                Text(live.map { "↓ " + ByteFormatter.compactRate($0.downloadRate, style: settings.unitStyle) } ?? "").frame(width: 90, alignment: .trailing)
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 11.5)).monospacedDigit()
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(vm.selected?.id == a.id ? Color.primary.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }
}
