import Darwin

/// An exclusive lock on a file, taken with O_EXLOCK. The kernel releases it
/// when the process ends however it ends, so a dead holder never blocks, and
/// O_CLOEXEC keeps any program started meanwhile from inheriting it.
public final class FileLock {
    private var descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    /// waits up to `timeout` seconds for the lock; a link or anything but a
    /// regular file at path is refused
    public static func acquire(_ path: String, timeout: Double, busy: String) throws -> FileLock {
        let attempts = max(1, Int(timeout * 10))
        for attempt in 1...attempts {
            let kind = FileStatus(path).kind
            guard kind == .missing || kind == .regular else {
                throw RuntimeError("refusing: \(path) is not a regular file", code: 2)
            }
            let descriptor = open(path, O_RDONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | O_EXLOCK, 0o644)
            if descriptor >= 0 {
                var info = stat()
                guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                    close(descriptor)
                    throw RuntimeError("refusing: \(path) is not a regular file", code: 2)
                }
                return FileLock(descriptor: descriptor)
            }
            if errno == ELOOP { throw RuntimeError("refusing: \(path) is not a regular file", code: 2) }
            guard errno == EWOULDBLOCK || errno == EAGAIN || errno == EINTR else {
                throw RuntimeError.system("cannot lock \(path)")
            }
            try Cancellation.check()
            if attempt < attempts { usleep(100_000) }
        }
        throw RuntimeError(busy, code: 2)
    }

    public func release() {
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
    }

    deinit { release() }
}
