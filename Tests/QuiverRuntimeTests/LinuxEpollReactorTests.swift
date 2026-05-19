#if os(Linux)
import Glibc
import XCTest
@testable import QuiverRuntime
@testable import QuiverRuntimeCore

final class LinuxEpollReactorTests: XCTestCase {
    func testReadablePipeProducesReactorEvent() async throws {
        let reactor = try LinuxEpollReactor()
        var pipeFds: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&pipeFds), 0)
        let readEnd = try OwnedFileDescriptor(owning: pipeFds[0])
        let writeEnd = try OwnedFileDescriptor(owning: pipeFds[1])

        try await reactor.start()
        let registration = try await reactor.register(
            fileDescriptor: readEnd,
            interest: [.readable],
            token: ReactorToken(rawValue: 42)
        )

        var byte: UInt8 = 1
        let written = writeEnd.withBorrowedRawDescriptor { descriptor in
            withUnsafePointer(to: &byte) { pointer in
                Glibc.write(descriptor, pointer, 1)
            }
        }
        XCTAssertEqual(written, 1)

        var iterator = reactor.events.makeAsyncIterator()
        let maybeEvent = await iterator.next()
        let event = try XCTUnwrap(maybeEvent)

        XCTAssertEqual(event.token, ReactorToken(rawValue: 42))
        XCTAssertTrue(event.flags.contains(.readable))

        try await registration.deregister()
        await reactor.stop()
    }

    func testWaitReadableResumesWhenPipeBecomesReadable() async throws {
        let reactor = try LinuxEpollReactor()
        var pipeFds: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&pipeFds), 0)
        let readEnd = try OwnedFileDescriptor(owning: pipeFds[0])
        let writeEnd = try OwnedFileDescriptor(owning: pipeFds[1])

        try await reactor.start()

        var byte: UInt8 = 1
        let written = writeEnd.withBorrowedRawDescriptor { descriptor in
            withUnsafePointer(to: &byte) { pointer in
                Glibc.write(descriptor, pointer, 1)
            }
        }
        XCTAssertEqual(written, 1)

        try await reactor.waitReadable(fileDescriptor: readEnd)

        var drained: UInt8 = 0
        let readCount = readEnd.withBorrowedRawDescriptor { descriptor in
            withUnsafeMutablePointer(to: &drained) { pointer in
                Glibc.read(descriptor, pointer, 1)
            }
        }
        XCTAssertEqual(readCount, 1)
        XCTAssertEqual(drained, 1)

        await reactor.stop()
    }

    func testStopWakesBlockedRuntimeIOThread() async throws {
        let reactor = try LinuxEpollReactor()

        try await reactor.start()
        await reactor.stop()

        let state = await reactor.lifecycleState
        XCTAssertEqual(state, .stopped)
    }
}
#endif
