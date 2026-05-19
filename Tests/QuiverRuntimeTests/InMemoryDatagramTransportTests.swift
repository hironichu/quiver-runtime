import XCTest
@testable import QuiverRuntimeCore
@testable import QuiverRuntimeTesting

final class InMemoryDatagramTransportTests: XCTestCase {
    func testLifecycleAndSend() async throws {
        let transport = InMemoryDatagramTransport(
            configuration: .quicServer(port: 4433)
        )
        let remote = RuntimeSocketAddress(ip: .v4(0x7f00_0001), port: 9443)

        await XCTAssertNilAsync(await transport.localAddress)
        await XCTAssertThrowsErrorAsync(try await transport.send(.empty, to: remote))

        try await transport.start()

        let localAddress = await transport.localAddress
        XCTAssertEqual(localAddress, RuntimeSocketAddress(ip: .anyIPv4, port: 4433))

        try await transport.send(PacketBuffer(bytes: [1, 2, 3]), to: remote)

        XCTAssertEqual(
            transport.sentDatagrams,
            [OutgoingDatagram(buffer: PacketBuffer(bytes: [1, 2, 3]), remoteAddress: remote)]
        )

        await transport.stop()
        let stoppedLocalAddress = await transport.localAddress
        XCTAssertNil(stoppedLocalAddress)
        await XCTAssertThrowsErrorAsync(try await transport.send(.empty, to: remote))
    }

    func testInjectedInboundDatagramIsReceived() async throws {
        let transport = InMemoryDatagramTransport(
            configuration: .quicServer(port: 4433)
        )
        let remote = RuntimeSocketAddress(ip: .v4(0x7f00_0001), port: 9443)
        let incoming = IncomingDatagram(
            buffer: PacketBuffer(bytes: [9, 8, 7]),
            remoteAddress: remote,
            receivedAt: ContinuousClock.now,
            ecn: .ect0
        )

        try await transport.start()
        transport.injectInbound(incoming)

        var iterator = transport.incomingDatagrams.makeAsyncIterator()
        let received = await iterator.next()

        XCTAssertEqual(received, incoming)
    }
}

private func XCTAssertNilAsync<T>(
    _ expression: @autoclosure () async throws -> T?,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        let value = try await expression()
        XCTAssertNil(value, message(), file: file, line: line)
    } catch {
        XCTFail("Unexpected error: \(error)", file: file, line: line)
    }
}

private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("Expected error. \(message())", file: file, line: line)
    } catch {}
}
