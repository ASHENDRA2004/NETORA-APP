import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers
import NetoraCore

/// A report normalised for display: weekly, monthly, daily and custom reports share this view.
struct ReportDisplay {
    var title: String
    var interval: DateInterval
    var generatedAt: Date
    var totals: Totals
    var days: [DayUsage]
    var averageDaily: Double
    var highestDay: DayUsage?
    var lowestDay: DayUsage?
    var topApps: [AppUsage]
    var unattributedApps: UInt64
    var networks: [NetworkUsage]
    var previousTotals: Totals?
    var changeFraction: Double?
    var previousLabel: String
    var plans: [PlanSnapshot]
    var trend: Double?
    var coverage: Coverage
    var weeks: [DayUsage] = []
    var previousMonths: [MonthTotal] = []
    var estimate: UInt64?
    var hourly: [Int: Totals]? = nil

    init(weekly r: WeeklyReport, title: String, previousLabel: String = "previous week") {
        self.title = title
        interval = DateInterval(start: r.periodStart, end: r.periodEnd)
        generatedAt = r.generatedAt
        totals = r.totals
        days = r.days
        averageDaily = r.averageDailyBytes
        highestDay = r.highestDay
        lowestDay = r.lowestDay
        topApps = r.topApps
        unattributedApps = r.unattributedAppBytes
        networks = r.networks
        previousTotals = r.previousTotals
        changeFraction = r.changeFraction
        self.previousLabel = previousLabel
        plans = r.plans
        trend = r.days.filter { $0.monitoredSeconds > 0 }.count >= 3 ? r.trendBytesPerDay : nil
        coverage = r.coverage
    }

    init(monthly r: MonthlyReport, title: String) {
        self.title = title
        interval = DateInterval(start: r.periodStart, end: r.periodEnd)
        generatedAt = r.generatedAt
        totals = r.totals
        days = r.days
        averageDaily = r.averageDailyBytes
        highestDay = r.highestDay
        lowestDay = r.days.filter { $0.monitoredSeconds > 0 }.min { $0.total < $1.total }
        topApps = r.topApps
        unattributedApps = r.unattributedAppBytes
        networks = r.networks
        let prev = r.previousMonths.last
        previousTotals = prev?.totals
        changeFraction = prev.flatMap { $0.totals.total == 0 ? nil : (Double(r.totals.total) - Double($0.totals.total)) / Double($0.totals.total) }
        previousLabel = "previous month"
        plans = r.plans
        trend = nil
        coverage = r.coverage
        weeks = r.weeks
        previousMonths = r.previousMonths + [MonthTotal(monthStart: r.periodStart, totals: r.totals)]
        estimate = r.estimatedMonthEndBytes
    }
}

struct ReportContentView: View {
    var report: ReportDisplay
    var unit: UnitStyle
    var forPrint = false

    private func b(_ v: UInt64) -> String { ByteFormatter.string(v, style: unit) }
    private func b(_ v: Double) -> String { ByteFormatter.string(v, style: unit) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            summary
            chartSection
            if !report.weeks.isEmpty && report.weeks.count > 1 { weeksSection }
            if report.previousMonths.count > 1 { monthsSection }
            if !forPrint { appsSection; networksSection }
            plansSection
            coverageSection
        }
    }

    var summary: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .topLeading), count: 4), alignment: .leading, spacing: 14) {
            StatValue(value: b(report.totals.total), caption: "Total usage", size: 22)
            StatValue(value: b(report.totals.rxBytes), caption: "Downloaded", size: 22)
            StatValue(value: b(report.totals.txBytes), caption: "Uploaded", size: 22)
            StatValue(value: b(report.averageDaily), caption: "Average per monitored day", size: 22)
            StatValue(value: report.highestDay.map { b($0.total) } ?? "—", caption: "Highest day",
                      detail: report.highestDay.map { Fmt.day.string(from: $0.day) }, size: 17)
            StatValue(value: report.lowestDay.map { b($0.total) } ?? "—", caption: "Lowest day",
                      detail: report.lowestDay.map { Fmt.day.string(from: $0.day) }, size: 17)
            StatValue(value: report.changeFraction.map(Fmt.signedPercent) ?? "—", caption: "vs \(report.previousLabel)",
                      detail: report.previousTotals.map { b($0.total) + " then" }, size: 17)
            if let e = report.estimate {
                StatValue(value: b(e), caption: "Est. month end (estimate)", size: 17)
            } else if let t = report.trend {
                StatValue(value: (t >= 0 ? "↗ " : "↘ ") + b(abs(t)) + "/day", caption: "Daily trend", size: 17)
            }
        }
    }

    @ViewBuilder var chartSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle(report.hourly != nil ? "Hourly usage" : "Daily usage")
            if let hourly = report.hourly {
                Chart(0..<24, id: \.self) { h in
                    BarMark(x: .value("Hour", h), y: .value("Download", Double(hourly[h]?.rxBytes ?? 0)))
                        .foregroundStyle(by: .value("Direction", "Download"))
                    BarMark(x: .value("Hour", h), y: .value("Upload", Double(hourly[h]?.txBytes ?? 0)))
                        .foregroundStyle(by: .value("Direction", "Upload"))
                }
                .chartForegroundStyleScale(["Download": Theme.download, "Upload": Theme.upload])
                .chartXAxis { AxisMarks(values: [0, 3, 6, 9, 12, 15, 18, 21]) { v in AxisValueLabel { if let h = v.as(Int.self) { Text(String(format: "%02d", h)) } } } }
                .chartYAxis { AxisMarks(position: .trailing) { v in AxisGridLine().foregroundStyle(Theme.hairline); AxisValueLabel { if let d = v.as(Double.self) { Text(ByteFormatter.string(d, style: unit)).font(.system(size: 8.5)) } } } }
                .frame(height: forPrint ? 170 : 200)
            } else {
                DailyUsageChart(days: report.days, unit: unit, height: forPrint ? 170 : 200,
                                labelFormat: report.days.count > 8 ? DateFormatter.netora("d") : Fmt.shortDay)
            }
        }
    }

    var weeksSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Weekly comparison")
            HStack(spacing: 10) {
                ForEach(report.weeks) { w in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Week of " + DateFormatter.netora("d MMM").string(from: w.day)).font(.system(size: 9.5)).foregroundStyle(.secondary)
                        Text(b(w.total)).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    var monthsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Comparison with previous months")
            MonthTrendChart(months: report.previousMonths, unit: unit)
        }
    }

    var appsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Top applications")
            let total = Double(max(report.totals.total, 1))
            if report.topApps.isEmpty {
                Text("No per-application data recorded for this period.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            ForEach(Array(report.topApps.prefix(10).enumerated()), id: \.element.id) { i, a in
                HStack {
                    Text("\(i + 1)").font(.system(size: 10.5)).foregroundStyle(.tertiary).frame(width: 18, alignment: .leading)
                    if !forPrint { AppIconView(app: a.app, size: 16) }
                    Text(a.app.displayName).lineLimit(1)
                    Spacer()
                    Text("↓ " + b(a.rxBytes)).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
                    Text("↑ " + b(a.txBytes)).foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
                    Text(b(a.total)).fontWeight(.medium).frame(width: 80, alignment: .trailing)
                    Text(Fmt.percent(Double(a.total) / total, digits: 1)).foregroundStyle(.secondary).frame(width: 50, alignment: .trailing)
                }
                .font(.system(size: 11)).monospacedDigit()
                Divider().opacity(0.4)
            }
            if report.unattributedApps > 0 {
                HStack {
                    Text("Unattributed traffic").foregroundStyle(.secondary)
                    Spacer()
                    Text(b(report.unattributedApps)).frame(width: 80, alignment: .trailing)
                    Text(Fmt.percent(Double(report.unattributedApps) / total, digits: 1)).foregroundStyle(.secondary).frame(width: 50, alignment: .trailing)
                }
                .font(.system(size: 11)).monospacedDigit()
            }
        }
    }

    var networksSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Usage by network")
            if report.networks.isEmpty { Text("No network data.").font(.system(size: 11)).foregroundStyle(.secondary) }
            let maxV = Double(report.networks.first?.total ?? 1)
            ForEach(report.networks) { n in
                RankedBarRow(icon: AnyView(Image(systemName: n.kind.symbol).frame(width: 16)), title: n.name, subtitle: nil,
                             value: b(n.total), fraction: Double(n.total) / max(maxV, 1))
            }
        }
    }

    @ViewBuilder var plansSection: some View {
        if !report.plans.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("Data allowance")
                ForEach(report.plans) { p in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(p.name).font(.system(size: 11.5, weight: .medium))
                            Spacer()
                            Text("\(b(p.remainingBytes)) remaining of \(b(p.limitBytes)) · cycle ends \(Fmt.date.string(from: p.cycleEnd.addingTimeInterval(-1)))")
                                .font(.system(size: 10.5)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        UsageBar(fraction: p.limitBytes == 0 ? 0 : Double(p.usedBytes) / Double(p.limitBytes), height: 5)
                        Text("Estimated cycle total: \(b(p.projectedCycleBytes)) (estimate based on recorded usage)").font(.system(size: 9.5)).foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }

    var coverageSection: some View {
        let c = report.coverage
        var parts = ["Monitoring coverage: \(Fmt.percent(c.fraction, digits: 1)) of the period."]
        if !c.daysWithoutData.isEmpty {
            parts.append("No data for \(c.daysWithoutData.count) day(s): " + c.daysWithoutData.prefix(6).map { Fmt.shortDay.string(from: $0) + " " + DateFormatter.netora("d").string(from: $0) }.joined(separator: ", ") + (c.daysWithoutData.count > 6 ? "…" : "") + ".")
        }
        if c.approximateBytes > 0 {
            parts.append("\(b(c.approximateBytes)) was recovered from OS counters after a gap (restart or sleep); its exact timing and network are unknown.")
        }
        parts.append("Traffic while the Mac was off, or before NETORA's first launch, cannot be measured and is not included. Figures cover this Mac only and may differ from your ISP's count.")
        return NoticeBanner(symbol: c.isComplete ? "checkmark.seal" : "exclamationmark.circle", text: parts.joined(separator: " "))
    }

    func sectionTitle(_ s: String) -> some View {
        Text(s.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
    }
}

// MARK: - PDF export

/// Renders reports as A4 PDF pages using SwiftUI + Swift Charts (ImageRenderer), monochrome, light appearance.
@MainActor
enum PDFExporter {
    static let pageSize = CGSize(width: 595, height: 842) // A4 @ 72 dpi

    static func pages(for report: ReportDisplay, unit: UnitStyle) -> [AnyView] {
        let header = PDFHeader(title: report.title, interval: report.interval, generated: report.generatedAt)
        let content = ReportContentView(report: report, unit: unit, forPrint: true)
        let page1 = AnyView(VStack(alignment: .leading, spacing: 18) {
            header
            content.summary
            content.chartSection
            if report.weeks.count > 1 { content.weeksSection }
            if report.previousMonths.count > 1 { content.monthsSection }
            Spacer(minLength: 0)
            PDFFooter(page: 1, of: 2)
        })
        let page2 = AnyView(VStack(alignment: .leading, spacing: 18) {
            header
            content.appsSection
            content.networksSection
            content.plansSection
            content.coverageSection
            Spacer(minLength: 0)
            PDFFooter(page: 2, of: 2)
        })
        return [page1, page2]
    }

    static func write(report: ReportDisplay, unit: UnitStyle, to url: URL) -> Bool {
        var box = CGRect(origin: .zero, size: pageSize)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextCreator: "NETORA" as CFString] as CFDictionary) else { return false }
        for page in pages(for: report, unit: unit) {
            let view = page
                .padding(40)
                .frame(width: pageSize.width, height: pageSize.height, alignment: .topLeading)
                .background(Color.white)
                .environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: view)
            renderer.proposedSize = ProposedViewSize(pageSize)
            ctx.beginPDFPage(nil)
            renderer.render { _, draw in draw(ctx) }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return true
    }
}

struct PDFHeader: View {
    var title: String
    var interval: DateInterval
    var generated: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("NETORA").font(.system(size: 11, weight: .heavy)).tracking(2.5)
                Spacer()
                Text("Generated \(Fmt.dateTime.string(from: generated))").font(.system(size: 8.5)).foregroundStyle(.secondary)
            }
            Text(title).font(.system(size: 20, weight: .bold))
            Text(Fmt.range(interval)).font(.system(size: 10.5)).foregroundStyle(.secondary)
            Rectangle().fill(Color.black).frame(height: 1).padding(.top, 4)
        }
        .foregroundStyle(.black)
    }
}

struct PDFFooter: View {
    var page: Int
    var of: Int
    var body: some View {
        HStack {
            Text("Measured locally on this Mac. Estimates are labelled. Not ISP billing data.").font(.system(size: 7.5))
            Spacer()
            Text("Page \(page) of \(of)").font(.system(size: 7.5))
        }
        .foregroundStyle(.secondary)
    }
}

// MARK: - Save panels

@MainActor
enum ExportService {
    static func save(data: Data, suggestedName: String, type: UTType) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            do { try data.write(to: url, options: .atomic) } catch { presentError(error) }
        }
    }

    static func savePDF(report: ReportDisplay, unit: UnitStyle, suggestedName: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            if !PDFExporter.write(report: report, unit: unit, to: url) {
                presentError(NSError(domain: "NETORA", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not create the PDF file."]))
            }
        }
    }

    static func presentError(_ error: Error) {
        let alert = NSAlert(error: error)
        alert.runModal()
    }
}
