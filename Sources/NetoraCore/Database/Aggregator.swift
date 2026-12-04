import Foundation

/// Layer 3: pure aggregation of 15-minute buckets into calendar periods.
/// Grouping happens at query time with the *current* calendar, so a time-zone change
/// re-buckets history correctly and DST days have 23 or 25 hours as they should.
public enum Aggregator {
    public struct Row: Equatable, Sendable {
        public var bucket: Int64
        public var rx: UInt64
        public var tx: UInt64
        public init(bucket: Int64, rx: UInt64, tx: UInt64) {
            self.bucket = bucket
            self.rx = rx
            self.tx = tx
        }
    }

    public static func daily(rows: [Row], coverage: [Int64: Int], interval: DateInterval, calendar: Calendar) -> [DayUsage] {
        let days = calendar.dayStarts(in: interval)
        var index: [Date: Int] = [:]
        var result = days.map { DayUsage(day: $0, rxBytes: 0, txBytes: 0, monitoredSeconds: 0) }
        for (i, d) in days.enumerated() { index[d] = i }
        for row in rows {
            let day = calendar.startOfDay(for: TimeBucket.date(row.bucket))
            guard let i = index[day] else { continue }
            result[i].rxBytes += row.rx
            result[i].txBytes += row.tx
        }
        for (bucket, seconds) in coverage {
            let day = calendar.startOfDay(for: TimeBucket.date(bucket))
            guard let i = index[day] else { continue }
            result[i].monitoredSeconds += seconds
        }
        return result
    }

    /// Hourly totals for a single day (index 0…23 by wall-clock hour; DST days merge/skip hours naturally).
    public static func hourly(rows: [Row], calendar: Calendar) -> [Int: Totals] {
        var out: [Int: Totals] = [:]
        for row in rows {
            let hour = calendar.component(.hour, from: TimeBucket.date(row.bucket))
            out[hour, default: Totals()] = out[hour, default: Totals()] + Totals(rxBytes: row.rx, txBytes: row.tx)
        }
        return out
    }

    public static func heatmap(rows: [Row], calendar: Calendar) -> [HeatmapCell] {
        var grid = [[UInt64]](repeating: [UInt64](repeating: 0, count: 24), count: 7)
        for row in rows {
            let date = TimeBucket.date(row.bucket)
            let weekday = calendar.component(.weekday, from: date) // 1 = Sunday
            let idx = (weekday - calendar.firstWeekday + 7) % 7
            let hour = calendar.component(.hour, from: date)
            grid[idx][hour] += row.rx + row.tx
        }
        var cells: [HeatmapCell] = []
        for d in 0..<7 { for h in 0..<24 { cells.append(HeatmapCell(weekdayIndex: d, hour: h, bytes: grid[d][h])) } }
        return cells
    }

    /// Splits totals into (peak, offPeak) according to an off-peak window.
    public static func split(rows: [Row], offPeak: OffPeakWindow?, calendar: Calendar) -> (peak: UInt64, offPeak: UInt64) {
        guard let window = offPeak else { return (rows.reduce(0) { $0 + $1.rx + $1.tx }, 0) }
        var peak: UInt64 = 0
        var off: UInt64 = 0
        for row in rows {
            let hour = calendar.component(.hour, from: TimeBucket.date(row.bucket))
            if window.contains(hour: hour) { off += row.rx + row.tx } else { peak += row.rx + row.tx }
        }
        return (peak, off)
    }

    /// Groups daily values into calendar weeks.
    public static func weekly(days: [DayUsage], calendar: Calendar) -> [DayUsage] {
        var map: [Date: DayUsage] = [:]
        for d in days {
            let week = calendar.weekInterval(containing: d.day).start
            var w = map[week] ?? DayUsage(day: week, rxBytes: 0, txBytes: 0, monitoredSeconds: 0)
            w.rxBytes += d.rxBytes
            w.txBytes += d.txBytes
            w.monitoredSeconds += d.monitoredSeconds
            map[week] = w
        }
        return map.values.sorted { $0.day < $1.day }
    }

    /// Least-squares slope (bytes/day) of a daily series; positive = rising usage.
    public static func trendSlope(_ values: [UInt64]) -> Double {
        let n = Double(values.count)
        guard n >= 2 else { return 0 }
        let xs = (0..<values.count).map { Double($0) }
        let ys = values.map { Double($0) }
        let mx = xs.reduce(0, +) / n
        let my = ys.reduce(0, +) / n
        var num = 0.0, den = 0.0
        for i in 0..<values.count {
            num += (xs[i] - mx) * (ys[i] - my)
            den += (xs[i] - mx) * (xs[i] - mx)
        }
        return den == 0 ? 0 : num / den
    }
}
