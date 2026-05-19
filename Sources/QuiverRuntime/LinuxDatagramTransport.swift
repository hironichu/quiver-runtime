#if os(Linux)
import Glibc
import Foundation
import QuiverRuntimeCore

public enum LinuxDatagramTransportError: Error, Equatable, Sendable {
    case alreadyStarted
    case notStarted
    case stopped
    case unsupportedAddress(RuntimeSocketAddress)
    case unsupportedBindAddress(DatagramTransportConfiguration.BindAddress)
    case syscallFailed(operation: String, errno: Int32)
    case partialDatagramSend(expected: Int, actual: Int)
}

final class LinuxDatagramTransport: DatagramTransport, @unchecked Sendable {
    private struct State {
        var lifecycleState: RuntimeLifecycleState = .initialized
        var fileDescriptor: Int32 = -1
        var localAddress: RuntimeSocketAddress?
        var receiveTask: Task<Void, Never>?
    }

    private let configuration: DatagramTransportConfiguration
    private let reactor: LinuxEpollReactor
    private let lock = NSLock()
    private var state = State()
    private let continuation: AsyncStream<IncomingDatagram>.Continuation

    let incomingDatagrams: AsyncStream<IncomingDatagram>

    var localAddress: RuntimeSocketAddress? {
        get async {
            lock.withLock { state.localAddress }
        }
    }

    init(configuration: DatagramTransportConfiguration, reactor: LinuxEpollReactor) {
        self.configuration = configuration
        self.reactor = reactor

        let streamAndContinuation = AsyncStream<IncomingDatagram>.makeStream(
            bufferingPolicy: .bufferingNewest(configuration.receiveQueueLimit)
        )
        self.incomingDatagrams = streamAndContinuation.stream
        self.continuation = streamAndContinuation.continuation
    }

    deinit {
        let cleanup = lock.withLock { () -> (Int32, Task<Void, Never>?) in
            let descriptor = state.fileDescriptor
            let task = state.receiveTask
            state.fileDescriptor = -1
            state.receiveTask = nil
            state.lifecycleState = .stopped
            return (descriptor, task)
        }
        cleanup.1?.cancel()
        if cleanup.0 >= 0 {
            _ = Glibc.close(cleanup.0)
        }
        continuation.finish()
    }

    func start() async throws {
        try lock.withLock {
            switch state.lifecycleState {
            case .initialized:
                state.lifecycleState = .starting
            case .starting, .running:
                throw LinuxDatagramTransportError.alreadyStarted
            case .stopping, .stopped:
                throw LinuxDatagramTransportError.stopped
            }
        }

        do {
            try await ensureReactorRunning()
            let descriptor = try Self.openSocket(configuration: configuration)
            do {
                try Self.bindSocket(descriptor, to: configuration.bindAddress)
                let localAddress = try Self.localAddress(for: descriptor)
                let receiveTask = Task { [weak self] in
                    guard let self else { return }
                    await self.receiveLoop(fileDescriptor: descriptor)
                }

                lock.withLock {
                    state.fileDescriptor = descriptor
                    state.localAddress = localAddress
                    state.receiveTask = receiveTask
                    state.lifecycleState = .running
                }
            } catch {
                _ = Glibc.close(descriptor)
                throw error
            }
        } catch {
            lock.withLock {
                if state.lifecycleState == .starting {
                    state.lifecycleState = .initialized
                }
            }
            throw error
        }
    }

    func stop() async {
        let cleanup = lock.withLock { () -> (Int32, Task<Void, Never>?) in
            guard state.lifecycleState == .running || state.lifecycleState == .starting else {
                state.lifecycleState = .stopped
                return (-1, nil)
            }
            state.lifecycleState = .stopping
            let descriptor = state.fileDescriptor
            let task = state.receiveTask
            state.fileDescriptor = -1
            state.localAddress = nil
            state.receiveTask = nil
            state.lifecycleState = .stopped
            return (descriptor, task)
        }

        cleanup.1?.cancel()
        if cleanup.0 >= 0 {
            _ = Glibc.close(cleanup.0)
        }
        _ = await cleanup.1?.value
        continuation.finish()
    }

    func send(_ datagram: OutgoingDatagram) async throws {
        let descriptor = try currentFileDescriptor()
        var address = try Self.makeSockaddr(from: datagram.remoteAddress, allowWildcard: false)
        let expectedCount = datagram.buffer.byteCount

        while true {
            let sent = datagram.buffer.withUnsafeReadableBytes { rawBuffer in
                withUnsafePointer(to: &address) { addressPointer in
                    addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                        Glibc.sendto(
                            descriptor,
                            rawBuffer.baseAddress,
                            rawBuffer.count,
                            0,
                            sockaddrPointer,
                            socklen_t(MemoryLayout<sockaddr_in>.stride)
                        )
                    }
                }
            }

            if sent >= 0 {
                guard sent == expectedCount else {
                    throw LinuxDatagramTransportError.partialDatagramSend(
                        expected: expectedCount,
                        actual: sent
                    )
                }
                return
            }

            let error = Glibc.errno
            if Self.isWouldBlock(error) {
                try await reactor.waitWritable(rawFileDescriptor: descriptor)
                continue
            }
            throw LinuxDatagramTransportError.syscallFailed(operation: "sendto", errno: error)
        }
    }

    func sendBatch(_ datagrams: [OutgoingDatagram]) async throws {
        for datagram in datagrams {
            try await send(datagram)
        }
    }

    private func receiveLoop(fileDescriptor: Int32) async {
        var buffer = [UInt8](repeating: 0, count: configuration.maxDatagramSize)

        while !Task.isCancelled {
            do {
                if let datagram = try await receiveOne(fileDescriptor: fileDescriptor, buffer: &buffer) {
                    continuation.yield(datagram)
                }
            } catch is CancellationError {
                return
            } catch {
                continuation.finish()
                return
            }
        }
    }

    private func receiveOne(
        fileDescriptor: Int32,
        buffer: inout [UInt8]
    ) async throws -> IncomingDatagram? {
        while true {
            var remoteAddress = sockaddr_in()
            var remoteAddressLength = socklen_t(MemoryLayout<sockaddr_in>.stride)
            let readCount = buffer.withUnsafeMutableBytes { rawBuffer in
                withUnsafeMutablePointer(to: &remoteAddress) { addressPointer in
                    addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                        Glibc.recvfrom(
                            fileDescriptor,
                            rawBuffer.baseAddress,
                            rawBuffer.count,
                            0,
                            sockaddrPointer,
                            &remoteAddressLength
                        )
                    }
                }
            }

            if readCount >= 0 {
                let remote = try Self.runtimeAddress(from: remoteAddress)
                let bytes = Array(buffer.prefix(readCount))
                return IncomingDatagram(
                    buffer: PacketBuffer(bytes: bytes),
                    remoteAddress: remote,
                    receivedAt: ContinuousClock().now,
                    ecn: .notECT
                )
            }

            let error = Glibc.errno
            if Self.isWouldBlock(error) {
                try await reactor.waitReadable(rawFileDescriptor: fileDescriptor)
                continue
            }
            throw LinuxDatagramTransportError.syscallFailed(operation: "recvfrom", errno: error)
        }
    }

    private func currentFileDescriptor() throws -> Int32 {
        try lock.withLock {
            switch state.lifecycleState {
            case .initialized:
                throw LinuxDatagramTransportError.notStarted
            case .starting:
                throw LinuxDatagramTransportError.notStarted
            case .running:
                guard state.fileDescriptor >= 0 else { throw LinuxDatagramTransportError.notStarted }
                return state.fileDescriptor
            case .stopping, .stopped:
                throw LinuxDatagramTransportError.stopped
            }
        }
    }

    private func ensureReactorRunning() async throws {
        switch await reactor.lifecycleState {
        case .initialized, .stopped:
            try await reactor.start()
        case .starting, .running:
            return
        case .stopping:
            throw ReactorError.notRunning
        }
    }

    private static func openSocket(configuration: DatagramTransportConfiguration) throws -> Int32 {
        let socketType = Int32(Glibc.SOCK_DGRAM.rawValue)
            | Int32(Glibc.SOCK_NONBLOCK.rawValue)
            | Int32(Glibc.SOCK_CLOEXEC.rawValue)
        let descriptor = Glibc.socket(AF_INET, socketType, 0)
        guard descriptor >= 0 else {
            throw LinuxDatagramTransportError.syscallFailed(operation: "socket", errno: Glibc.errno)
        }

        do {
            let socketOptions = RuntimeSocketPlatform.optionsForDatagramTransport(
                family: .ipv4,
                configuration: configuration
            )
            for option in socketOptions.options {
                try setSocketOption(descriptor, option: option)
            }
            return descriptor
        } catch {
            _ = Glibc.close(descriptor)
            throw error
        }
    }

    private static func setSocketOption(_ descriptor: Int32, option: RuntimeSocketOption) throws {
        var socketValue = option.value
        let result = withUnsafePointer(to: &socketValue) { pointer in
            Glibc.setsockopt(
                descriptor,
                option.level,
                option.name,
                pointer,
                socklen_t(MemoryLayout<Int32>.stride)
            )
        }
        guard result == 0 else {
            throw LinuxDatagramTransportError.syscallFailed(operation: "setsockopt(\(option.label))", errno: Glibc.errno)
        }
    }

    private static func bindSocket(
        _ descriptor: Int32,
        to bindAddress: DatagramTransportConfiguration.BindAddress
    ) throws {
        var address = try makeSockaddr(from: bindAddress)
        let result = withUnsafePointer(to: &address) { addressPointer in
            addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Glibc.bind(descriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.stride))
            }
        }
        guard result == 0 else {
            throw LinuxDatagramTransportError.syscallFailed(operation: "bind", errno: Glibc.errno)
        }
    }

    private static func localAddress(for descriptor: Int32) throws -> RuntimeSocketAddress {
        var address = sockaddr_in()
        var addressLength = socklen_t(MemoryLayout<sockaddr_in>.stride)
        let result = withUnsafeMutablePointer(to: &address) { addressPointer in
            addressPointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Glibc.getsockname(descriptor, sockaddrPointer, &addressLength)
            }
        }
        guard result == 0 else {
            throw LinuxDatagramTransportError.syscallFailed(operation: "getsockname", errno: Glibc.errno)
        }
        return try runtimeAddress(from: address)
    }

    private static func makeSockaddr(
        from bindAddress: DatagramTransportConfiguration.BindAddress
    ) throws -> sockaddr_in {
        switch bindAddress {
        case .any(let port), .ipv4Any(let port):
            return makeIPv4Address(ip: 0, port: port)
        case .ipv6Any:
            throw LinuxDatagramTransportError.unsupportedBindAddress(bindAddress)
        case .specific(let address):
            return try makeSockaddr(from: address, allowWildcard: true)
        }
    }

    private static func makeSockaddr(
        from address: RuntimeSocketAddress,
        allowWildcard: Bool
    ) throws -> sockaddr_in {
        switch address.ip {
        case .v4(let ip):
            return makeIPv4Address(ip: ip, port: address.port)
        case .anyIPv4 where allowWildcard:
            return makeIPv4Address(ip: 0, port: address.port)
        default:
            throw LinuxDatagramTransportError.unsupportedAddress(address)
        }
    }

    private static func makeIPv4Address(ip: UInt32, port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: ip.bigEndian)
        return address
    }

    private static func runtimeAddress(from address: sockaddr_in) throws -> RuntimeSocketAddress {
        guard Int32(address.sin_family) == AF_INET else {
            throw LinuxDatagramTransportError.syscallFailed(operation: "sockaddr_family", errno: EAFNOSUPPORT)
        }
        return RuntimeSocketAddress(
            ip: .v4(UInt32(bigEndian: address.sin_addr.s_addr)),
            port: UInt16(bigEndian: address.sin_port)
        )
    }

    private static func isWouldBlock(_ error: Int32) -> Bool {
        error == EAGAIN || error == EWOULDBLOCK
    }
}

private extension NSLock {
    func withLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        lock()
        defer { unlock() }
        return try body()
    }
}
#endif
