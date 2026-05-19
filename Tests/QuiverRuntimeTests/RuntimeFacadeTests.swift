import XCTest
@testable import QuiverRuntime
@testable import QuiverRuntimeCore
@testable import QuiverRuntimeTesting

final class RuntimeFacadeTests: XCTestCase {
    func testDefaultRuntimeCreatesPlatformDatagramTransportWhenAvailable() async throws {
        let runtime = try DefaultQuiverRuntime()

        #if os(Linux)
        let transport = try await runtime.makeDatagramTransport(
            configuration: DatagramTransportConfiguration(bindAddress: .ipv4Any(port: 0))
        )
        try await transport.start()
        let localAddress = await transport.localAddress
        XCTAssertNotNil(localAddress)
        await transport.stop()
        await runtime.reactor.stop()
        #else
        do {
            _ = try await runtime.makeDatagramTransport(configuration: .quicServer(port: 4433))
            XCTFail("Expected missing backend error")
        } catch let error as RuntimeFeatureUnavailable {
            XCTAssertEqual(error, .datagramTransportBackendNotLinked)
        }
        #endif
    }

    func testInMemoryRuntimeCreatesDatagramTransport() async throws {
        let runtime = InMemoryQuiverRuntime()
        let transport = try await runtime.makeDatagramTransport(configuration: .quicServer(port: 4433))

        try await transport.start()
        let localAddress = await transport.localAddress
        XCTAssertEqual(localAddress, RuntimeSocketAddress(ip: .anyIPv4, port: 4433))
    }
}
