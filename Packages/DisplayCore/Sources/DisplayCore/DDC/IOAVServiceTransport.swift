import CoreGraphics
import Foundation
import IOKit

/// Loads the `IOAVService*` functions in `init` (docs/reference/private-apis.md,
/// «IOKit: IOAVService»). A missing symbol disables DDC, never crashes.
public struct IOAVServiceLoader: Sendable {
    fileprivate typealias CreateFn =
        @convention(c) (_ allocator: UnsafeRawPointer?, _ service: io_service_t) -> Unmanaged<CFTypeRef>?
    fileprivate typealias ReadFn =
        @convention(c) (_ service: CFTypeRef, _ chipAddress: UInt32, _ offset: UInt32,
                        _ buffer: UnsafeMutableRawPointer, _ size: UInt32) -> Int32
    fileprivate typealias WriteFn =
        @convention(c) (_ service: CFTypeRef, _ chipAddress: UInt32, _ dataAddress: UInt32,
                        _ buffer: UnsafeRawPointer, _ size: UInt32) -> Int32

    private let create: CreateFn?
    private let read: ReadFn?
    private let write: WriteFn?

    public init(resolver: SymbolResolver = DlsymResolver()) {
        create = resolver.load("IOAVServiceCreateWithService", from: .ioKit, as: CreateFn.self)
        read = resolver.load("IOAVServiceReadI2C", from: .ioKit, as: ReadFn.self)
        write = resolver.load("IOAVServiceWriteI2C", from: .ioKit, as: WriteFn.self)
    }

    public var isAvailable: Bool { create != nil && read != nil && write != nil }

    /// Wraps a `DCPAVServiceProxy` service into a transport; does not release `service`.
    public func transport(forService service: io_service_t) -> IOAVServiceTransport? {
        guard let create, let read, let write,
              let handle = create(nil, service)?.takeRetainedValue() else { return nil }
        // No `IOAVServiceStartSession`: not exported on macOS 27 and not needed —
        // I2C works on a fresh service (private-apis.md, finding 2026-12-26).
        return IOAVServiceTransport(service: handle, read: read, write: write)
    }
}

/// Production `DDCTransport` over `IOAVServiceReadI2C`/`IOAVServiceWriteI2C`.
///
/// The `CFTypeRef` service handle is not `Sendable`, but instances are used from one
/// serial context at a time: the probe's main thread now, `DDCChannel`'s queue from
/// phase 4 (docs/reference/ddc.md).
public final class IOAVServiceTransport: DDCTransport, @unchecked Sendable {
    private let service: CFTypeRef
    private let readFn: IOAVServiceLoader.ReadFn
    private let writeFn: IOAVServiceLoader.WriteFn

    fileprivate init(service: CFTypeRef, read: IOAVServiceLoader.ReadFn, write: IOAVServiceLoader.WriteFn) {
        self.service = service
        readFn = read
        writeFn = write
    }

    public func write(_ bytes: [UInt8], chipAddress: UInt8, offset: UInt8) throws {
        let result = bytes.withUnsafeBytes { buffer in
            writeFn(service, UInt32(chipAddress), UInt32(offset), buffer.baseAddress!, UInt32(bytes.count))
        }
        guard result == KERN_SUCCESS else { throw DDCError.ioError(code: result) }
    }

    public func read(count: Int, chipAddress: UInt8, offset: UInt8) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        let result = buffer.withUnsafeMutableBytes { raw in
            readFn(service, UInt32(chipAddress), UInt32(offset), raw.baseAddress!, UInt32(count))
        }
        guard result == KERN_SUCCESS else { throw DDCError.ioError(code: result) }
        return buffer
    }
}
