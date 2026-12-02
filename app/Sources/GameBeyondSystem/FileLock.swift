import Darwin

/// An exclusive lock on a file, taken with O_EXLOCK. The kernel releases it
/// when the process ends however it ends, so a dead holder never blocks, and
/// O_CLOEXEC keeps any program started meanwhile from inheriting it.
public final class FileLock {
    private var descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    /// waits up to `timeout` seconds for the lock on `name` in `folder`; a
    /// link or anything but a regular file there is refused
    public static func acquire(_ name: String, in folder: Folder, timeout: Double, busy: String) throws -> FileLock {
        let shown = folder.path + "/" + name
        let attempts = max(1, Int(timeout * 10))
        for attempt in 1...attempts {
            let kind = folder.status(name).kind
            guard kind == .missing || kind == .regular else {
                throw RuntimeError("refusing: \(shown) is not a regular file", code: 2)
            }
            let flags = O_RDONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | O_EXLOCK
            let descriptor = openat(folder.descriptor, name, flags, 0o644)
            if descriptor >= 0 {
                guard RegularFile.checked(descriptor) != nil else {
                    throw RuntimeError("refusing: \(shown) is not a regular file", code: 2)
                }
                return FileLock(descriptor: descriptor)
            }
            let failure = errno
            if failure == ELOOP { throw RuntimeError("refusing: \(shown) is not a regular file", code: 2) }
            guard !folder.isGone else { throw RuntimeError("\(folder.path) was deleted or moved while waiting to lock it", code: 2) }
            // openat with O_EXLOCK answers ENOENT, not EWOULDBLOCK, while another
            // process creating the same file holds its lock
            guard failure == EWOULDBLOCK || failure == EAGAIN || failure == EINTR || failure == ENOENT else {
                throw RuntimeError("cannot lock \(shown): \(String(cString: strerror(failure)))", code: 2)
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
