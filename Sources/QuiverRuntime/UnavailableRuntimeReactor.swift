import QuiverRuntimeCore

public struct UnavailableRuntimeReactor: RuntimeReactor, Sendable {
    public let events: AsyncStream<ReactorEvent>

    public init() {
        self.events = AsyncStream { continuation in
            continuation.finish()
        }
    }

    public var lifecycleState: RuntimeLifecycleState {
        get async { .stopped }
    }

    public func start() async throws {
        throw ReactorError.unsupportedPlatform
    }

    public func stop() async {}

    public func register(
        fileDescriptor: Int32,
        interest: ReactorInterest,
        token: ReactorToken
    ) async throws {
        throw ReactorError.unsupportedPlatform
    }

    public func reregister(
        fileDescriptor: Int32,
        interest: ReactorInterest,
        token: ReactorToken
    ) async throws {
        throw ReactorError.unsupportedPlatform
    }

    public func deregister(fileDescriptor: Int32) async throws {
        throw ReactorError.unsupportedPlatform
    }
}
