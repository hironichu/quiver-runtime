#if os(Linux)
import Glibc
import Foundation
import NIOCore
import NIOPosix
import QuiverRuntime
import QuiverRuntimeCore

@main
struct QuiverRuntimeBenchmarks {
    static func main() async throws {
        let configuration = BenchmarkConfiguration(arguments: CommandLine.arguments)

        switch configuration.benchmark {
        case .reactorPingPong:
            try await ReactorPingPongBenchmark(configuration: configuration).run()
        case .reactorWaitPingPong:
            try await ReactorWaitPingPongBenchmark(configuration: configuration).run()
        case .nioPipePingPong:
            try await NIOPipePingPongBenchmark(configuration: configuration).run()
        }
    }
}

private enum BenchmarkKind: String {
    case reactorPingPong = "reactor-ping-pong"
    case reactorWaitPingPong = "reactor-wait-ping-pong"
    case nioPipePingPong = "nio-pipe-ping-pong"
}

private struct BenchmarkConfiguration {
    let benchmark: BenchmarkKind
    let iterations: Int
    let warmupIterations: Int

    init(arguments: [String]) {
        self.benchmark = arguments.value(after: "--benchmark").flatMap(BenchmarkKind.init(rawValue:)) ?? .reactorPingPong
        self.iterations = arguments.intValue(after: "--iterations") ?? 100_000
        self.warmupIterations = arguments.intValue(after: "--warmup") ?? 10_000
    }
}

private struct ReactorPingPongBenchmark {
    let configuration: BenchmarkConfiguration

    func run() async throws {
        let reactor = try LinuxEpollReactor()
        var pipeFds: [Int32] = [0, 0]
        guard pipe(&pipeFds) == 0 else {
            throw BenchmarkError.syscallFailed("pipe", Glibc.errno)
        }

        let readEnd = try OwnedFileDescriptor(owning: pipeFds[0])
        let writeEnd = try OwnedFileDescriptor(owning: pipeFds[1])

        try await reactor.start()
        let registration = try await reactor.register(
            fileDescriptor: readEnd,
            interest: [.readable],
            token: ReactorToken(rawValue: 1)
        )

        var iterator = reactor.events.makeAsyncIterator()

        for _ in 0..<configuration.warmupIterations {
            _ = try await runIteration(
                readEnd: readEnd,
                writeEnd: writeEnd,
                iterator: &iterator,
                record: false
            )
        }

        var samples = ContiguousArray<UInt64>()
        samples.reserveCapacity(configuration.iterations)

        let benchmarkStart = monotonicNanoseconds()
        for _ in 0..<configuration.iterations {
            let latency = try await runIteration(
                readEnd: readEnd,
                writeEnd: writeEnd,
                iterator: &iterator,
                record: true
            )
            samples.append(latency)
        }
        let benchmarkEnd = monotonicNanoseconds()

        try await registration.deregister()
        await reactor.stop()

        let result = BenchmarkResult(
            name: configuration.benchmark.rawValue,
            iterations: configuration.iterations,
            totalNanoseconds: benchmarkEnd - benchmarkStart,
            samples: samples
        )
        result.printReport()
    }

    private func runIteration(
        readEnd: borrowing OwnedFileDescriptor,
        writeEnd: borrowing OwnedFileDescriptor,
        iterator: inout AsyncStream<ReactorEvent>.AsyncIterator,
        record: Bool
    ) async throws -> UInt64 {
        let start = record ? monotonicNanoseconds() : 0
        try writeByte(to: writeEnd)

        guard let event = await iterator.next() else {
            throw BenchmarkError.reactorStopped
        }
        guard event.flags.contains(.readable) else {
            throw BenchmarkError.unexpectedEvent(event)
        }

        try drainByte(from: readEnd)
        return record ? monotonicNanoseconds() - start : 0
    }

    private func writeByte(to descriptor: borrowing OwnedFileDescriptor) throws {
        var byte: UInt8 = 1
        let written = descriptor.withBorrowedRawDescriptor { rawDescriptor in
            withUnsafePointer(to: &byte) { pointer in
                Glibc.write(rawDescriptor, pointer, 1)
            }
        }
        guard written == 1 else {
            throw BenchmarkError.syscallFailed("write", Glibc.errno)
        }
    }

    private func drainByte(from descriptor: borrowing OwnedFileDescriptor) throws {
        var byte: UInt8 = 0
        let readCount = descriptor.withBorrowedRawDescriptor { rawDescriptor in
            withUnsafeMutablePointer(to: &byte) { pointer in
                Glibc.read(rawDescriptor, pointer, 1)
            }
        }
        guard readCount == 1 else {
            throw BenchmarkError.syscallFailed("read", Glibc.errno)
        }
    }
}

private struct NIOPipePingPongBenchmark {
    let configuration: BenchmarkConfiguration

    func run() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

        let signal = NIOReadSignal()
        var pipeFds: [Int32] = [0, 0]
        guard pipe(&pipeFds) == 0 else {
            throw BenchmarkError.syscallFailed("pipe", Glibc.errno)
        }

        let writeEnd = try OwnedFileDescriptor(owning: pipeFds[1])
        let channel = try await NIOPipeBootstrap(group: group)
            .channelInitializer { channel in
                channel.pipeline.addHandler(NIOReadSignalHandler(signal: signal))
            }
            .takingOwnershipOfDescriptor(input: pipeFds[0])
            .get()

        for _ in 0..<configuration.warmupIterations {
            _ = try await runIteration(writeEnd: writeEnd, signal: signal, record: false)
        }

        var samples = ContiguousArray<UInt64>()
        samples.reserveCapacity(configuration.iterations)

        let benchmarkStart = monotonicNanoseconds()
        for _ in 0..<configuration.iterations {
            let latency = try await runIteration(writeEnd: writeEnd, signal: signal, record: true)
            samples.append(latency)
        }
        let benchmarkEnd = monotonicNanoseconds()

        let result = BenchmarkResult(
            name: configuration.benchmark.rawValue,
            iterations: configuration.iterations,
            totalNanoseconds: benchmarkEnd - benchmarkStart,
            samples: samples
        )
        result.printReport()

        try await channel.close().get()
        try await group.shutdownGracefully()
    }

    private func runIteration(
        writeEnd: borrowing OwnedFileDescriptor,
        signal: NIOReadSignal,
        record: Bool
    ) async throws -> UInt64 {
        let start = record ? monotonicNanoseconds() : 0
        try writeByte(to: writeEnd)
        await signal.waitForRead()
        return record ? monotonicNanoseconds() - start : 0
    }

    private func writeByte(to descriptor: borrowing OwnedFileDescriptor) throws {
        var byte: UInt8 = 1
        let written = descriptor.withBorrowedRawDescriptor { rawDescriptor in
            withUnsafePointer(to: &byte) { pointer in
                Glibc.write(rawDescriptor, pointer, 1)
            }
        }
        guard written == 1 else {
            throw BenchmarkError.syscallFailed("write", Glibc.errno)
        }
    }
}

private struct ReactorWaitPingPongBenchmark {
    let configuration: BenchmarkConfiguration

    func run() async throws {
        let reactor = try LinuxEpollReactor()
        var pipeFds: [Int32] = [0, 0]
        guard pipe(&pipeFds) == 0 else {
            throw BenchmarkError.syscallFailed("pipe", Glibc.errno)
        }

        let readEnd = try OwnedFileDescriptor(owning: pipeFds[0])
        let writeEnd = try OwnedFileDescriptor(owning: pipeFds[1])

        try await reactor.start()

        for _ in 0..<configuration.warmupIterations {
            _ = try await runIteration(
                reactor: reactor,
                readEnd: readEnd,
                writeEnd: writeEnd,
                record: false
            )
        }

        var samples = ContiguousArray<UInt64>()
        samples.reserveCapacity(configuration.iterations)

        let benchmarkStart = monotonicNanoseconds()
        for _ in 0..<configuration.iterations {
            let latency = try await runIteration(
                reactor: reactor,
                readEnd: readEnd,
                writeEnd: writeEnd,
                record: true
            )
            samples.append(latency)
        }
        let benchmarkEnd = monotonicNanoseconds()

        await reactor.stop()

        let result = BenchmarkResult(
            name: configuration.benchmark.rawValue,
            iterations: configuration.iterations,
            totalNanoseconds: benchmarkEnd - benchmarkStart,
            samples: samples
        )
        result.printReport()
    }

    private func runIteration(
        reactor: LinuxEpollReactor,
        readEnd: borrowing OwnedFileDescriptor,
        writeEnd: borrowing OwnedFileDescriptor,
        record: Bool
    ) async throws -> UInt64 {
        let start = record ? monotonicNanoseconds() : 0
        try writeByte(to: writeEnd)
        try await reactor.waitReadable(fileDescriptor: readEnd)
        try drainByte(from: readEnd)
        return record ? monotonicNanoseconds() - start : 0
    }

    private func writeByte(to descriptor: borrowing OwnedFileDescriptor) throws {
        var byte: UInt8 = 1
        let written = descriptor.withBorrowedRawDescriptor { rawDescriptor in
            withUnsafePointer(to: &byte) { pointer in
                Glibc.write(rawDescriptor, pointer, 1)
            }
        }
        guard written == 1 else {
            throw BenchmarkError.syscallFailed("write", Glibc.errno)
        }
    }

    private func drainByte(from descriptor: borrowing OwnedFileDescriptor) throws {
        var byte: UInt8 = 0
        let readCount = descriptor.withBorrowedRawDescriptor { rawDescriptor in
            withUnsafeMutablePointer(to: &byte) { pointer in
                Glibc.read(rawDescriptor, pointer, 1)
            }
        }
        guard readCount == 1 else {
            throw BenchmarkError.syscallFailed("read", Glibc.errno)
        }
    }
}

private final class NIOReadSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var pendingReads = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func waitForRead() async {
        await withCheckedContinuation { continuation in
            let continuationToResume: CheckedContinuation<Void, Never>? = lock.withLock {
                if pendingReads > 0 {
                    pendingReads -= 1
                    return continuation
                }
                waiters.append(continuation)
                return nil
            }
            continuationToResume?.resume()
        }
    }

    func signalRead() {
        let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            if waiters.isEmpty {
                pendingReads += 1
                return nil
            }
            return waiters.removeFirst()
        }
        waiter?.resume()
    }
}

private final class NIOReadSignalHandler: ChannelInboundHandler, Sendable {
    typealias InboundIn = ByteBuffer

    private let signal: NIOReadSignal

    init(signal: NIOReadSignal) {
        self.signal = signal
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        _ = unwrapInboundIn(data)
        signal.signalRead()
    }
}

private struct BenchmarkResult {
    let name: String
    let iterations: Int
    let totalNanoseconds: UInt64
    let samples: ContiguousArray<UInt64>

    func printReport() {
        let sorted = samples.sorted()
        let average = iterations == 0 ? 0 : totalNanoseconds / UInt64(iterations)

        print("benchmark: \(name)")
        print("iterations: \(iterations)")
        print("total_ns: \(totalNanoseconds)")
        print("avg_ns: \(average)")
        print("min_ns: \(percentile(sorted, 0.0))")
        print("p50_ns: \(percentile(sorted, 0.50))")
        print("p90_ns: \(percentile(sorted, 0.90))")
        print("p99_ns: \(percentile(sorted, 0.99))")
        print("max_ns: \(percentile(sorted, 1.0))")
        if totalNanoseconds > 0 {
            let eventsPerSecond = Double(iterations) / (Double(totalNanoseconds) / 1_000_000_000.0)
            print("events_per_second: \(Int(eventsPerSecond))")
        }
    }

    private func percentile(_ sorted: [UInt64], _ percentile: Double) -> UInt64 {
        guard !sorted.isEmpty else { return 0 }
        let clamped = max(0.0, min(1.0, percentile))
        let index = Int(Double(sorted.count - 1) * clamped)
        return sorted[index]
    }
}

private enum BenchmarkError: Error, CustomStringConvertible {
    case syscallFailed(String, Int32)
    case reactorStopped
    case unexpectedEvent(ReactorEvent)

    var description: String {
        switch self {
        case .syscallFailed(let operation, let errno):
            return "\(operation) failed with errno \(errno)"
        case .reactorStopped:
            return "reactor stopped before benchmark completed"
        case .unexpectedEvent(let event):
            return "unexpected reactor event: \(event)"
        }
    }
}

private func monotonicNanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC_RAW, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
}

private extension NSLock {
    func withLock<Result>(_ body: () throws -> Result) rethrows -> Result {
        lock()
        defer { unlock() }
        return try body()
    }
}

private extension Array where Element == String {
    func value(after flag: String) -> String? {
        guard let index = firstIndex(of: flag) else { return nil }
        let valueIndex = self.index(after: index)
        guard valueIndex < endIndex else { return nil }
        return self[valueIndex]
    }

    func intValue(after flag: String) -> Int? {
        value(after: flag).flatMap(Int.init)
    }
}
#else
@main
struct QuiverRuntimeBenchmarks {
    static func main() {
        print("QuiverRuntimeBenchmarks currently requires Linux")
    }
}
#endif
