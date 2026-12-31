import SwiftUI
import NetoraCore

struct DashboardView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var settings: SettingsStore
    @State private var columnVisibility = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: $model.page) {
                Section {
                    ForEach([DashboardPage.overview, .live, .applications, .networks, .reports, .plans]) { p in
                        Label(p.title, systemImage: p.symbol).tag(p)
                    }
                }
                Section {
                    Label(DashboardPage.settings.title, systemImage: DashboardPage.settings.symbol).tag(DashboardPage.settings)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 260)
            .safeAreaInset(edge: .bottom) { sidebarFooter }
        } detail: {
            ZStack {
                VisualEffectBackground(material: .underWindowBackground).ignoresSafeArea()
                detail
                    .id(model.page)
                    .transition(.opacity)
            }
            .animation(.easeInOut(duration: 0.15), value: model.page)
        }
        .frame(minWidth: 860, minHeight: 580)
        .preferredColorScheme(settings.appearance.colorScheme)
        .modifier(ActionErrorAlert(model: model))
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack(spacing: 6) {
                Circle().fill(model.connectivity.isConnected ? Color.primary : Color.secondary.opacity(0.4)).frame(width: 6, height: 6)
                Text(model.connectivity.primaryNetworkName).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            Text("↓ \(settings.rate(model.downloadRate))   ↑ \(settings.rate(model.uploadRate))")
                .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.bottom, 12)
    }

    @ViewBuilder private var detail: some View {
        switch model.page ?? .overview {
        case .overview: OverviewPage()
        case .live: LiveMonitorPage()
        case .applications: ApplicationsPage()
        case .networks: NetworksPage()
        case .reports: ReportsPage()
        case .plans: DataPlansPage()
        case .settings: SettingsPage()
        }
    }
}

/// Standard scrolling page container.
struct PageScroll<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) { content }
                .padding(.horizontal, 26)
                .padding(.vertical, 22)
                .frame(maxWidth: 1280, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Overview

struct OverviewPage: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var settings: SettingsStore

    /// A history total, or a dash while history has never been read (unknown is not zero).
    private func totalsStat(_ t: Totals) -> some View {
        model.historyLoaded
            ? StatValue(value: settings.bytes(t.total), caption: "↓ \(settings.bytes(t.rxBytes))  ↑ \(settings.bytes(t.txBytes))")
            : StatValue(value: "—", caption: "Not available yet")
    }

    var body: some View {
        PageScroll {
            PageHeader(title: "Overview", subtitle: Fmt.day.string(from: Date()) + " · " + model.connectivity.primaryNetworkName)
            if let err = model.storeError { NoticeBanner(symbol: "exclamationmark.triangle", text: err) }
            if let notice = model.historyNotice { NoticeBanner(symbol: "exclamationmark.triangle", text: notice) }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 14)], spacing: 14) {
                Card("Today", symbol: "sun.max") { totalsStat(model.today) }
                Card("This Week", symbol: "calendar") { totalsStat(model.week) }
                Card("This Month", symbol: "calendar.circle") { totalsStat(model.month) }
                Card("Remaining", symbol: "gauge.with.dots.needle.33percent") {
                    if let p = model.primaryPlan {
                        VStack(alignment: .leading, spacing: 8) {
                            StatValue(value: settings.bytes(p.remainingBytes), caption: "\(p.plan.name) · \(p.remainingWholeDays) days left")
                            UsageBar(fraction: p.fractionUsed, color: Theme.levelColor(p.level))
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            StatValue(value: "—", caption: "No data plan")
                            Button("Add a data plan") { model.page = .plans }.buttonStyle(.link).font(.system(size: 11))
                        }
                    }
                }
            }

            Card("Real-time activity", symbol: "waveform.path.ecg",
                 trailing: AnyView(Text("Session \(settings.bytes(model.session.total))").font(.system(size: 10.5)).foregroundStyle(.secondary))) {
                HStack(spacing: 28) {
                    RateLabel(symbol: "arrow.down", value: settings.rate(model.downloadRate), caption: "Download", color: Theme.download)
                    RateLabel(symbol: "arrow.up", value: settings.rate(model.uploadRate), caption: "Upload", color: .secondary)
                    Spacer()
                }
                LiveRateChart(points: model.history, unit: settings.unitStyle, height: 150)
            }

            HStack(alignment: .top, spacing: 14) {
                Card("Last 7 days", symbol: "chart.bar") {
                    DailyUsageChart(days: model.weekDays, unit: settings.unitStyle, height: 190)
                }
                .frame(maxWidth: .infinity)
                Card("Top applications today", symbol: "app.badge") {
                    TopAppsList(apps: Array(model.todayApps.prefix(6)), unit: settings.unitStyle)
                }
                .frame(width: 330)
            }

            HStack(alignment: .top, spacing: 14) {
                Card("Usage by hour — last 4 weeks", symbol: "square.grid.3x3.fill") {
                    HeatmapView(cells: model.heatmap, unit: settings.unitStyle, calendar: model.calendar)
                }
                .frame(maxWidth: .infinity)
                Card("Current network", symbol: model.connectivity.primaryKind.symbol) {
                    NetworkStatusGrid()
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

struct TopAppsList: View {
    var apps: [AppUsage]
    var unit: UnitStyle
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        if !settings.perAppMonitoring {
            EmptyStateView(symbol: "app.dashed", title: "Per-app monitoring is off", message: "Turn it on in Settings › Monitoring.")
        } else if apps.isEmpty {
            EmptyStateView(symbol: "hourglass", title: "No app data yet", message: "Per-application usage is saved every 30 seconds.")
        } else {
            let maxV = Double(apps.first?.total ?? 1)
            VStack(spacing: 10) {
                ForEach(apps) { a in
                    RankedBarRow(icon: AnyView(AppIconView(app: a.app, size: 20)), title: a.app.displayName,
                                 subtitle: a.app.isSystem ? "System" : nil, value: ByteFormatter.string(a.total, style: unit),
                                 fraction: Double(a.total) / max(maxV, 1))
                }
            }
        }
    }
}

struct NetworkStatusGrid: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let c = model.connectivity
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
            GridRow {
                field("Status", c.isConnected ? "Connected" : "Offline")
                field("Network", c.primaryNetworkName)
                field("Connection", c.primaryKind == .hotspot ? "Personal hotspot / metered" : c.primaryKind.rawValue.capitalized)
            }
            GridRow {
                field("Interface", c.primaryInterface.map { (c.interfaceDisplayNames[$0] ?? $0) + " (\($0))" } ?? "—")
                field("VPN", c.vpnActive ? "Active" : "Not detected")
                field("Low Data Mode", c.isConstrained ? "On" : "Off")
            }
        }
        if c.wifiAssociated && c.ssid == nil {
            NoticeBanner(symbol: "location", text: "macOS hides the Wi‑Fi network name from apps without Location permission. Usage is still recorded as “Wi‑Fi (name hidden)”. Grant access in Settings › Privacy to track networks separately.")
        }
    }

    private func field(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.system(size: 10)).foregroundStyle(.secondary)
            Text(v).font(.system(size: 12, weight: .medium)).lineLimit(1)
        }
    }
}

// MARK: - Live monitor

struct LiveMonitorPage: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        PageScroll {
            PageHeader(title: "Live Monitor", subtitle: "Sampling every \(String(format: "%g", settings.sampleInterval)) s from the kernel's 64-bit interface counters")
            Card("Throughput — last 10 minutes", symbol: "waveform.path.ecg") {
                HStack(spacing: 28) {
                    RateLabel(symbol: "arrow.down", value: settings.rate(model.downloadRate), caption: "Download", color: Theme.download)
                    RateLabel(symbol: "arrow.up", value: settings.rate(model.uploadRate), caption: "Upload", color: .secondary)
                    if model.connectivity.vpnActive || model.vpnDownloadRate + model.vpnUploadRate > 0 {
                        RateLabel(symbol: "lock", value: settings.rate(model.vpnDownloadRate + model.vpnUploadRate), caption: "Inside VPN tunnel (not added to totals)", color: .secondary)
                    }
                    Spacer()
                    StatValue(value: settings.bytes(model.session.total), caption: "This session", size: 18)
                }
                LiveRateChart(points: model.history, unit: settings.unitStyle, height: 220)
            }

            Card("Active interfaces", symbol: "point.3.connected.trianglepath.dotted") {
                if model.interfaces.isEmpty {
                    Text("No active interfaces.").foregroundStyle(.secondary).font(.system(size: 12))
                }
                ForEach(model.interfaces) { i in
                    HStack {
                        Text(i.displayName).font(.system(size: 12, weight: .medium))
                        Text(i.name).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                        Pill(text: i.role == .physical ? "Counted" : "Tunnel · excluded")
                        Spacer()
                        Text("↓ \(settings.rate(i.downloadRate))").frame(width: 110, alignment: .trailing)
                        Text("↑ \(settings.rate(i.uploadRate))").foregroundStyle(.secondary).frame(width: 110, alignment: .trailing)
                    }
                    .font(.system(size: 11.5)).monospacedDigit()
                    Divider().opacity(0.5)
                }
            }

            Card("Application activity", symbol: "app.connected.to.app.below.fill") {
                if !settings.perAppMonitoring {
                    EmptyStateView(symbol: "app.dashed", title: "Per-app monitoring is off", message: "Enable it in Settings › Monitoring.")
                } else if !model.perAppAvailable {
                    EmptyStateView(symbol: "exclamationmark.triangle", title: "nettop unavailable", message: "/usr/bin/nettop was not found, so per-app attribution is disabled. Interface totals are unaffected.")
                } else if model.liveApps.isEmpty {
                    EmptyStateView(symbol: "hourglass", title: "Waiting for activity", message: "Apps appear here as soon as they transfer data during this session.")
                } else {
                    LiveAppsTable(apps: model.liveApps)
                }
                NoticeBanner(text: "Per-app figures come from macOS's built-in nettop (kernel network statistics). Helper processes are grouped under their parent app. Traffic from processes that exit between samples cannot be read and is reported as “Unattributed” in history.")
            }
        }
    }
}

struct LiveAppsTable: View {
    var apps: [LiveAppActivity]
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Application").frame(maxWidth: .infinity, alignment: .leading)
                Text("↓ now").frame(width: 95, alignment: .trailing)
                Text("↑ now").frame(width: 95, alignment: .trailing)
                Text("↓ session").frame(width: 95, alignment: .trailing)
                Text("↑ session").frame(width: 95, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.bottom, 6)
            ForEach(apps.prefix(25)) { a in
                HStack {
                    HStack(spacing: 8) {
                        AppIconView(app: a.app, size: 18)
                        Text(a.app.displayName).lineLimit(1)
                        if a.app.isSystem { Pill(text: "System") }
                        if a.downloadRate + a.uploadRate > 0 { Circle().fill(Color.primary).frame(width: 5, height: 5) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(settings.rate(a.downloadRate)).frame(width: 95, alignment: .trailing)
                    Text(settings.rate(a.uploadRate)).foregroundStyle(.secondary).frame(width: 95, alignment: .trailing)
                    Text(settings.bytes(a.sessionRx)).frame(width: 95, alignment: .trailing)
                    Text(settings.bytes(a.sessionTx)).foregroundStyle(.secondary).frame(width: 95, alignment: .trailing)
                }
                .font(.system(size: 11.5)).monospacedDigit()
                .padding(.vertical, 5)
                Divider().opacity(0.4)
            }
        }
    }
}

/// An edit that failed to save (plans, network names, profiles) is reported in plain language.
/// macOS won't show a window's alert over an open sheet, so sheets that save attach this as well.
struct ActionErrorAlert: ViewModifier {
    @ObservedObject var model: AppModel

    func body(content: Content) -> some View {
        content.alert(model.actionError?.title ?? "", isPresented: shown, presenting: model.actionError) { _ in
            Button("OK") { model.actionError = nil }
        } message: { error in
            Text(error.message)
        }
    }

    private var shown: Binding<Bool> {
        Binding(get: { model.actionError != nil }, set: { if !$0 { model.actionError = nil } })
    }
}
