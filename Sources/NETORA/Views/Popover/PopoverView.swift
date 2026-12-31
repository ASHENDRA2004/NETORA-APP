import SwiftUI
import Charts
import NetoraCore

struct PopoverView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var settings: SettingsStore
    var openDashboard: () -> Void
    var openSettings: () -> Void
    var quit: () -> Void

    private var unit: UnitStyle { settings.unitStyle }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let notice = model.historyNotice { NoticeBanner(symbol: "exclamationmark.triangle", text: notice) }
            todaySection
            liveSection
            if let plan = model.primaryPlan { planSection(plan) }
            weekSection
            appsSection
            footer
        }
        .padding(16)
        .frame(width: 360)
        .preferredColorScheme(settings.appearance.colorScheme)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("NETORA").font(.system(size: 13, weight: .heavy)).tracking(2.5)
            Spacer()
            if model.connectivity.vpnActive { Pill(text: "VPN", symbol: "lock.fill") }
            HStack(spacing: 5) {
                Image(systemName: networkSymbol).font(.system(size: 11, weight: .semibold))
                Text(model.connectivity.primaryNetworkName).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(model.connectivity.isConnected ? .primary : .secondary)
            .help(model.connectivity.ssid == nil && model.connectivity.wifiAssociated
                  ? "Wi‑Fi name hidden by macOS. Allow Location access in Settings › Privacy to show it." : "")
        }
    }

    /// A history figure, or a dash while history has never been read (unknown is not zero).
    private func historyBytes(_ bytes: UInt64) -> String {
        model.historyLoaded ? ByteFormatter.string(bytes, style: unit) : "—"
    }

    private var networkSymbol: String {
        guard model.connectivity.isConnected else { return "wifi.slash" }
        return model.connectivity.primaryKind.symbol
    }

    private var todaySection: some View {
        HStack(alignment: .bottom) {
            StatValue(value: historyBytes(model.today.total), caption: "Used today", size: 30)
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Label(historyBytes(model.today.rxBytes), systemImage: "arrow.down")
                Label(historyBytes(model.today.txBytes), systemImage: "arrow.up").foregroundStyle(.secondary)
            }
            .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
            .labelStyle(TrailingIconLabelStyle())
        }
    }

    private var liveSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                RateLabel(symbol: "arrow.down", value: ByteFormatter.rate(model.downloadRate, style: unit), caption: "Download", color: Theme.download)
                Spacer()
                RateLabel(symbol: "arrow.up", value: ByteFormatter.rate(model.uploadRate, style: unit), caption: "Upload", color: .secondary)
            }
            LiveRateChart(points: Array(model.history.suffix(60)), unit: unit, height: 74, showAxis: false)
        }
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func planSection(_ s: PlanStatus) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(s.plan.name).font(.system(size: 11.5, weight: .semibold))
                Spacer()
                Text("\(ByteFormatter.string(s.remainingBytes, style: unit)) left").font(.system(size: 11.5, weight: .semibold)).monospacedDigit()
            }
            UsageBar(fraction: s.fractionUsed, color: Theme.levelColor(s.level))
            HStack {
                Text("\(ByteFormatter.string(s.usedBytes, style: unit)) of \(ByteFormatter.string(s.plan.limitBytes, style: unit))")
                Spacer()
                Text("\(s.remainingWholeDays) days left")
            }
            .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private var weekSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("LAST 7 DAYS").font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
                Spacer()
                Text(historyBytes(model.weekDays.reduce(0) { $0 + $1.total }))
                    .font(.system(size: 10.5, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
            }
            Chart(model.weekDays) { d in
                BarMark(x: .value("Day", d.day, unit: .day), y: .value("Total", Double(d.total)))
                    .foregroundStyle(Calendar.current.isDateInToday(d.day) ? Theme.download : Theme.download.opacity(0.35))
                    .cornerRadius(3)
            }
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { v in
                    AxisValueLabel { if let d = v.as(Date.self) { Text(Fmt.shortDay.string(from: d)).font(.system(size: 8.5)) } }
                }
            }
            .frame(height: 64)
        }
    }

    private var appsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("TOP APPS TODAY").font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
            let apps = Array(model.todayApps.prefix(5))
            if !settings.perAppMonitoring {
                Text("Per-app monitoring is off.").font(.system(size: 11)).foregroundStyle(.secondary)
            } else if apps.isEmpty {
                Text("Collecting… app usage appears after the first save (≈30 s).").font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                let maxV = Double(apps.first?.total ?? 1)
                ForEach(apps) { a in
                    RankedBarRow(icon: AnyView(AppIconView(app: a.app, size: 18)), title: a.app.displayName, subtitle: nil,
                                 value: ByteFormatter.string(a.total, style: unit), fraction: Double(a.total) / max(maxV, 1))
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button(action: openDashboard) {
                Label("Open Dashboard", systemImage: "rectangle.grid.2x2").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.primary)
            .foregroundStyle(Color(nsColor: .windowBackgroundColor))
            .controlSize(.large)
            Button(action: openSettings) { Image(systemName: "gearshape") }
                .controlSize(.large).help("Settings")
            Button(action: quit) { Image(systemName: "power") }
                .controlSize(.large).help("Quit NETORA")
        }
    }
}

struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.title; configuration.icon.font(.system(size: 9, weight: .bold)) }
    }
}
