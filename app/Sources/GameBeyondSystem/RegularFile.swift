import Darwin
import Foundation

/// Reads only regular files: a link is not followed, and a pipe or a device,
/// which would never end, is refused without blocking.
public enum RegularFile {
    /// a read-only descriptor, or nil unless path is itself a regular file
    public static func open(_ path: String) -> Int32? {
        checked(Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC))
    }

    /// the descriptor if it is a regular file; closed and nil otherwise
    static func checked(_ descriptor: Int32) -> Int32? {
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    public static func read(_ path: String, limit: Int = 64 << 20) -> Data? {
        open(path).flatMap { read(descriptor: $0, limit: limit) }
    }

    /// reads to the end and closes the descriptor
    static func read(descriptor: Int32, limit: Int) -> Data? {
        defer { close(descriptor) }
        var data = Data()
        do {
            try chunks(descriptor) { chunk in
                data.append(contentsOf: chunk)
                if data.count > limit { throw RuntimeError("too large") }
            }
        } catch {
            return nil
        }
        return data
    }

    /// calls body with each chunk read until the end; throws on a read error
    static func chunks(_ descriptor: Int32, _ body: (UnsafeRawBufferPointer) throws -> Void) throws {
        let size = 1 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        while true {
            let count = Darwin.read(descriptor, buffer, size)
            if count < 0 {
                if errno == EINTR { continue }
                throw RuntimeError.system("read failed")
            }
            if count == 0 { return }
            try body(UnsafeRawBufferPointer(start: buffer, count: count))
        }
    }

    static func writeAll(_ descriptor: Int32, _ bytes: UnsafeRawBufferPointer) throws {
        var offset = 0
        while offset < bytes.count {
            let count = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
            if count < 0 {
                if errno == EINTR { continue }
                throw RuntimeError.system("write failed")
            }
            offset += count
        }
    }
}
