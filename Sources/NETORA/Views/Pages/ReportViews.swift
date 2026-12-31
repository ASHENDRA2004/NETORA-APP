import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers
import NetoraCore

/// A report normalised for display: weekly, monthly, daily and custom reports share this view.
struct ReportDisplay {
    /// Where the figures come from. A saved report is never silently replaced by a rebuilt one.
    enum Source: Equatable {
        /// Built just now for a period that has no saved copy (or is still running).
        case live
        /// The copy saved when the report was generated.
        case saved
        /// Rebuilt from today's database because the saved copy could not be used (the user chose this).
        case rebuilt(at: Date)
    }

    var period: ReportPeriod
    var title: String
    var source: Source
    var interval: DateInterval
    var generatedAt: Date
    var totals: Totals
    var days: [DayUsage]
    var averageDaily: Double
    var highestDay: DayUsage?
    var lowestDay: DayUsage?
    var apps: AppBreakdown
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

    init(weekly r: WeeklyReport, period: ReportPeriod, source: Source) {
        self.period = period
        title = period.title
        self.source = source
        interval = DateInterval(start: r.periodStart, end: r.periodEnd)
        generatedAt = r.generatedAt
        totals = r.totals
        days = r.days
        averageDaily = r.averageDailyBytes
        highestDay = r.highestDay
        lowestDay = r.lowestDay
        apps = r.appBreakdown
        networks = r.networks
        previousTotals = r.previousTotals
        changeFraction = r.changeFraction
        previousLabel = period.comparisonLabel
        plans = r.plans
        trend = r.days.filter { $0.monitoredSeconds > 0 }.count >= 3 ? r.trendBytesPerDay : nil
        coverage = r.coverage
    }

    /// A live weekly report with a custom title.
    init(weekly r: WeeklyReport, title: String) {
        self.init(weekly: r, period: .weekly, source: .live)
        self.title = title
    }

    init(monthly r: MonthlyReport, source: Source) {
        period = .monthly
        title = ReportPeriod.monthly.title
        self.source = source
        interval = DateInterval(start: r.periodStart, end: r.periodEnd)
        generatedAt = r.generatedAt
        totals = r.totals
        days = r.days
        averageDaily = r.averageDailyBytes
        highestDay = r.highestDay
        lowestDay = r.days.filter { $0.monitoredSeconds > 0 }.min { $0.total < $1.total }
        apps = r.appBreakdown
        networks = r.networks
        let prev = r.previousMonths.last
        previousTotals = prev?.totals
        changeFraction = prev.flatMap { $0.totals.total == 0 ? nil : (Double(r.totals.total) - Double($0.totals.total)) / Double($0.totals.total) }
        previousLabel = ReportPeriod.monthly.comparisonLabel
        plans = r.plans
        trend = nil
        coverage = r.coverage
        weeks = r.weeks
        previousMonths = r.previousMonths + [MonthTotal(monthStart: r.periodStart, totals: r.totals)]
        estimate = r.estimatedMonthEndBytes
    }

    /// The title with its source, e.g. "Weekly Report (rebuilt from current data)".
    var fullTitle: String {
        if case .rebuilt = source { return title + " (rebuilt from current data)" }
        return title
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
            if let notice = sourceNotice { notice }
            summary
            chartSection
            if report.weeks.count > 1 { weeksSection }
            if report.previousMonths.count > 1 { monthsSection }
            appsSection
            networksSection
            plansSection
            coverageSection
        }
    }

    /// Shown first on a rebuilt report, so it can't be mistaken for the saved one.
    var sourceNotice: NoticeBanner? {
        guard case .rebuilt(let at) = report.source else { return nil }
        return NoticeBanner(symbol: "arrow.triangle.2.circlepath",
                            text: SavedReport.rebuiltNotice(rebuiltAt: at, formatDate: { Fmt.dateTime.string(from: $0) }))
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

    // MARK: Applications

    static let appsTitle = "Top applications"
    static let networksTitle = "Usage by network"
    static let plansTitle = "Data allowance"

    /// Every row of the applications list, in order. Used by the screen and, row by row, by the PDF.
    var appRows: [AnyView] {
        let apps = report.apps
        let total = Double(max(apps.totalBytes, 1))
        var rows: [AnyView] = []
        if apps.listed.isEmpty && apps.otherBytes == 0 {
            rows.append(AnyView(Text("No per-application data recorded for this period.").font(.system(size: 11)).foregroundStyle(.secondary)))
        }
        for (i, a) in apps.listed.enumerated() {
            rows.append(AnyView(VStack(spacing: 6) {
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
            }))
        }
        if apps.otherBytes > 0 || (apps.otherCount ?? 0) > 0 {
            rows.append(summaryRow(apps.otherLabel, apps.otherBytes, of: total))
        }
        if apps.unattributedBytes > 0 {
            rows.append(summaryRow("Unattributed traffic", apps.unattributedBytes, of: total))
        }
        if apps.excessOverTotal > 0 {
            rows.append(AnyView(Text("Per-app measurements add up to \(b(apps.excessOverTotal)) more than the network total for this period (they come from a different system counter), so these rows can’t add up exactly.")
                .font(.system(size: 9.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)))
        }
        return rows
    }

    private func summaryRow(_ title: String, _ bytes: UInt64, of total: Double) -> AnyView {
        AnyView(HStack {
            Text(title).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Text(b(bytes)).frame(width: 80, alignment: .trailing)
            Text(Fmt.percent(Double(bytes) / total, digits: 1)).foregroundStyle(.secondary).frame(width: 50, alignment: .trailing)
        }
        .font(.system(size: 11)).monospacedDigit())
    }

    var appsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle(Self.appsTitle)
            ForEach(Array(appRows.enumerated()), id: \.offset) { $0.element }
        }
    }

    // MARK: Networks

    var networkRows: [AnyView] {
        if report.networks.isEmpty { return [AnyView(Text("No network data.").font(.system(size: 11)).foregroundStyle(.secondary))] }
        let maxV = Double(report.networks.first?.total ?? 1)
        return report.networks.map { n in
            AnyView(RankedBarRow(icon: AnyView(Image(systemName: n.kind.symbol).frame(width: 16)), title: n.name, subtitle: nil,
                                 value: b(n.total), fraction: Double(n.total) / max(maxV, 1)))
        }
    }

    var networksSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle(Self.networksTitle)
            ForEach(Array(networkRows.enumerated()), id: \.offset) { $0.element }
        }
    }

    // MARK: Plans

    var planRows: [AnyView] {
        guard !report.plans.isEmpty else { return [] }
        var rows: [AnyView] = report.plans.map { p in
            AnyView(VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(p.name).font(.system(size: 11.5, weight: .medium)).lineLimit(2)
                    Spacer(minLength: 8)
                    Text("\(b(p.remainingBytes)) remaining of \(b(p.limitBytes)) · cycle ends \(Fmt.date.string(from: p.cycleEnd.addingTimeInterval(-1)))")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).layoutPriority(1)
                }
                UsageBar(fraction: p.limitBytes == 0 ? 0 : Double(p.usedBytes) / Double(p.limitBytes), height: 5)
                Text("Estimated cycle total: \(b(p.projectedCycleBytes)) (estimate based on recorded usage)").font(.system(size: 9.5)).foregroundStyle(.tertiary)
            })
        }
        rows.append(AnyView(Text(SavedReport.planSettingsNote(periodEnd: report.interval.end, generatedAt: report.generatedAt,
                                                              formatDate: { Fmt.date.string(from: $0) }))
            .font(.system(size: 9.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)))
        return rows
    }

    @ViewBuilder var plansSection: some View {
        let rows = planRows
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle(Self.plansTitle)
                ForEach(Array(rows.enumerated()), id: \.offset) { $0.element }
            }
        }
    }

    var coverageSection: some View {
        let c = report.coverage
        let text = c.sentences(days: report.days, bytes: { b($0) },
                               day: { Fmt.shortDay.string(from: $0) + " " + DateFormatter.netora("d").string(from: $0) })
            .joined(separator: " ")
        return NoticeBanner(symbol: c.isComplete ? "checkmark.seal" : "exclamationmark.circle", text: text)
    }

    func sectionTitle(_ s: String) -> some View {
        Text(s.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
    }
}

// MARK: - PDF export

/// Renders reports as A4 PDF pages using SwiftUI + Swift Charts (ImageRenderer), monochrome, light appearance.
/// Content is measured and split across as many pages as it needs, so long app, network or plan lists
/// continue on the next page instead of running off the bottom.
@MainActor
enum PDFExporter {
    static let pageSize = CGSize(width: 595, height: 842) // A4 @ 72 dpi
    static let margin: CGFloat = 40
    static let spacing: CGFloat = 14
    static var contentWidth: CGFloat { pageSize.width - 2 * margin }

    private struct Piece {
        var view: AnyView
        var section: String?
    }

    /// Height of a view laid out at the page's content width.
    static func measure(_ view: AnyView) -> CGFloat {
        let host = NSHostingView(rootView: view
            .frame(width: contentWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.colorScheme, .light))
        return host.fittingSize.height
    }

    static func pages(for report: ReportDisplay, unit: UnitStyle) -> [AnyView] {
        let content = ReportContentView(report: report, unit: unit, forPrint: true)
        var pieces: [Piece] = []
        if let notice = content.sourceNotice { pieces.append(Piece(view: AnyView(notice))) }
        pieces.append(Piece(view: AnyView(content.summary)))
        pieces.append(Piece(view: AnyView(content.chartSection)))
        if report.weeks.count > 1 { pieces.append(Piece(view: AnyView(content.weeksSection))) }
        if report.previousMonths.count > 1 { pieces.append(Piece(view: AnyView(content.monthsSection))) }
        pieces += content.appRows.map { Piece(view: $0, section: ReportContentView.appsTitle) }
        pieces += content.networkRows.map { Piece(view: $0, section: ReportContentView.networksTitle) }
        pieces += content.planRows.map { Piece(view: $0, section: ReportContentView.plansTitle) }
        pieces.append(Piece(view: AnyView(content.coverageSection)))

        let header = PDFHeader(title: report.fullTitle, interval: report.interval, generated: report.generatedAt)
        let headerHeight = measure(AnyView(header))
        let footerHeight = measure(AnyView(PDFFooter(page: 99, of: 99)))
        // The page is a VStack: header, blocks, a spacer, footer. Its spacing appears after the header and on both
        // sides of the spacer; one extra point absorbs rounding between measuring and rendering.
        let available = pageSize.height - 2 * margin - headerHeight - footerHeight - 3 * spacing - 1
        var headingHeights: [String: CGFloat] = [:]
        func heading(_ title: String, continued: Bool) -> AnyView {
            AnyView(content.sectionTitle(continued ? title + " (continued)" : title))
        }
        let blocks = pieces.map { PageLayout.Block(height: Double(measure($0.view)), section: $0.section) }
        let layout = PageLayout.paginate(blocks, pageHeight: Double(available), spacing: Double(spacing)) { title in
            if let h = headingHeights[title] { return Double(h) }
            let h = measure(heading(title, continued: true))
            headingHeights[title] = h
            return Double(h)
        }

        return layout.enumerated().map { pageIndex, placements in
            var started = Set<String>()
            for page in layout[..<pageIndex] {
                for p in page { if let s = pieces[p.block].section { started.insert(s) } }
            }
            return AnyView(VStack(alignment: .leading, spacing: spacing) {
                header
                ForEach(Array(placements.enumerated()), id: \.offset) { _, placement in
                    let piece = pieces[placement.block]
                    if placement.headingBefore, let section = piece.section {
                        heading(section, continued: started.contains(section))
                    }
                    piece.view
                }
                Spacer(minLength: 0)
                PDFFooter(page: pageIndex + 1, of: layout.count)
            })
        }
    }

    static func write(report: ReportDisplay, unit: UnitStyle, to url: URL) -> Bool {
        var box = CGRect(origin: .zero, size: pageSize)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextCreator: "NETORA" as CFString] as CFDictionary) else { return false }
        for page in pages(for: report, unit: unit) {
            let view = page
                .padding(margin)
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
