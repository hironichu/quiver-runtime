import QuiverRuntimeCore

public enum RuntimeFeatureUnavailable: Error, Equatable, Sendable {
    case datagramTransportBackendNotLinked
    case datagramTransportRequiresLinuxEpollReactor
}

public struct DefaultQuiverRuntime: QuiverRuntime, Sendable {
    public let clock: any RuntimeClock
    public let reactor: any RuntimeReactor

    public init(
        clock: any RuntimeClock = ContinuousRuntimeClock(),
        reactor: (any RuntimeReactor)? = nil
    ) throws {
        self.clock = clock
        if let reactor {
            self.reactor = reactor
        } else {
            #if os(Linux)
            self.reactor = try LinuxEpollReactor()
            #else
            self.reactor = UnavailableRuntimeReactor()
            #endif
        }
    }

    public func makeDatagramTransport(
        configuration: DatagramTransportConfiguration
    ) async throws -> any DatagramTransport {
        #if os(Linux)
        guard let linuxReactor = reactor as? LinuxEpollReactor else {
            throw RuntimeFeatureUnavailable.datagramTransportRequiresLinuxEpollReactor
        }
        return LinuxDatagramTransport(configuration: configuration, reactor: linuxReactor)
        #else
        throw RuntimeFeatureUnavailable.datagramTransportBackendNotLinked
        #endif
    }
}
