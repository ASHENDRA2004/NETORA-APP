import SwiftUI
import NetoraCore

struct NetworkStats: Identifiable, Equatable {
    var profile: NetworkProfile
    var today: Totals
    var week: Totals
    var month: Totals
    var id: String { profile.id }
}

/// A network whose name the user is about to forget: one in the list, or one whose profile was removed.
struct ForgetTarget: Identifiable, Equatable {
    var id: String
    var name: String
}

/// A network ID that still has usage history but no profile ("Remove profile" was used). Its ID can still contain
/// the network's name, so it can be forgotten from here.
struct RemovedNetwork: Identifiable, Equatable {
    var id: String
    var name: String
}

@MainActor
final class NetworksViewModel: ObservableObject {
    @Published var stats: [NetworkStats] = []
    @Published var selectedID: String? { didSet { if selectedID != oldValue { loadDetail() } } }
    @Published private(set) var detailDays: [DayUsage] = []
    /// The network `detailDays` belongs to; the chart is shown only when it matches the selection.
    @Published private(set) var detailID: String?
    @Published var unattributedMonth = Totals()
    @Published private(set) var removedNetworks: [RemovedNetwork] = []
    /// Plain-language message when the latest figures couldn't be read (the last good ones stay on screen).
    @Published private(set) var loadError: String?
    weak var model: AppModel?

    private var statsRequests = LatestRequest()
    private var detailRequests = LatestRequest()
    private var statsTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?

    func load() {
        guard let model else { return }
        let store = model.store
        let cal = model.calendar
        let now = Date()
        statsTask?.cancel()
        let ticket = statsRequests.begin()
        statsTask = Task.detached(priority: .userInitiated) {
            let today = cal.dayInterval(containing: now)
            let week = cal.weekInterval(containing: now)
            let month = cal.monthInterval(containing: now)
            do {
                let stats = try store.networks().map { p in
                    NetworkStats(profile: p,
                                 today: try store.totals(in: today, networkIDs: [p.id]),
                                 week: try store.totals(in: week, networkIDs: [p.id]),
                                 month: try store.totals(in: month, networkIDs: [p.id]))
                }
                let unattributed = try store.totals(in: month, networkIDs: [NetworkProfile.unattributedID])
                let removed = try store.networkIDsWithoutProfile().map {
                    RemovedNetwork(id: $0, name: NetworkProfile.nameForRemovedNetwork(id: $0))
                }
                await MainActor.run {
                    guard self.statsRequests.isCurrent(ticket) else { return }
                    self.stats = stats
                    self.removedNetworks = removed
                    self.unattributedMonth = unattributed
                    self.loadError = nil
                    let previous = self.selectedID
                    if previous == nil || !stats.contains(where: { $0.id == previous }) {
                        // Nothing selected yet, or the selected network was removed or forgotten.
                        self.selectedID = stats.first?.id
                    }
                    // Same network still selected (didSet doesn't fire): refresh its history too.
                    if self.selectedID == previous { self.loadDetail() }
                }
            } catch {
                StoreLog.failed("Loading your networks", error)
                let message = StoreLog.message(error)
                await MainActor.run {
                    guard self.statsRequests.isCurrent(ticket) else { return }
                    // Keep the figures that were last read successfully, and say they may be out of date.
                    self.loadError = message
                }
            }
        }
    }

    private func loadDetail() {
        detailTask?.cancel()
        let ticket = detailRequests.begin()
        guard let model, let id = selectedID else {
            detailDays = []
            detailID = nil
            return
        }
        let store = model.store
        let cal = model.calendar
        detailTask = Task.detached(priority: .userInitiated) {
            let range = UsagePeriod.last30Days.interval(now: Date(), calendar: cal)
            do {
                let days = try store.daily(in: range, calendar: cal, networkIDs: [id])
                await MainActor.run {
                    guard self.detailRequests.isCurrent(ticket) else { return }
                    self.detailDays = days
                    self.detailID = id
                }
            } catch {
                StoreLog.failed("Loading the network's usage history", error)
                let message = StoreLog.message(error)
                await MainActor.run {
                    guard self.detailRequests.isCurrent(ticket) else { return }
                    self.loadError = message
                }
            }
        }
    }
}

struct NetworksPage: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var settings: SettingsStore
    @StateObject private var vm = NetworksViewModel()
    @State private var renaming: NetworkProfile?
    @State private var newName = ""
    @State private var removing: NetworkProfile?
    @State private var forgetting: ForgetTarget?
    @State private var forgetError: String?
    @State private var isForgetting = false

    private static let inUseExplanation = "You're connected to this network. Disconnect from it first, then forget its name."

    var body: some View {
        PageScroll {
            PageHeader(title: "Networks", subtitle: "Usage is assigned to a network only when macOS identifies it for the interface that carried the traffic.")

            if model.connectivity.wifiAssociated && !model.connectivity.locationAuthorized {
                Card("Wi‑Fi names", symbol: "location") {
                    Text("macOS only reveals the Wi‑Fi network name (SSID) to apps with Location Services permission. NETORA uses it solely to tell your networks apart; it never reads or stores your location.")
                        .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Allow Wi‑Fi name access") { model.network.requestSSIDAccess() }
                        Button("Open Location Services settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
                        }
                        .buttonStyle(.link)
                    }
                    Text("Until then, Wi‑Fi traffic is recorded as “Wi‑Fi (name hidden)”.").font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
            }

            if let error = vm.loadError {
                NoticeBanner(symbol: "exclamationmark.triangle", text: error + " The figures shown may be out of date.")
            }

            if vm.stats.isEmpty {
                Card { EmptyStateView(symbol: "wifi", title: "No networks yet", message: "Networks appear after NETORA records traffic on them (first save ≈ 30 s).") }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14)], spacing: 14) {
                    ForEach(vm.stats) { s in networkCard(s) }
                }
            }

            if vm.unattributedMonth.total > 0 {
                NoticeBanner(symbol: "questionmark.circle", text: "\(settings.bytes(vm.unattributedMonth.total)) this month was measured across a gap (sleep, app restart or a network switch mid-sample) and is not assigned to any network. It still counts toward totals and all-network plans.")
            }

            if !vm.removedNetworks.isEmpty { removedNetworksCard }

            if let id = vm.selectedID, let s = vm.stats.first(where: { $0.id == id }) {
                Card("\(s.profile.displayName) — last 30 days", symbol: "chart.bar") {
                    if vm.detailID == id {
                        DailyUsageChart(days: vm.detailDays, unit: settings.unitStyle, height: 200, labelFormat: DateFormatter.netora("d MMM"))
                    } else {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 200)
                    }
                    let plans = model.plans.filter { !$0.appliesToAllNetworks && $0.networkIDs.contains(id) }
                    HStack {
                        Text(plans.isEmpty ? "No data plan is linked to this network." : "Plans: " + plans.map(\.name).joined(separator: ", "))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Manage data plans") { model.page = .plans }.buttonStyle(.link)
                    }
                }
            }
        }
        .onAppear { vm.model = model; vm.load() }
        .onChange(of: model.lastRefresh) { _ in vm.load() }
        .sheet(item: $renaming) { p in
            VStack(alignment: .leading, spacing: 12) {
                Text("Rename network").font(.headline)
                Text("Original name: \(p.name)").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("Display name", text: $newName).textFieldStyle(.roundedBorder).frame(width: 300)
                HStack {
                    Button("Reset to original") { if model.renameNetwork(p.id, to: "") { renaming = nil } }
                    Spacer()
                    Button("Cancel") { renaming = nil }.keyboardShortcut(.cancelAction)
                    Button("Save") { if model.renameNetwork(p.id, to: newName) { renaming = nil } }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .modifier(ActionErrorAlert(model: model))
        }
        .confirmationDialog("Remove “\(removing?.displayName ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { p in
            Button("Remove profile") { model.deleteNetworkProfile(p.id) }
        } message: { _ in
            Text("This removes the network from this list. Its usage history stays in your totals, reports and data plans, and that history still includes the network’s name. To remove the name from history too, use “Forget network name…” instead.")
        }
        .confirmationDialog("Forget the name “\(forgetting?.name ?? "")”?", isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                            presenting: forgetting) { target in
            Button("Forget network name", role: .destructive) { forget(target) }
        } message: { _ in
            Text("NETORA removes this network’s name from its usage history, data plans and saved reports. The usage itself is kept and shown as “Forgotten network”, and data plans that included this network keep counting that past usage.\n\nIf your Mac joins this network again, it’s tracked as a new network, and data plans won’t include it until you add it to them.\n\nThis cannot be undone. Files you exported earlier are not changed.")
        }
        .alert("Couldn’t forget the network name", isPresented: Binding(get: { forgetError != nil }, set: { if !$0 { forgetError = nil } })) {
            Button("OK") { forgetError = nil }
        } message: {
            Text(forgetError ?? "")
        }
    }

    private func networkCard(_ s: NetworkStats) -> some View {
        let selected = vm.selectedID == s.id
        return Button { vm.selectedID = s.id } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: s.profile.kind.symbol).font(.system(size: 14, weight: .semibold))
                    Text(s.profile.displayName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if isCurrent(s.profile) || model.isNetworkInUse(s.profile.id) { Pill(text: "Connected") }
                    Spacer()
                    Menu {
                        Button("Rename…") { newName = s.profile.displayName; renaming = s.profile }
                        Button("Remove profile…") { removing = s.profile }
                        if !NetworkProfile.isForgotten(s.profile.id) {
                            forgetMenuItems(ForgetTarget(id: s.profile.id, name: s.profile.displayName))
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).frame(width: 24)
                }
                HStack(spacing: 16) {
                    mini("Today", s.today.total)
                    mini("Week", s.week.total)
                    mini("Month", s.month.total)
                }
                Text("↓ \(settings.bytes(s.month.rxBytes))  ↑ \(settings.bytes(s.month.txBytes)) this month · last seen \(Fmt.dateTime.string(from: s.profile.lastSeen))")
                    .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(selected ? Color.primary.opacity(0.5) : Theme.hairline, lineWidth: selected ? 1.2 : 1))
        }
        .buttonStyle(.plain)
    }

    /// "Forget network name…", or, while the Mac is on that network, the same item disabled with the reason.
    @ViewBuilder
    private func forgetMenuItems(_ target: ForgetTarget) -> some View {
        if model.isNetworkInUse(target.id) {
            Button("Forget network name…") {}.disabled(true)
            Text(Self.inUseExplanation)
        } else {
            Button("Forget network name…") { forgetting = target }.disabled(isForgetting)
        }
    }

    private var removedNetworksCard: some View {
        Card("Networks removed from this list", symbol: "eye.slash") {
            Text("Their usage history is still kept, and it still includes each network’s name. Forget the name to remove it from history, data plans and saved reports.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(vm.removedNetworks) { r in
                HStack {
                    Text(r.name).font(.system(size: 12)).lineLimit(1)
                    Spacer()
                    if model.isNetworkInUse(r.id) {
                        Text(Self.inUseExplanation).font(.system(size: 10.5)).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    } else {
                        Button("Forget network name…") { forgetting = ForgetTarget(id: r.id, name: r.name) }
                            .disabled(isForgetting)
                    }
                }
            }
        }
    }

    private func forget(_ target: ForgetTarget) {
        isForgetting = true
        Task {
            let failure = await model.forgetNetworkName(target.id)
            isForgetting = false
            forgetError = failure
        }
    }

    private func isCurrent(_ p: NetworkProfile) -> Bool {
        let c = model.connectivity
        if p.kind == .wifi || p.kind == .hotspot {
            return c.wifiAssociated && p.id == NetworkProfile.wifiID(ssid: c.ssid)
        }
        return c.activeInterfaces.contains { p.id.hasSuffix(":" + $0) }
    }

    private func mini(_ k: String, _ v: UInt64) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(settings.bytes(v)).font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(k).font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }
}
