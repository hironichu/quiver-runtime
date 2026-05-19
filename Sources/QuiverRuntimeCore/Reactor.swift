public struct ReactorToken: RawRepresentable, Equatable, Hashable, Sendable {
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        precondition(rawValue != 0, "reactor token 0 is reserved for runtime wakeups")
        self.rawValue = rawValue
    }
}

public struct ReactorInterest: OptionSet, Equatable, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let readable = ReactorInterest(rawValue: 1 << 0)
    public static let writable = ReactorInterest(rawValue: 1 << 1)
    public static let edgeTriggered = ReactorInterest(rawValue: 1 << 2)
}

public struct ReactorEvent: Equatable, Sendable {
    public struct Flags: OptionSet, Equatable, Sendable {
        public let rawValue: UInt32

        public init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        public static let readable = Flags(rawValue: 1 << 0)
        public static let writable = Flags(rawValue: 1 << 1)
        public static let error = Flags(rawValue: 1 << 2)
        public static let hangup = Flags(rawValue: 1 << 3)
    }

    public let token: ReactorToken
    public let flags: Flags

    public init(token: ReactorToken, flags: Flags) {
        self.token = token
        self.flags = flags
    }
}

public enum ReactorError: Error, Equatable, Sendable {
    case alreadyRunning
    case notRunning
    case unsupportedPlatform
    case readinessWaitAlreadyRegistered(fileDescriptor: Int32)
    case syscallFailed(operation: String, errno: Int32)
}

public protocol RuntimeReactor: Sendable {
    var lifecycleState: RuntimeLifecycleState { get async }
    var events: AsyncStream<ReactorEvent> { get }

    func start() async throws
    func stop() async
    func register(fileDescriptor: Int32, interest: ReactorInterest, token: ReactorToken) async throws
    func reregister(fileDescriptor: Int32, interest: ReactorInterest, token: ReactorToken) async throws
    func deregister(fileDescriptor: Int32) async throws
}
