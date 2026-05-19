import XCTest
@testable import QuiverRuntimeCore

final class PacketBufferTests: XCTestCase {
    func testStoresBytesAndCopiesData() throws {
        let buffer = PacketBuffer(bytes: [0, 1, 2, 3])

        XCTAssertEqual(buffer.byteCount, 4)
        XCTAssertFalse(buffer.isEmpty)
        XCTAssertEqual(buffer.bytes, [0, 1, 2, 3])
        XCTAssertEqual(Array(buffer.copyData()), [0, 1, 2, 3])
    }

    func testUnsafeReadableBytesExposeStoredBytes() throws {
        let buffer = PacketBuffer(bytes: [10, 20, 30])

        let sum = try buffer.withUnsafeReadableBytes { rawBuffer in
            try XCTUnwrap(rawBuffer.bindMemory(to: UInt8.self).reduce(0) { $0 + Int($1) })
        }

        XCTAssertEqual(sum, 60)
    }
}
