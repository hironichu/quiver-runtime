import QuiverRuntimeCore

public struct InMemoryQuiverRuntime: QuiverRuntime, Sendable {
    public let clock: any RuntimeClock
    public let reactor: any RuntimeReactor

    public init(
        clock: any RuntimeClock = ContinuousRuntimeClock(),
        reactor: any RuntimeReactor = InMemoryRuntimeReactor()
    ) {
        self.clock = clock
        self.reactor = reactor
    }

    public func makeDatagramTransport(
        configuration: DatagramTransportConfiguration
    ) async throws -> any DatagramTransport {
        InMemoryDatagramTransport(configuration: configuration)
    }
}
