public struct RuntimeIPv6Address: Equatable, Hashable, Sendable {
    public static let byteCount = 16

    public let bytes: [UInt8]

    public init(bytes: [UInt8]) {
        precondition(bytes.count == Self.byteCount, "IPv6 addresses must contain exactly 16 bytes")
        self.bytes = bytes
    }
}

public struct RuntimeSocketAddress: Equatable, Hashable, Sendable {
    public enum IP: Equatable, Hashable, Sendable {
        case v4(UInt32)
        case v6(RuntimeIPv6Address)
        case anyIPv4
        case anyIPv6
    }

    public let ip: IP
    public let port: UInt16

    public init(ip: IP, port: UInt16) {
        self.ip = ip
        self.port = port
    }
}

public enum RuntimeECNCodepoint: UInt8, Equatable, Hashable, Sendable {
    case notECT = 0
    case ect1 = 1
    case ect0 = 2
    case ce = 3
}
