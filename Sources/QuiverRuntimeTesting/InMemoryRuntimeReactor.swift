import QuiverRuntimeCore

public actor InMemoryRuntimeReactor: RuntimeReactor {
    private var state: RuntimeLifecycleState = .initialized
    private let continuation: AsyncStream<ReactorEvent>.Continuation

    public let events: AsyncStream<ReactorEvent>

    public init() {
        let streamAndContinuation = AsyncStream<ReactorEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(1024)
        )
        self.events = streamAndContinuation.stream
        self.continuation = streamAndContinuation.continuation
    }

    public var lifecycleState: RuntimeLifecycleState {
        state
    }

    public func start() async throws {
        switch state {
        case .initialized, .stopped:
            state = .running
        case .starting, .running:
            throw ReactorError.alreadyRunning
        case .stopping:
            throw ReactorError.notRunning
        }
    }

    public func stop() async {
        state = .stopped
        continuation.finish()
    }

    public func register(
        fileDescriptor: Int32,
        interest: ReactorInterest,
        token: ReactorToken
    ) async throws {
        guard state == .running else { throw ReactorError.notRunning }
    }

    public func reregister(
        fileDescriptor: Int32,
        interest: ReactorInterest,
        token: ReactorToken
    ) async throws {
        guard state == .running else { throw ReactorError.notRunning }
    }

    public func deregister(fileDescriptor: Int32) async throws {
        guard state == .running else { throw ReactorError.notRunning }
    }

    public func inject(_ event: ReactorEvent) {
        continuation.yield(event)
    }
}
