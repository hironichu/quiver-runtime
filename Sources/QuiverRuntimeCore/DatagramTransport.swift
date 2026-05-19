public struct DatagramTransportConfiguration: Equatable, Sendable {
    public enum BindAddress: Equatable, Sendable {
        case any(port: UInt16)
        case specific(RuntimeSocketAddress)
        case ipv4Any(port: UInt16)
        case ipv6Any(port: UInt16)
    }

    public let bindAddress: BindAddress
    public let reuseAddress: Bool
    public let reusePort: Bool
    public let receiveBufferSize: Int
    public let sendBufferSize: Int
    public let maxDatagramSize: Int
    public let receiveQueueLimit: Int
    public let enableECN: Bool

    public init(
        bindAddress: BindAddress,
        reuseAddress: Bool = true,
        reusePort: Bool = false,
        receiveBufferSize: Int = 65_536,
        sendBufferSize: Int = 65_536,
        maxDatagramSize: Int = 65_507,
        receiveQueueLimit: Int = 100,
        enableECN: Bool = false
    ) {
        precondition(receiveBufferSize > 0, "receiveBufferSize must be greater than zero")
        precondition(sendBufferSize > 0, "sendBufferSize must be greater than zero")
        precondition(maxDatagramSize > 0, "maxDatagramSize must be greater than zero")
        precondition(receiveQueueLimit > 0, "receiveQueueLimit must be greater than zero")

        self.bindAddress = bindAddress
        self.reuseAddress = reuseAddress
        self.reusePort = reusePort
        self.receiveBufferSize = receiveBufferSize
        self.sendBufferSize = sendBufferSize
        self.maxDatagramSize = maxDatagramSize
        self.receiveQueueLimit = receiveQueueLimit
        self.enableECN = enableECN
    }

    public static func quicServer(port: UInt16, enableECN: Bool = true) -> DatagramTransportConfiguration {
        DatagramTransportConfiguration(
            bindAddress: .any(port: port),
            reuseAddress: true,
            reusePort: true,
            receiveQueueLimit: 1_024,
            enableECN: enableECN
        )
    }
}

public struct IncomingDatagram: Equatable, Sendable {
    public let buffer: PacketBuffer
    public let remoteAddress: RuntimeSocketAddress
    public let receivedAt: ContinuousClock.Instant
    public let ecn: RuntimeECNCodepoint

    public init(
        buffer: PacketBuffer,
        remoteAddress: RuntimeSocketAddress,
        receivedAt: ContinuousClock.Instant,
        ecn: RuntimeECNCodepoint = .notECT
    ) {
        self.buffer = buffer
        self.remoteAddress = remoteAddress
        self.receivedAt = receivedAt
        self.ecn = ecn
    }
}

public struct OutgoingDatagram: Equatable, Sendable {
    public let buffer: PacketBuffer
    public let remoteAddress: RuntimeSocketAddress
    public let ecn: RuntimeECNCodepoint?

    public init(
        buffer: PacketBuffer,
        remoteAddress: RuntimeSocketAddress,
        ecn: RuntimeECNCodepoint? = nil
    ) {
        self.buffer = buffer
        self.remoteAddress = remoteAddress
        self.ecn = ecn
    }
}

public protocol DatagramTransport: Sendable {
    var localAddress: RuntimeSocketAddress? { get async }
    var incomingDatagrams: AsyncStream<IncomingDatagram> { get }

    func start() async throws
    func stop() async
    func send(_ datagram: OutgoingDatagram) async throws
    func sendBatch(_ datagrams: [OutgoingDatagram]) async throws
}

public extension DatagramTransport {
    func send(_ buffer: PacketBuffer, to remoteAddress: RuntimeSocketAddress) async throws {
        try await send(OutgoingDatagram(buffer: buffer, remoteAddress: remoteAddress))
    }

    func sendBatch(_ datagrams: [OutgoingDatagram]) async throws {
        for datagram in datagrams {
            try await send(datagram)
        }
    }
}
