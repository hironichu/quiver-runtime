public enum RuntimeLifecycleState: Equatable, Sendable {
    case initialized
    case starting
    case running
    case stopping
    case stopped
}

public protocol QuiverRuntime: Sendable {
    var clock: any RuntimeClock { get }
    var reactor: any RuntimeReactor { get }

    func makeDatagramTransport(
        configuration: DatagramTransportConfiguration
    ) async throws -> any DatagramTransport
}
