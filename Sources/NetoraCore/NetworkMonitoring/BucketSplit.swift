import Foundation

/// Spreads a measured interval over the 15-minute buckets it overlaps.
///
/// A reading only says how many bytes moved between two moments. When those moments fall in different buckets
/// (for example 23:59:59 and 00:00:01), the bytes are shared out in proportion to the time spent in each bucket.
/// The shares are whole bytes and always add up to exactly the measured total.
public enum BucketSplit {
    public struct Segment: Equatable, Sendable {
        public var bucket: Int64
        public var seconds: TimeInterval
    }

    /// The buckets covered by `[start, end]`, oldest first, with the seconds spent in each.
    public static func segments(from start: Date, to end: Date) -> [Segment] {
        let from = start.timeIntervalSince1970
        let to = end.timeIntervalSince1970
        guard to > from else { return [Segment(bucket: TimeBucket.start(for: end), seconds: 0)] }
        var out: [Segment] = []
        var cursor = from
        while cursor < to {
            let bucket = TimeBucket.start(for: Date(timeIntervalSince1970: cursor))
            let bucketEnd = Double(bucket + TimeBucket.seconds)
            let segmentEnd = min(to, bucketEnd)
            out.append(Segment(bucket: bucket, seconds: segmentEnd - cursor))
            cursor = segmentEnd
        }
        return out
    }

    /// Splits `total` in proportion to `weights` (largest-remainder method). Integer arithmetic only, so the
    /// result is exact for any total. With no positive weight, everything goes to the last entry.
    public static func shares(of total: UInt64, weights: [TimeInterval]) -> [UInt64] {
        guard !weights.isEmpty else { return [] }
        // Millisecond weights keep the arithmetic in integers.
        let w = weights.map { UInt64(max(0, ($0 * 1_000).rounded())) }
        let sum = w.reduce(0, +)
        guard sum > 0, total > 0 else {
            var out = [UInt64](repeating: 0, count: weights.count)
            out[out.count - 1] = total
            return out
        }
        var out: [UInt64] = []
        var remainders: [(index: Int, remainder: UInt64)] = []
        var assigned: UInt64 = 0
        for (i, wi) in w.enumerated() {
            let product = total.multipliedFullWidth(by: wi)
            let (q, r) = sum.dividingFullWidth(product)
            out.append(q)
            assigned += q
            remainders.append((i, r))
        }
        // Hand out the bytes lost to rounding down, one each, to the largest remainders (ties: latest bucket).
        var left = total - assigned
        for entry in remainders.sorted(by: { $0.remainder != $1.remainder ? $0.remainder > $1.remainder : $0.index > $1.index }) {
            guard left > 0 else { break }
            out[entry.index] += 1
            left -= 1
        }
        return out
    }
}
