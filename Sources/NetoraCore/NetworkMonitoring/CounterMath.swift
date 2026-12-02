import Foundation

/// Width of an OS byte counter. macOS exposes 64-bit counters through
/// `NET_RT_IFLIST2` (`if_data64`); the legacy `getifaddrs` path is 32-bit and wraps at 4 GiB.
public enum CounterWidth: Sendable {
    case bits32, bits64
    public var max: UInt64 { self == .bits32 ? UInt64(UInt32.max) : UInt64.max }
}

public enum CounterDelta: Equatable, Sendable {
    /// Normal monotonic increase.
    case normal(UInt64)
    /// Counter wrapped past its maximum value.
    case wrapped(UInt64)
    /// Counter restarted from zero (interface re-created, driver reset). Value = bytes since reset.
    case reset(UInt64)

    public var bytes: UInt64 {
        switch self { case .normal(let b), .wrapped(let b), .reset(let b): return b }
    }

    /// Computes the traffic between two readings of the same counter.
    ///
    /// When `current < previous` we must decide between a wrap and a reset. A wrap is only
    /// plausible when the previous value was in the top quarter of the counter range;
    /// otherwise the counter was reset and `current` is the traffic since the reset.
    public static func between(previous: UInt64, current: UInt64, width: CounterWidth = .bits64) -> CounterDelta {
        if current >= previous { return .normal(current - previous) }
        let maxValue = width.max
        let topQuarter = maxValue - maxValue / 4
        if previous >= topQuarter {
            return .wrapped((maxValue - previous) &+ current &+ 1)
        }
        return .reset(current)
    }
}

/// Rejects deltas that are physically implausible for the elapsed time, which protects
/// history from corrupt counters (e.g. a driver reporting garbage after wake).
public struct PlausibilityGuard: Sendable {
    /// Bytes per second considered the absolute ceiling (default 6.25 GB/s ≈ 50 Gbit/s).
    public var maxBytesPerSecond: Double
    /// Minimum allowance so tiny intervals are not over-restricted.
    public var minimumWindow: TimeInterval

    public init(maxBytesPerSecond: Double = 6.25e9, minimumWindow: TimeInterval = 1) {
        self.maxBytesPerSecond = maxBytesPerSecond
        self.minimumWindow = minimumWindow
    }

    public func accepts(_ bytes: UInt64, elapsed: TimeInterval) -> Bool {
        let window = Swift.max(elapsed, minimumWindow)
        return Double(bytes) <= maxBytesPerSecond * window
    }
}
