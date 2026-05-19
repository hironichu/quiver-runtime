#if os(Linux)
import Glibc
import QuiverRuntimeCore

public enum FileDescriptorError: Error, Equatable, Sendable {
    case invalidDescriptor
    case closeFailed(errno: Int32)
}

public struct OwnedFileDescriptor: ~Copyable {
    private var rawDescriptor: Int32

    public init(owning rawDescriptor: Int32) throws {
        guard rawDescriptor >= 0 else { throw FileDescriptorError.invalidDescriptor }
        self.rawDescriptor = rawDescriptor
    }

    public borrowing func withBorrowedRawDescriptor<Result>(
        _ body: (Int32) throws -> Result
    ) rethrows -> Result {
        try body(rawDescriptor)
    }

    public consuming func close() throws {
        let descriptor = takeRawDescriptor()
        guard descriptor >= 0 else { return }
        guard Glibc.close(descriptor) == 0 else {
            throw FileDescriptorError.closeFailed(errno: Glibc.errno)
        }
    }

    deinit {
        if rawDescriptor >= 0 {
            _ = Glibc.close(rawDescriptor)
        }
    }

    private mutating func takeRawDescriptor() -> Int32 {
        let descriptor = rawDescriptor
        rawDescriptor = -1
        return descriptor
    }
}
#endif
