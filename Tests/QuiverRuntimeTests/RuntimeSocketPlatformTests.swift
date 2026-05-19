import XCTest
@testable import QuiverRuntime
@testable import QuiverRuntimeCore

final class RuntimeSocketPlatformTests: XCTestCase {
    func testCurrentPlatformCapabilitiesAreConsistent() {
        let capabilities = RuntimeSocketPlatform.capabilities

        #if os(Linux)
        XCTAssertTrue(capabilities.supportsIPv4)
        XCTAssertTrue(capabilities.supportsIPv6)
        XCTAssertTrue(capabilities.supportsDatagramTransport)
        XCTAssertTrue(capabilities.supportsECNReceive)
        XCTAssertTrue(capabilities.supportsECNSend)
        XCTAssertTrue(capabilities.supportsDontFragment)
        XCTAssertTrue(capabilities.supportsInterfaceMTUQuery)
        XCTAssertTrue(capabilities.supportsUDPGRO)
        XCTAssertTrue(capabilities.supportsUDPGSO)
        #else
        XCTAssertEqual(capabilities.supportsDatagramTransport, false)
        #endif
    }

    func testDatagramSocketOptionsIncludeConfiguredBaseOptions() {
        let configuration = DatagramTransportConfiguration(
            bindAddress: .ipv4Any(port: 0),
            reuseAddress: true,
            reusePort: true,
            receiveBufferSize: 131_072,
            sendBufferSize: 262_144,
            enableECN: false
        )

        let options = RuntimeSocketPlatform.optionsForDatagramTransport(
            family: .ipv4,
            configuration: configuration
        )
        let labels = Set(options.options.map(\.label))

        XCTAssertTrue(labels.contains("SO_REUSEADDR"))
        #if os(Linux) || canImport(Darwin)
        XCTAssertTrue(labels.contains("SO_REUSEPORT"))
        #endif
        XCTAssertTrue(labels.contains("SO_RCVBUF"))
        XCTAssertTrue(labels.contains("SO_SNDBUF"))
        XCTAssertFalse(options.ecnEnabled)
    }

    func testDatagramSocketOptionsReflectECNSupport() {
        let configuration = DatagramTransportConfiguration(
            bindAddress: .ipv4Any(port: 0),
            enableECN: true
        )

        let options = RuntimeSocketPlatform.optionsForDatagramTransport(
            family: .ipv4,
            configuration: configuration
        )
        let labels = Set(options.options.map(\.label))

        #if os(Linux) || canImport(Darwin)
        XCTAssertTrue(options.ecnEnabled)
        XCTAssertTrue(labels.contains("IP_RECVTOS"))
        #else
        XCTAssertFalse(options.ecnEnabled)
        XCTAssertFalse(labels.contains("IP_RECVTOS"))
        #endif
    }
}
