import Foundation
import os

/// The time source for everything that depends on "now", so tests and `-badger-now` are deterministic.
public protocol BadgerClock: Sendable {
    func now() -> Date
}

extension BadgerClock {
    /// Now on the local wall clock.
    public func localNow() -> LocalDateTime { LocalDateTime(now()) }
}

public struct SystemClock: BadgerClock {
    public init() {}
    public func now() -> Date { Date() }
}

/// A clock that only moves when told to: `-badger-now` launches and tests.
public final class FixedClock: BadgerClock {
    private let current: OSAllocatedUnfairLock<Date>

    public init(_ date: Date) {
        current = OSAllocatedUnfairLock(initialState: date)
    }

    public func now() -> Date { current.withLock { $0 } }

    public func set(_ date: Date) {
        current.withLock { $0 = date }
    }

    public func advance(by seconds: TimeInterval) {
        current.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}
