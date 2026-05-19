#if os(Linux)
import Glibc
import Foundation
import QuiverRuntimeCore

public enum RuntimeIOThreadError: Error, Equatable, Sendable {
    case alreadyStarted
    case startFailed(errno: Int32)
    case affinityFailed(errno: Int32)
    case joinFailed(errno: Int32)
}

public struct RuntimeIOThreadConfiguration: Equatable, Sendable {
    public let name: String
    public let shardIndex: Int
    public let cpuAffinity: Int?

    public init(name: String, shardIndex: Int, cpuAffinity: Int? = nil) {
        precondition(shardIndex >= 0, "shardIndex must be non-negative")
        if let cpuAffinity {
            precondition(cpuAffinity >= 0, "cpuAffinity must be non-negative")
        }

        self.name = name
        self.shardIndex = shardIndex
        self.cpuAffinity = cpuAffinity
    }
}

final class RuntimeIOThread: @unchecked Sendable {
    private final class Context: @unchecked Sendable {
        let configuration: RuntimeIOThreadConfiguration
        let body: @Sendable () -> Void

        init(configuration: RuntimeIOThreadConfiguration, body: @escaping @Sendable () -> Void) {
            self.configuration = configuration
            self.body = body
        }

        func run() {
            if let cpu = configuration.cpuAffinity {
                Self.applyAffinity(cpu: cpu)
            }
            body()
        }

        private static func applyAffinity(cpu: Int) {
            #if x86_64 || arm64 || aarch64
            var set = cpu_set_t()
            CPU_ZERO(&set)
            CPU_SET(Int32(cpu), &set)
            _ = pthread_setaffinity_np(
                pthread_self(),
                MemoryLayout<cpu_set_t>.stride,
                &set
            )
            #else
            _ = cpu
            #endif
        }
    }

    private let configuration: RuntimeIOThreadConfiguration
    private let body: @Sendable () -> Void
    private let lock = NSLock()
    private var thread = pthread_t()
    private var started = false
    private var joined = false

    init(configuration: RuntimeIOThreadConfiguration, body: @escaping @Sendable () -> Void) {
        self.configuration = configuration
        self.body = body
    }

    deinit {
        if lock.withLock({ started && !joined }) {
            _ = join()
        }
    }

    func start() throws {
        let context = Context(configuration: configuration, body: body)
        let opaqueContext = Unmanaged.passRetained(context).toOpaque()

        let result = lock.withLock { () -> Int32 in
            guard !started else { return EALREADY }
            let created = pthread_create(
                &thread,
                nil,
                { rawContext in
                    guard let rawContext else { return nil }
                    let context = Unmanaged<Context>.fromOpaque(rawContext).takeRetainedValue()
                    context.run()
                    return nil
                },
                opaqueContext
            )
            if created == 0 {
                started = true
            }
            return created
        }

        if result == EALREADY {
            Unmanaged<Context>.fromOpaque(opaqueContext).release()
            throw RuntimeIOThreadError.alreadyStarted
        }
        guard result == 0 else {
            Unmanaged<Context>.fromOpaque(opaqueContext).release()
            throw RuntimeIOThreadError.startFailed(errno: result)
        }
    }

    func join() -> Result<Void, RuntimeIOThreadError> {
        let threadToJoin = lock.withLock { () -> pthread_t? in
            guard started && !joined else { return nil }
            joined = true
            return thread
        }

        guard let threadToJoin else { return .success(()) }
        let result = pthread_join(threadToJoin, nil)
        guard result == 0 else {
            return .failure(.joinFailed(errno: result))
        }
        return .success(())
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
