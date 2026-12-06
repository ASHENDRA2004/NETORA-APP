import SwiftUI
import Charts
import NetoraCore

/// Real-time download/upload line chart with hover read-out.
struct LiveRateChart: View {
    var points: [RatePoint]
    var unit: UnitStyle
    var height: CGFloat = 140
    var showAxis = true
    @State private var hover: RatePoint?

    var body: some View {
        Chart {
            ForEach(points) { p in
                AreaMark(x: .value("Time", p.time), y: .value("Download", p.download), series: .value("Dir", "dl"))
                    .foregroundStyle(LinearGradient(colors: [Theme.download.opacity(0.18), Theme.download.opacity(0.0)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Time", p.time), y: .value("Download", p.download), series: .value("Dir", "Download"))
                    .foregroundStyle(Theme.download)
                    .lineStyle(StrokeStyle(lineWidth: 1.6))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Time", p.time), y: .value("Upload", p.upload), series: .value("Dir", "Upload"))
                    .foregroundStyle(Theme.upload)
                    .lineStyle(StrokeStyle(lineWidth: 1.4, dash: [4, 3]))
                    .interpolationMethod(.monotone)
            }
            if let h = hover {
                RuleMark(x: .value("Time", h.time))
                    .foregroundStyle(Color.primary.opacity(0.25))
                    .annotation(position: .top, alignment: .center, spacing: 2) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(Fmt.time.string(from: h.time)).foregroundStyle(.secondary)
                            Text("↓ " + ByteFormatter.rate(h.download, style: unit))
                            Text("↑ " + ByteFormatter.rate(h.upload, style: unit)).foregroundStyle(.secondary)
                        }
                        .font(.system(size: 9.5, weight: .medium)).monospacedDigit()
                        .padding(5)
                        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 6))
                    }
            }
        }
        .chartYAxis {
            if showAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine().foregroundStyle(Theme.hairline)
                    AxisValueLabel {
                        if let d = v.as(Double.self) { Text(ByteFormatter.compactRate(d, style: unit)).font(.system(size: 9)) }
                    }
                }
            }
        }
        .chartXAxis(showAxis ? .automatic : .hidden)
        .chartYScale(domain: 0...max(1_000, (points.map { max($0.download, $0.upload) }.max() ?? 0) * 1.15))
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc):
                            let x = loc.x - geo[proxy.plotAreaFrame].origin.x
                            if let date: Date = proxy.value(atX: x) {
                                hover = points.min { abs($0.time.timeIntervalSince(date)) < abs($1.time.timeIntervalSince(date)) }
                            }
                        case .ended: hover = nil
                        }
                    }
            }
        }
        .frame(height: height)
        .accessibilityLabel("Live network activity chart")
    }
}

/// Daily download/upload stacked bars with hover details.
struct DailyUsageChart: View {
    var days: [DayUsage]
    var unit: UnitStyle
    var height: CGFloat = 180
    var labelFormat: DateFormatter = Fmt.shortDay
    @State private var hover: DayUsage?

    var body: some View {
        Chart {
            ForEach(days) { d in
                BarMark(x: .value("Day", d.day, unit: .day), y: .value("Bytes", Double(d.rxBytes)))
                    .foregroundStyle(by: .value("Direction", "Download"))
                    .cornerRadius(3)
                BarMark(x: .value("Day", d.day, unit: .day), y: .value("Bytes", Double(d.txBytes)))
                    .foregroundStyle(by: .value("Direction", "Upload"))
                    .cornerRadius(3)
            }
            if let h = hover {
                RuleMark(x: .value("Day", h.day, unit: .day))
                    .foregroundStyle(Color.primary.opacity(0.06))
                    .lineStyle(StrokeStyle(lineWidth: 18))
                    .annotation(position: .top, alignment: .center, spacing: 0) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(Fmt.day.string(from: h.day)).foregroundStyle(.secondary)
                            Text("Total " + ByteFormatter.string(h.total, style: unit)).fontWeight(.semibold)
                            Text("↓ " + ByteFormatter.string(h.rxBytes, style: unit))
                            Text("↑ " + ByteFormatter.string(h.txBytes, style: unit)).foregroundStyle(.secondary)
                            if h.monitoredSeconds == 0 && h.total == 0 {
                                Text("Not monitored").foregroundStyle(.orange)
                            }
                        }
                        .font(.system(size: 9.5, weight: .medium)).monospacedDigit()
                        .padding(6)
                        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 6))
                    }
            }
        }
        .chartForegroundStyleScale(["Download": Theme.download, "Upload": Theme.upload])
        .chartLegend(position: .top, alignment: .trailing)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: max(1, days.count / 10))) { v in
                AxisValueLabel {
                    if let d = v.as(Date.self) { Text(labelFormat.string(from: d)).font(.system(size: 9)) }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine().foregroundStyle(Theme.hairline)
                AxisValueLabel {
                    if let d = v.as(Double.self) { Text(ByteFormatter.string(d, style: unit)).font(.system(size: 9)) }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc):
                            let x = loc.x - geo[proxy.plotAreaFrame].origin.x
                            if let date: Date = proxy.value(atX: x) {
                                let cal = Calendar.current
                                hover = days.first { cal.isDate($0.day, inSameDayAs: date) }
                            }
                        case .ended: hover = nil
                        }
                    }
            }
        }
        .frame(height: height)
        .accessibilityLabel("Daily usage chart")
    }
}

/// Monthly totals trend.
struct MonthTrendChart: View {
    var months: [MonthTotal]
    var unit: UnitStyle

    var body: some View {
        Chart(months) { m in
            BarMark(x: .value("Month", m.monthStart, unit: .month), y: .value("Total", Double(m.totals.total)))
                .foregroundStyle(Theme.download.opacity(0.85))
                .cornerRadius(3)
                .annotation(position: .top) {
                    Text(ByteFormatter.string(m.totals.total, style: unit)).font(.system(size: 8.5)).foregroundStyle(.secondary)
                }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .month)) { v in
                AxisValueLabel(format: .dateTime.month(.abbreviated))
            }
        }
        .chartYAxis(.hidden)
        .frame(height: 150)
    }
}

/// Donut of application shares (custom drawn — works on macOS 13, where SectorMark is unavailable).
struct DonutChart: View {
    struct Slice: Identifiable {
        var id: String
        var label: String
        var value: Double
    }

    var slices: [Slice]
    var centerTitle: String
    var centerCaption: String
    @State private var highlighted: String?

    private var total: Double { max(slices.reduce(0) { $0 + $1.value }, 1) }

    static func shade(_ i: Int) -> Color {
        let levels: [Double] = [1.0, 0.72, 0.52, 0.38, 0.27, 0.19, 0.13]
        return Color.primary.opacity(levels[min(i, levels.count - 1)])
    }

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            ZStack {
                ForEach(Array(slices.enumerated()), id: \.element.id) { i, s in
                    let start = slices.prefix(i).reduce(0) { $0 + $1.value } / total
                    let end = start + s.value / total
                    Circle()
                        .trim(from: start, to: max(start, end - 0.004))
                        .stroke(Self.shade(i), style: StrokeStyle(lineWidth: highlighted == s.id ? 22 : 16, lineCap: .butt))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.2), value: highlighted)
                }
                VStack(spacing: 1) {
                    Text(centerTitle).font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(centerCaption).font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 130, height: 130)
            .padding(10)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(slices.enumerated()), id: \.element.id) { i, s in
                    HStack(spacing: 6) {
                        Circle().fill(Self.shade(i)).frame(width: 8, height: 8)
                        Text(s.label).font(.system(size: 11)).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(Fmt.percent(s.value / total, digits: 1)).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onHover { highlighted = $0 ? s.id : nil }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// 7 × 24 usage heatmap (weekday × hour).
struct HeatmapView: View {
    var cells: [HeatmapCell]
    var unit: UnitStyle
    var calendar: Calendar

    var body: some View {
        let maxV = max(Double(cells.map(\.bytes).max() ?? 0), 1)
        let symbols = calendar.shortWeekdaySymbols
        VStack(alignment: .leading, spacing: 3) {
            ForEach(0..<7, id: \.self) { d in
                HStack(spacing: 3) {
                    Text(symbols[(d + calendar.firstWeekday - 1) % 7])
                        .font(.system(size: 9)).foregroundStyle(.secondary).frame(width: 28, alignment: .leading)
                    ForEach(0..<24, id: \.self) { h in
                        let c = cells.first { $0.weekdayIndex == d && $0.hour == h }
                        let v = Double(c?.bytes ?? 0) / maxV
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(Color.primary.opacity(v == 0 ? 0.05 : 0.12 + 0.88 * v))
                            .frame(maxWidth: .infinity, minHeight: 14, maxHeight: 14)
                            .help("\(symbols[(d + calendar.firstWeekday - 1) % 7]) \(String(format: "%02d:00", h)) — \(ByteFormatter.string(c?.bytes ?? 0, style: unit))")
                    }
                }
            }
            HStack(spacing: 3) {
                Spacer().frame(width: 28)
                ForEach([0, 6, 12, 18, 23], id: \.self) { h in
                    Text(String(format: "%02d", h)).font(.system(size: 8.5)).foregroundStyle(.tertiary)
                    if h != 23 { Spacer() }
                }
            }
        }
        .accessibilityLabel("Hourly usage heatmap")
    }
}

/// Simple ranked bar list, e.g. for top apps or networks.
struct RankedBarRow: View {
    var icon: AnyView?
    var title: String
    var subtitle: String?
    var value: String
    var fraction: Double

    var body: some View {
        HStack(spacing: 10) {
            if let icon { icon }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if let subtitle { Text(subtitle).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1) }
                    Spacer()
                    Text(value).font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                }
                UsageBar(fraction: fraction, height: 4)
            }
        }
    }
}
