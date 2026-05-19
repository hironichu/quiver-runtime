public protocol RuntimeClock: Sendable {
    var now: ContinuousClock.Instant { get }

    func sleep(
        until deadline: ContinuousClock.Instant,
        tolerance: Duration?
    ) async throws

    func sleep(
        for duration: Duration,
        tolerance: Duration?
    ) async throws
}

public extension RuntimeClock {
    func sleep(until deadline: ContinuousClock.Instant) async throws {
        try await sleep(until: deadline, tolerance: nil)
    }

    func sleep(for duration: Duration) async throws {
        try await sleep(for: duration, tolerance: nil)
    }
}

public struct ContinuousRuntimeClock: RuntimeClock {
    private let clock = ContinuousClock()

    public init() {}

    public var now: ContinuousClock.Instant {
        clock.now
    }

    public func sleep(
        until deadline: ContinuousClock.Instant,
        tolerance: Duration? = nil
    ) async throws {
        try await clock.sleep(until: deadline, tolerance: tolerance)
    }

    public func sleep(
        for duration: Duration,
        tolerance: Duration? = nil
    ) async throws {
        try await clock.sleep(for: duration, tolerance: tolerance)
    }
}
