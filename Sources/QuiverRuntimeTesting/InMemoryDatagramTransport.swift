import QuiverRuntimeCore

public enum InMemoryDatagramTransportError: Error, Equatable, Sendable {
    case alreadyStarted
    case stopped
    case notRunning
}

public final class InMemoryDatagramTransport: DatagramTransport, @unchecked Sendable {
    private struct State {
        var isRunning = false
        var isStopped = false
        var localAddress: RuntimeSocketAddress?
        var sentDatagrams: [OutgoingDatagram] = []
    }

    private let configuration: DatagramTransportConfiguration
    private let state: Locked<State>
    private let incomingContinuation: AsyncStream<IncomingDatagram>.Continuation

    public let incomingDatagrams: AsyncStream<IncomingDatagram>

    public init(configuration: DatagramTransportConfiguration) {
        self.configuration = configuration
        self.state = Locked(State())

        let streamAndContinuation = AsyncStream<IncomingDatagram>.makeStream(
            bufferingPolicy: .bufferingNewest(configuration.receiveQueueLimit)
        )
        self.incomingDatagrams = streamAndContinuation.stream
        self.incomingContinuation = streamAndContinuation.continuation
    }

    public var localAddress: RuntimeSocketAddress? {
        get async {
            state.withLock { $0.localAddress }
        }
    }

    public var sentDatagrams: [OutgoingDatagram] {
        state.withLock { $0.sentDatagrams }
    }

    public func start() async throws {
        try state.withLock { state in
            if state.isStopped {
                throw InMemoryDatagramTransportError.stopped
            }
            if state.isRunning {
                throw InMemoryDatagramTransportError.alreadyStarted
            }

            state.isRunning = true
            state.localAddress = Self.localAddress(for: configuration.bindAddress)
        }
    }

    public func stop() async {
        let shouldFinish = state.withLock { state in
            guard !state.isStopped else { return false }
            state.isRunning = false
            state.isStopped = true
            state.localAddress = nil
            return true
        }

        if shouldFinish {
            incomingContinuation.finish()
        }
    }

    public func send(_ datagram: OutgoingDatagram) async throws {
        try state.withLock { state in
            guard state.isRunning else {
                throw state.isStopped
                    ? InMemoryDatagramTransportError.stopped
                    : InMemoryDatagramTransportError.notRunning
            }
            state.sentDatagrams.append(datagram)
        }
    }

    public func injectInbound(_ datagram: IncomingDatagram) {
        incomingContinuation.yield(datagram)
    }

    private static func localAddress(
        for bindAddress: DatagramTransportConfiguration.BindAddress
    ) -> RuntimeSocketAddress {
        switch bindAddress {
        case .any(let port), .ipv4Any(let port):
            return RuntimeSocketAddress(ip: .anyIPv4, port: port)
        case .ipv6Any(let port):
            return RuntimeSocketAddress(ip: .anyIPv6, port: port)
        case .specific(let address):
            return address
        }
    }
}
