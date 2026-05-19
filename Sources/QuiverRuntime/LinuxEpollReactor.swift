#if os(Linux)
import Glibc
import Foundation
import QuiverRuntimeCore
import _QuiverRuntimeCSyscall

private enum LinuxSyscall {
    static func epoll_create1(_ flags: Int32) -> Int32 {
        qvr_epoll_create1(flags)
    }

    static func epoll_ctl(
        _ epollFd: Int32,
        _ operation: Int32,
        _ fileDescriptor: Int32,
        _ event: UnsafeRawPointer?
    ) -> Int32 {
        qvr_epoll_ctl(epollFd, operation, fileDescriptor, event)
    }

    static func epoll_pwait(
        _ epollFd: Int32,
        _ events: UnsafeMutableRawPointer,
        _ maxEvents: Int32,
        _ timeoutMilliseconds: Int32
    ) -> Int32 {
        qvr_epoll_pwait(epollFd, events, maxEvents, timeoutMilliseconds)
    }

    static func eventfd(_ initialValue: UInt32, _ flags: Int32) -> Int32 {
        qvr_eventfd2(initialValue, flags)
    }
}

private enum LinuxEpollConstants {
    static let epollIn: UInt32 = 0x001
    static let epollOut: UInt32 = 0x004
    static let epollErr: UInt32 = 0x008
    static let epollHup: UInt32 = 0x010
    static let epollOneShot: UInt32 = 0x4000_0000
    static let epollEt: UInt32 = 0x8000_0000

    static let ctlAdd: Int32 = 1
    static let ctlDel: Int32 = 2
    static let ctlMod: Int32 = 3

    static let closeOnExec: Int32 = 0o2000000
    static let nonBlocking: Int32 = 0o0004000

    static let packedEventSize = 12
}

public final class LinuxEpollReactor: RuntimeReactor, @unchecked Sendable {
    private enum Constants {
        static let maxEvents = 1024
        static let wakeupToken: UInt64 = 0
        static let readinessTokenBase: UInt64 = 1 << 63
    }

    private struct State {
        var lifecycleState: RuntimeLifecycleState = .initialized
        var ioThread: RuntimeIOThread?
        var shouldStopLoop = false
        var nextReadinessToken: UInt64 = Constants.readinessTokenBase
        var readinessWaiters: [UInt64: ReadinessWaiter] = [:]
        var readinessTokensByFileDescriptor: [Int32: UInt64] = [:]
        var readinessRegisteredFileDescriptors: Set<Int32> = []
    }

    private struct ReadinessWaiter {
        let fileDescriptor: Int32
        let interest: ReactorInterest
        let continuation: CheckedContinuation<ReactorEvent, Error>
    }

    private let epollFd: Int32
    private let wakeupFd: Int32
    private let lock = NSLock()
    private var state = State()
    private let continuation: AsyncStream<ReactorEvent>.Continuation

    public let events: AsyncStream<ReactorEvent>

    public init() throws {
        let epollFd = LinuxSyscall.epoll_create1(LinuxEpollConstants.closeOnExec)
        guard epollFd >= 0 else {
            throw ReactorError.syscallFailed(operation: "epoll_create1", errno: Glibc.errno)
        }

        let wakeupFd = LinuxSyscall.eventfd(
            0,
            LinuxEpollConstants.nonBlocking | LinuxEpollConstants.closeOnExec
        )
        guard wakeupFd >= 0 else {
            let savedErrno = Glibc.errno
            _ = Glibc.close(epollFd)
            throw ReactorError.syscallFailed(operation: "eventfd", errno: savedErrno)
        }

        self.epollFd = epollFd
        self.wakeupFd = wakeupFd

        let streamAndContinuation = AsyncStream<ReactorEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(4096)
        )
        self.events = streamAndContinuation.stream
        self.continuation = streamAndContinuation.continuation

        do {
            try Self.control(
                epollFd: epollFd,
                operation: LinuxEpollConstants.ctlAdd,
                fileDescriptor: wakeupFd,
                interest: [.readable],
                token: Constants.wakeupToken
            )
        } catch {
            _ = Glibc.close(wakeupFd)
            _ = Glibc.close(epollFd)
            throw error
        }
    }

    deinit {
        let ioThread = lock.withLock { () -> RuntimeIOThread? in
            state.shouldStopLoop = true
            let ioThread = state.ioThread
            state.ioThread = nil
            return ioThread
        }
        signalWakeup()
        _ = ioThread?.join()
        _ = Glibc.close(wakeupFd)
        _ = Glibc.close(epollFd)
        continuation.finish()
    }

    public var lifecycleState: RuntimeLifecycleState {
        get async {
            lock.withLock { state.lifecycleState }
        }
    }

    public func start() async throws {
        try lock.withLock {
            switch state.lifecycleState {
            case .initialized, .stopped:
                state.lifecycleState = .starting
            case .starting, .running:
                throw ReactorError.alreadyRunning
            case .stopping:
                throw ReactorError.notRunning
            }

            state.shouldStopLoop = false
            let ioThread = RuntimeIOThread(
                configuration: RuntimeIOThreadConfiguration(
                    name: "qvr-epoll",
                    shardIndex: 0
                )
            ) { [weak self] in
                self?.runLoop()
            }
            try ioThread.start()
            state.ioThread = ioThread
            state.lifecycleState = .running
        }
    }

    public func stop() async {
        let ioThread = lock.withLock { () -> RuntimeIOThread? in
            guard state.lifecycleState == .running || state.lifecycleState == .starting else {
                state.lifecycleState = .stopped
                return nil
            }

            state.lifecycleState = .stopping
            state.shouldStopLoop = true
            let ioThread = state.ioThread
            state.ioThread = nil
            return ioThread
        }

        signalWakeup()
        _ = ioThread?.join()

        let waitersAndDescriptors = lock.withLock { () -> ([ReadinessWaiter], [Int32]) in
            state.lifecycleState = .stopped
            let waiters = Array(state.readinessWaiters.values)
            let descriptors = Array(state.readinessRegisteredFileDescriptors)
            state.readinessWaiters.removeAll()
            state.readinessTokensByFileDescriptor.removeAll()
            state.readinessRegisteredFileDescriptors.removeAll()
            return (waiters, descriptors)
        }
        for descriptor in waitersAndDescriptors.1 {
            _ = LinuxSyscall.epoll_ctl(epollFd, LinuxEpollConstants.ctlDel, descriptor, nil)
        }
        for waiter in waitersAndDescriptors.0 {
            waiter.continuation.resume(throwing: ReactorError.notRunning)
        }
        continuation.finish()
    }

    public func register(
        fileDescriptor: Int32,
        interest: ReactorInterest,
        token: ReactorToken
    ) async throws {
        try ensureRunning()
        try Self.control(
            epollFd: epollFd,
            operation: LinuxEpollConstants.ctlAdd,
            fileDescriptor: fileDescriptor,
            interest: interest,
            token: token.rawValue
        )
    }

    public func register(
        fileDescriptor: borrowing OwnedFileDescriptor,
        interest: ReactorInterest,
        token: ReactorToken
    ) async throws -> ReactorRegistration {
        let rawDescriptor = try fileDescriptor.withBorrowedRawDescriptor { descriptor in
            guard descriptor >= 0 else { throw FileDescriptorError.invalidDescriptor }
            return descriptor
        }
        try await register(fileDescriptor: rawDescriptor, interest: interest, token: token)
        return ReactorRegistration(reactor: self, fileDescriptor: rawDescriptor)
    }

    public func reregister(
        fileDescriptor: Int32,
        interest: ReactorInterest,
        token: ReactorToken
    ) async throws {
        try ensureRunning()
        try Self.control(
            epollFd: epollFd,
            operation: LinuxEpollConstants.ctlMod,
            fileDescriptor: fileDescriptor,
            interest: interest,
            token: token.rawValue
        )
    }

    public func deregister(fileDescriptor: Int32) async throws {
        try ensureRunning()
        guard LinuxSyscall.epoll_ctl(epollFd, LinuxEpollConstants.ctlDel, fileDescriptor, nil) == 0 else {
            throw ReactorError.syscallFailed(operation: "epoll_ctl_del", errno: Glibc.errno)
        }
    }

    func deregisterFromRegistrationDeinit(fileDescriptor: Int32) {
        _ = LinuxSyscall.epoll_ctl(epollFd, LinuxEpollConstants.ctlDel, fileDescriptor, nil)
    }

    public func waitReadable(fileDescriptor: borrowing OwnedFileDescriptor) async throws {
        _ = try await wait(fileDescriptor: fileDescriptor, interest: [.readable])
    }

    public func waitWritable(fileDescriptor: borrowing OwnedFileDescriptor) async throws {
        _ = try await wait(fileDescriptor: fileDescriptor, interest: [.writable])
    }

    func waitReadable(rawFileDescriptor: Int32) async throws {
        _ = try await wait(rawFileDescriptor: rawFileDescriptor, interest: [.readable])
    }

    func waitWritable(rawFileDescriptor: Int32) async throws {
        _ = try await wait(rawFileDescriptor: rawFileDescriptor, interest: [.writable])
    }

    public func wait(
        fileDescriptor: borrowing OwnedFileDescriptor,
        interest: ReactorInterest
    ) async throws -> ReactorEvent {
        let rawDescriptor = try fileDescriptor.withBorrowedRawDescriptor { descriptor in
            guard descriptor >= 0 else { throw FileDescriptorError.invalidDescriptor }
            return descriptor
        }

        return try await wait(rawFileDescriptor: rawDescriptor, interest: interest)
    }

    func wait(rawFileDescriptor: Int32, interest: ReactorInterest) async throws -> ReactorEvent {
        guard rawFileDescriptor >= 0 else { throw FileDescriptorError.invalidDescriptor }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    let registration = try installReadinessWaiter(
                        fileDescriptor: rawFileDescriptor,
                        interest: interest,
                        continuation: continuation
                    )
                    try Self.control(
                        epollFd: epollFd,
                        operation: registration.operation,
                        fileDescriptor: rawFileDescriptor,
                        interest: interest,
                        token: registration.token,
                        oneShot: true
                    )
                } catch {
                    removeReadinessWaiter(fileDescriptor: rawFileDescriptor, removeRegistration: true)
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            cancelReadinessWaiter(fileDescriptor: rawFileDescriptor)
        }
    }

    private func ensureRunning() throws {
        let isRunning = lock.withLock { state.lifecycleState == .running }
        guard isRunning else { throw ReactorError.notRunning }
    }

    private func installReadinessWaiter(
        fileDescriptor: Int32,
        interest: ReactorInterest,
        continuation: CheckedContinuation<ReactorEvent, Error>
    ) throws -> (token: UInt64, operation: Int32) {
        try lock.withLock {
            guard state.lifecycleState == .running else { throw ReactorError.notRunning }
            guard state.readinessTokensByFileDescriptor[fileDescriptor] == nil else {
                throw ReactorError.readinessWaitAlreadyRegistered(fileDescriptor: fileDescriptor)
            }

            let token = state.nextReadinessToken
            state.nextReadinessToken &+= 1
            if state.nextReadinessToken == 0 {
                state.nextReadinessToken = Constants.readinessTokenBase
            }

            state.readinessWaiters[token] = ReadinessWaiter(
                fileDescriptor: fileDescriptor,
                interest: interest,
                continuation: continuation
            )
            state.readinessTokensByFileDescriptor[fileDescriptor] = token
            let operation: Int32
            if state.readinessRegisteredFileDescriptors.contains(fileDescriptor) {
                operation = LinuxEpollConstants.ctlMod
            } else {
                state.readinessRegisteredFileDescriptors.insert(fileDescriptor)
                operation = LinuxEpollConstants.ctlAdd
            }
            return (token, operation)
        }
    }

    private func removeReadinessWaiter(fileDescriptor: Int32, removeRegistration: Bool) {
        lock.withLock {
            guard let token = state.readinessTokensByFileDescriptor.removeValue(forKey: fileDescriptor) else {
                return
            }
            state.readinessWaiters.removeValue(forKey: token)
            if removeRegistration {
                state.readinessRegisteredFileDescriptors.remove(fileDescriptor)
            }
        }
    }

    private func cancelReadinessWaiter(fileDescriptor: Int32) {
        let waiter = lock.withLock { () -> ReadinessWaiter? in
            guard let token = state.readinessTokensByFileDescriptor.removeValue(forKey: fileDescriptor) else {
                return nil
            }
            let waiter = state.readinessWaiters.removeValue(forKey: token)
            state.readinessRegisteredFileDescriptors.remove(fileDescriptor)
            return waiter
        }

        guard let waiter else { return }
        _ = LinuxSyscall.epoll_ctl(epollFd, LinuxEpollConstants.ctlDel, fileDescriptor, nil)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func completeReadinessWaiter(token: UInt64, event: ReactorEvent) -> Bool {
        let waiter = lock.withLock { () -> ReadinessWaiter? in
            guard let waiter = state.readinessWaiters.removeValue(forKey: token) else {
                return nil
            }
            state.readinessTokensByFileDescriptor.removeValue(forKey: waiter.fileDescriptor)
            return waiter
        }

        guard let waiter else { return false }
        waiter.continuation.resume(returning: event)
        return true
    }

    private func runLoop() {
        var eventBuffer = [UInt8](
            repeating: 0,
            count: Constants.maxEvents * LinuxEpollConstants.packedEventSize
        )

        while !shouldStopLoop() {
            let readyCount = eventBuffer.withUnsafeMutableBytes { rawBuffer in
                LinuxSyscall.epoll_pwait(
                    epollFd,
                    rawBuffer.baseAddress!,
                    Int32(Constants.maxEvents),
                    -1
                )
            }

            if readyCount < 0 {
                if Glibc.errno == EINTR { continue }
                continue
            }

            if readyCount == 0 { continue }

            for index in 0..<Int(readyCount) {
                let offset = index * LinuxEpollConstants.packedEventSize
                let events = eventBuffer.loadUnalignedUInt32(at: offset)
                let token = eventBuffer.loadUnalignedUInt64(at: offset + 4)

                if token == Constants.wakeupToken {
                    drainWakeup()
                    continue
                }

                guard token != Constants.wakeupToken else {
                    continue
                }
                let reactorToken = ReactorToken(rawValue: token)

                let event = ReactorEvent(
                    token: reactorToken,
                    flags: Self.eventFlags(from: events)
                )

                if token >= Constants.readinessTokenBase,
                   completeReadinessWaiter(token: token, event: event) {
                    continue
                }

                continuation.yield(event)
            }
        }
    }

    private func shouldStopLoop() -> Bool {
        lock.withLock { state.shouldStopLoop }
    }

    private func signalWakeup() {
        var value: UInt64 = 1
        withUnsafePointer(to: &value) { pointer in
            _ = Glibc.write(wakeupFd, pointer, MemoryLayout<UInt64>.size)
        }
    }

    private func drainWakeup() {
        var value: UInt64 = 0
        while true {
            let result = withUnsafeMutablePointer(to: &value) { pointer in
                Glibc.read(wakeupFd, pointer, MemoryLayout<UInt64>.size)
            }
            if result < 0 && Glibc.errno == EAGAIN { return }
            if result <= 0 { return }
        }
    }

    private static func control(
        epollFd: Int32,
        operation: Int32,
        fileDescriptor: Int32,
        interest: ReactorInterest,
        token: UInt64
    ) throws {
        try control(
            epollFd: epollFd,
            operation: operation,
            fileDescriptor: fileDescriptor,
            interest: interest,
            token: token,
            oneShot: false
        )
    }

    private static func control(
        epollFd: Int32,
        operation: Int32,
        fileDescriptor: Int32,
        interest: ReactorInterest,
        token: UInt64,
        oneShot: Bool
    ) throws {
        var event = [UInt8](repeating: 0, count: LinuxEpollConstants.packedEventSize)
        event.storeUnaligned(epollEvents(from: interest, oneShot: oneShot), at: 0)
        event.storeUnaligned(token, at: 4)

        let result = event.withUnsafeBytes { rawBuffer in
            LinuxSyscall.epoll_ctl(epollFd, operation, fileDescriptor, rawBuffer.baseAddress)
        }
        guard result == 0 else {
            throw ReactorError.syscallFailed(operation: "epoll_ctl", errno: Glibc.errno)
        }
    }

    private static func epollEvents(from interest: ReactorInterest, oneShot: Bool = false) -> UInt32 {
        var events: UInt32 = 0
        if interest.contains(.readable) { events |= LinuxEpollConstants.epollIn }
        if interest.contains(.writable) { events |= LinuxEpollConstants.epollOut }
        if interest.contains(.edgeTriggered) { events |= LinuxEpollConstants.epollEt }
        if oneShot { events |= LinuxEpollConstants.epollOneShot }
        return events
    }

    private static func eventFlags(from events: UInt32) -> ReactorEvent.Flags {
        var flags: ReactorEvent.Flags = []
        if events & LinuxEpollConstants.epollIn != 0 { flags.insert(.readable) }
        if events & LinuxEpollConstants.epollOut != 0 { flags.insert(.writable) }
        if events & LinuxEpollConstants.epollErr != 0 { flags.insert(.error) }
        if events & LinuxEpollConstants.epollHup != 0 { flags.insert(.hangup) }
        return flags
    }
}

private extension Array where Element == UInt8 {
    func loadUnalignedUInt32(at offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }

    func loadUnalignedUInt64(at offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for byteOffset in 0..<8 {
            value |= UInt64(self[offset + byteOffset]) << UInt64(byteOffset * 8)
        }
        return value
    }

    mutating func storeUnaligned(_ value: UInt32, at offset: Int) {
        self[offset] = UInt8(truncatingIfNeeded: value)
        self[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        self[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        self[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }

    mutating func storeUnaligned(_ value: UInt64, at offset: Int) {
        for byteOffset in 0..<8 {
            self[offset + byteOffset] = UInt8(truncatingIfNeeded: value >> UInt64(byteOffset * 8))
        }
    }
}

private extension NSLock {
    func withLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        lock()
        defer { unlock() }
        return try body()
    }
}
#endif
