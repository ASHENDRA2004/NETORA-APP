import Foundation

/// Lets only the newest of several overlapping loads publish its result.
/// Call `begin()` when a load starts and keep the ticket; when its result arrives, publish it only if
/// `isCurrent(ticket)`. A slow, older load that finishes after a newer one is then ignored instead of
/// replacing the newer result (for example a report for a selection the user already left).
public struct LatestRequest: Sendable {
    public struct Ticket: Equatable, Sendable {
        fileprivate let value: UInt64
    }

    private var counter: UInt64 = 0

    public init() {}

    /// Starts a new request; every earlier ticket stops being current.
    public mutating func begin() -> Ticket {
        counter &+= 1
        return Ticket(value: counter)
    }

    /// Makes every outstanding ticket stale without starting a new request.
    public mutating func invalidate() { counter &+= 1 }

    public func isCurrent(_ ticket: Ticket) -> Bool { ticket.value == counter }
}
