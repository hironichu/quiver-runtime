import QuiverRuntimeCore

#if os(Linux)
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#elseif os(macOS) || os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
import Darwin
#elseif os(Windows)
import WinSDK
import ucrt
#endif

public struct RuntimeSocketCapabilities: Equatable, Sendable {
    public let supportsIPv4: Bool
    public let supportsIPv6: Bool
    public let supportsDatagramTransport: Bool
    public let supportsECNReceive: Bool
    public let supportsECNSend: Bool
    public let supportsDontFragment: Bool
    public let supportsInterfaceMTUQuery: Bool
    public let supportsUDPGRO: Bool
    public let supportsUDPGSO: Bool

    public init(
        supportsIPv4: Bool,
        supportsIPv6: Bool,
        supportsDatagramTransport: Bool,
        supportsECNReceive: Bool,
        supportsECNSend: Bool,
        supportsDontFragment: Bool,
        supportsInterfaceMTUQuery: Bool,
        supportsUDPGRO: Bool,
        supportsUDPGSO: Bool
    ) {
        self.supportsIPv4 = supportsIPv4
        self.supportsIPv6 = supportsIPv6
        self.supportsDatagramTransport = supportsDatagramTransport
        self.supportsECNReceive = supportsECNReceive
        self.supportsECNSend = supportsECNSend
        self.supportsDontFragment = supportsDontFragment
        self.supportsInterfaceMTUQuery = supportsInterfaceMTUQuery
        self.supportsUDPGRO = supportsUDPGRO
        self.supportsUDPGSO = supportsUDPGSO
    }
}

public struct RuntimeSocketOption: Equatable, Sendable, CustomStringConvertible {
    public let level: Int32
    public let name: Int32
    public let value: Int32
    public let label: String

    public init(level: Int32, name: Int32, value: Int32, label: String) {
        self.level = level
        self.name = name
        self.value = value
        self.label = label
    }

    public var description: String {
        "\(label)(level=\(level), name=\(name), value=\(value))"
    }
}

public struct RuntimeSocketOptionSet: Equatable, Sendable {
    public let options: [RuntimeSocketOption]
    public let ecnEnabled: Bool
    public let dontFragmentEnabled: Bool

    public init(
        options: [RuntimeSocketOption],
        ecnEnabled: Bool,
        dontFragmentEnabled: Bool
    ) {
        self.options = options
        self.ecnEnabled = ecnEnabled
        self.dontFragmentEnabled = dontFragmentEnabled
    }
}

public enum RuntimeSocketAddressFamily: Equatable, Sendable {
    case ipv4
    case ipv6
}

public enum RuntimeSocketPlatform {
    public static var capabilities: RuntimeSocketCapabilities {
        RuntimeSocketCapabilities(
            supportsIPv4: supportsIPv4,
            supportsIPv6: supportsIPv6,
            supportsDatagramTransport: supportsDatagramTransport,
            supportsECNReceive: supportsECNReceive,
            supportsECNSend: supportsECNSend,
            supportsDontFragment: supportsDontFragment,
            supportsInterfaceMTUQuery: supportsInterfaceMTUQuery,
            supportsUDPGRO: supportsUDPGRO,
            supportsUDPGSO: supportsUDPGSO
        )
    }

    public static func optionsForDatagramTransport(
        family: RuntimeSocketAddressFamily,
        configuration: DatagramTransportConfiguration
    ) -> RuntimeSocketOptionSet {
        var options: [RuntimeSocketOption] = []
        var ecnEnabled = false

        if configuration.reuseAddress, let option = reuseAddressOption {
            options.append(option)
        }
        if configuration.reusePort, let option = reusePortOption {
            options.append(option)
        }
        if let option = receiveBufferSizeOption(value: Int32(configuration.receiveBufferSize)) {
            options.append(option)
        }
        if let option = sendBufferSizeOption(value: Int32(configuration.sendBufferSize)) {
            options.append(option)
        }

        if configuration.enableECN {
            switch family {
            case .ipv4:
                if let recv = ipv4ReceiveECNOption {
                    options.append(recv)
                    ecnEnabled = true
                }
            case .ipv6:
                if let recv = ipv6ReceiveECNOption {
                    options.append(recv)
                    ecnEnabled = true
                }
            }
        }

        return RuntimeSocketOptionSet(
            options: options,
            ecnEnabled: ecnEnabled,
            dontFragmentEnabled: false
        )
    }
}

private extension RuntimeSocketPlatform {
    static var supportsIPv4: Bool {
        #if os(Linux) || os(Android) || canImport(Darwin) || os(Windows)
        true
        #else
        false
        #endif
    }

    static var supportsIPv6: Bool {
        #if os(Linux) || os(Android) || canImport(Darwin) || os(Windows)
        true
        #else
        false
        #endif
    }

    static var supportsDatagramTransport: Bool {
        #if os(Linux)
        true
        #else
        false
        #endif
    }

    static var supportsECNReceive: Bool {
        #if os(Linux) || canImport(Darwin)
        true
        #else
        false
        #endif
    }

    static var supportsECNSend: Bool {
        #if os(Linux) || canImport(Darwin)
        true
        #else
        false
        #endif
    }

    static var supportsDontFragment: Bool {
        #if os(Linux) || canImport(Darwin) || os(Windows)
        true
        #else
        false
        #endif
    }

    static var supportsInterfaceMTUQuery: Bool {
        #if os(Linux) || canImport(Darwin)
        true
        #else
        false
        #endif
    }

    static var supportsUDPGRO: Bool {
        #if os(Linux)
        true
        #else
        false
        #endif
    }

    static var supportsUDPGSO: Bool {
        #if os(Linux)
        true
        #else
        false
        #endif
    }

    static var socketLevel: Int32 {
        #if os(Windows)
        Int32(SOL_SOCKET)
        #elseif os(Linux) || canImport(Darwin)
        Int32(SOL_SOCKET)
        #else
        0
        #endif
    }

    static var ipLevel: Int32 {
        #if os(Windows)
        0
        #elseif os(Linux) || canImport(Darwin)
        Int32(IPPROTO_IP)
        #else
        0
        #endif
    }

    static var ipv6Level: Int32 {
        #if os(Windows)
        41
        #elseif os(Linux) || canImport(Darwin)
        Int32(IPPROTO_IPV6)
        #else
        0
        #endif
    }

    static var reuseAddressOption: RuntimeSocketOption? {
        #if os(Linux) || canImport(Darwin) || os(Windows)
        RuntimeSocketOption(level: socketLevel, name: Int32(SO_REUSEADDR), value: 1, label: "SO_REUSEADDR")
        #else
        nil
        #endif
    }

    static var reusePortOption: RuntimeSocketOption? {
        #if os(Linux) || canImport(Darwin)
        RuntimeSocketOption(level: socketLevel, name: Int32(SO_REUSEPORT), value: 1, label: "SO_REUSEPORT")
        #else
        nil
        #endif
    }

    static func receiveBufferSizeOption(value: Int32) -> RuntimeSocketOption? {
        #if os(Linux) || canImport(Darwin) || os(Windows)
        RuntimeSocketOption(level: socketLevel, name: Int32(SO_RCVBUF), value: value, label: "SO_RCVBUF")
        #else
        nil
        #endif
    }

    static func sendBufferSizeOption(value: Int32) -> RuntimeSocketOption? {
        #if os(Linux) || canImport(Darwin) || os(Windows)
        RuntimeSocketOption(level: socketLevel, name: Int32(SO_SNDBUF), value: value, label: "SO_SNDBUF")
        #else
        nil
        #endif
    }

    static var ipv4ReceiveECNOption: RuntimeSocketOption? {
        #if os(Linux) || canImport(Darwin)
        RuntimeSocketOption(level: ipLevel, name: Int32(IP_RECVTOS), value: 1, label: "IP_RECVTOS")
        #else
        nil
        #endif
    }

    static var ipv6ReceiveECNOption: RuntimeSocketOption? {
        #if os(Linux) || canImport(Darwin)
        RuntimeSocketOption(level: ipv6Level, name: Int32(IPV6_RECVTCLASS), value: 1, label: "IPV6_RECVTCLASS")
        #else
        nil
        #endif
    }
}
