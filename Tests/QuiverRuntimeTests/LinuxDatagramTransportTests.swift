#if os(Linux)
import XCTest
@testable import QuiverRuntime
@testable import QuiverRuntimeCore

final class LinuxDatagramTransportTests: XCTestCase {
    func testStartBindsLocalAddress() async throws {
        let reactor = try LinuxEpollReactor()
        let transport = LinuxDatagramTransport(
            configuration: DatagramTransportConfiguration(bindAddress: .ipv4Any(port: 0)),
            reactor: reactor
        )

        try await transport.start()
        let maybeLocalAddress = await transport.localAddress
        let localAddress = try XCTUnwrap(maybeLocalAddress)

        XCTAssertEqual(localAddress.ip, .v4(0))
        XCTAssertNotEqual(localAddress.port, 0)

        await transport.stop()
        await reactor.stop()
    }

    func testSendBeforeStartThrows() async throws {
        let reactor = try LinuxEpollReactor()
        let transport = LinuxDatagramTransport(
            configuration: DatagramTransportConfiguration(bindAddress: .ipv4Any(port: 0)),
            reactor: reactor
        )

        do {
            try await transport.send(PacketBuffer(bytes: [1]), to: loopbackAddress(port: 9))
            XCTFail("send before start should throw")
        } catch LinuxDatagramTransportError.notStarted {
        } catch {
            XCTFail("unexpected error: \(error)")
        }

        await reactor.stop()
    }

    func testSendAfterStopThrows() async throws {
        let reactor = try LinuxEpollReactor()
        let transport = LinuxDatagramTransport(
            configuration: DatagramTransportConfiguration(bindAddress: .ipv4Any(port: 0)),
            reactor: reactor
        )

        try await transport.start()
        await transport.stop()

        do {
            try await transport.send(PacketBuffer(bytes: [1]), to: loopbackAddress(port: 9))
            XCTFail("send after stop should throw")
        } catch LinuxDatagramTransportError.stopped {
        } catch {
            XCTFail("unexpected error: \(error)")
        }

        await reactor.stop()
    }

    func testLoopbackSendReceive() async throws {
        let reactor = try LinuxEpollReactor()
        let receiver = LinuxDatagramTransport(
            configuration: DatagramTransportConfiguration(bindAddress: .ipv4Any(port: 0)),
            reactor: reactor
        )
        let sender = LinuxDatagramTransport(
            configuration: DatagramTransportConfiguration(bindAddress: .ipv4Any(port: 0)),
            reactor: reactor
        )

        try await receiver.start()
        try await sender.start()

        let maybeReceiverAddress = await receiver.localAddress
        let receiverAddress = try XCTUnwrap(maybeReceiverAddress)
        let destination = loopbackAddress(port: receiverAddress.port)
        let payload: [UInt8] = [0, 1, 2, 3, 5, 8, 13]

        try await sender.send(PacketBuffer(bytes: payload), to: destination)
        let datagram = try await nextDatagram(from: receiver.incomingDatagrams)

        XCTAssertEqual(datagram.buffer.bytes, payload)
        XCTAssertEqual(datagram.remoteAddress.ip, .v4(0x7f00_0001))
        XCTAssertNotEqual(datagram.remoteAddress.port, 0)

        await sender.stop()
        await receiver.stop()
        await reactor.stop()
    }

    func testRuntimeCreatesLinuxDatagramTransport() async throws {
        let runtime = try DefaultQuiverRuntime()
        let transport = try await runtime.makeDatagramTransport(
            configuration: DatagramTransportConfiguration(bindAddress: .ipv4Any(port: 0))
        )

        try await transport.start()
        let maybeLocalAddress = await transport.localAddress
        let localAddress = try XCTUnwrap(maybeLocalAddress)

        XCTAssertNotEqual(localAddress.port, 0)

        await transport.stop()
        await runtime.reactor.stop()
    }

    private func loopbackAddress(port: UInt16) -> RuntimeSocketAddress {
        RuntimeSocketAddress(ip: .v4(0x7f00_0001), port: port)
    }

    private func nextDatagram(
        from stream: AsyncStream<IncomingDatagram>,
        timeout: Duration = .seconds(2)
    ) async throws -> IncomingDatagram {
        enum WaitResult {
            case datagram(IncomingDatagram)
            case ended
            case timedOut
        }

        return try await withThrowingTaskGroup(of: WaitResult.self) { group in
            group.addTask {
                var iterator = stream.makeAsyncIterator()
                if let datagram = await iterator.next() {
                    return .datagram(datagram)
                }
                return .ended
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return .timedOut
            }

            let maybeResult = try await group.next()
            let result = try XCTUnwrap(maybeResult)
            group.cancelAll()

            switch result {
            case .datagram(let datagram):
                return datagram
            case .ended:
                throw DatagramTestError.streamEnded
            case .timedOut:
                throw DatagramTestError.timedOut
            }
        }
    }
}

private enum DatagramTestError: Error {
    case streamEnded
    case timedOut
}
#endif
