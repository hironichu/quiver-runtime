#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

public struct PacketBuffer: Equatable, Sendable {
    private var storage: [UInt8]

    public init(bytes: [UInt8]) {
        self.storage = bytes
    }

    public init(_ data: Data) {
        self.storage = Array(data)
    }

    public static var empty: PacketBuffer {
        PacketBuffer(bytes: [])
    }

    public var byteCount: Int {
        storage.count
    }

    public var isEmpty: Bool {
        storage.isEmpty
    }

    public var bytes: [UInt8] {
        storage
    }

    public func copyData() -> Data {
        Data(storage)
    }

    public func withUnsafeReadableBytes<Result>(
        _ body: (UnsafeRawBufferPointer) throws -> Result
    ) rethrows -> Result {
        try storage.withUnsafeBytes(body)
    }
}
