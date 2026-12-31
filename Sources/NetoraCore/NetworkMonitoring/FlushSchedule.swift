import Foundation

/// When to write pending readings to the database next.
///
/// The "last saved" time only moves after a write commits. After a failure the readings stay pending and the
/// write is retried sooner than the normal interval at first, then less often (5 s, 10 s, 20 s … up to
/// `maxBackoff`), so a database that keeps failing isn't hammered and one that recovers is used again quickly.
public struct FlushSchedule: Equatable, Sendable {
    public var interval: TimeInterval
    public var firstRetry: TimeInterval = 5
    public var maxBackoff: TimeInterval = 300
    public private(set) var lastSuccess: Date?
    public private(set) var nextAttempt: Date
    public private(set) var consecutiveFailures = 0

    public init(interval: TimeInterval, startingAt start: Date) {
        self.interval = interval
        nextAttempt = start.addingTimeInterval(interval)
    }

    public func isDue(at now: Date) -> Bool { now >= nextAttempt }

    public mutating func succeeded(at now: Date) {
        lastSuccess = now
        consecutiveFailures = 0
        nextAttempt = now.addingTimeInterval(interval)
    }

    public mutating func failed(at now: Date) {
        consecutiveFailures += 1
        let exponent = Double(min(consecutiveFailures - 1, 16))
        nextAttempt = now.addingTimeInterval(min(firstRetry * pow(2, exponent), maxBackoff))
    }
}
