#if os(Linux)
import QuiverRuntimeCore

public struct ReactorRegistration: ~Copyable {
    private let reactor: LinuxEpollReactor
    private var fileDescriptor: Int32

    init(reactor: LinuxEpollReactor, fileDescriptor: Int32) {
        self.reactor = reactor
        self.fileDescriptor = fileDescriptor
    }

    public borrowing func isActive() -> Bool {
        fileDescriptor >= 0
    }

    public consuming func deregister() async throws {
        let descriptor = takeFileDescriptor()
        guard descriptor >= 0 else { return }
        try await reactor.deregister(fileDescriptor: descriptor)
    }

    deinit {
        if fileDescriptor >= 0 {
            reactor.deregisterFromRegistrationDeinit(fileDescriptor: fileDescriptor)
        }
    }

    private mutating func takeFileDescriptor() -> Int32 {
        let descriptor = fileDescriptor
        fileDescriptor = -1
        return descriptor
    }
}
#endif
