import Darwin
import Foundation

/// A folder held open by descriptor. Every operation names a file directly in
/// it, relative to the descriptor, never following a link at that name: a
/// folder swapped for a link after it was opened cannot redirect anything.
public final class Folder {
    public let descriptor: Int32
    /// for messages only; never used to reach a file
    public let path: String

    private init(descriptor: Int32, path: String) {
        self.descriptor = descriptor
        self.path = path
    }

    deinit { close(descriptor) }

    static let openFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    /// a real folder at path, not a link to one
    public static func open(_ path: String) -> Folder? {
        let descriptor = Darwin.open(path, openFlags)
        return descriptor >= 0 ? Folder(descriptor: descriptor, path: path) : nil
    }

    /// a real folder directly inside this one
    public func folder(_ name: String) -> Folder? {
        let descriptor = openat(self.descriptor, name, Self.openFlags)
        return descriptor >= 0 ? Folder(descriptor: descriptor, path: path + "/" + name) : nil
    }

    public func status(_ name: String) -> FileStatus {
        var info = stat()
        guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return FileStatus(kind: .missing, mode: 0) }
        return FileStatus(info)
    }

    /// a read-only descriptor for a regular file directly here, never a link,
    /// pipe or device
    public func openRegular(_ name: String) -> Int32? {
        RegularFile.checked(openat(descriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC))
    }

    public func read(_ name: String, limit: Int = 64 << 20) -> Data? {
        openRegular(name).flatMap { RegularFile.read(descriptor: $0, limit: limit) }
    }

    public func hash(_ name: String) -> String? {
        guard !TestHooks.hashFails else { return nil }
        return openRegular(name).flatMap(SHA256File.hash(descriptor:))
    }

    /// a new file for writing, created here and nowhere else
    public func create(_ name: String) throws -> Int32 {
        let created = openat(descriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard created >= 0 else { throw RuntimeError.system("cannot create \(path)/\(name)") }
        return created
    }

    /// renames a file here to a name in `target`, never over an existing one
    public func rename(_ name: String, to target: Folder, _ newName: String, replacing: Bool = false,
                       counted: Bool = true) throws {
        if counted { try TestHooks.step("rename") }
        let flags = replacing ? 0 : UInt32(RENAME_EXCL)
        guard renameatx_np(descriptor, name, target.descriptor, newName, flags) == 0 else {
            throw RuntimeError.system("cannot rename \(path)/\(name) to \(target.path)/\(newName)")
        }
    }

    /// deletes a file here; a folder is never deleted
    @discardableResult
    public func remove(_ name: String) -> Bool {
        unlinkat(descriptor, name, 0) == 0
    }

    public func names() -> [String] {
        let copy = dup(descriptor)
        guard copy >= 0, let directory = fdopendir(copy) else {
            if copy >= 0 { close(copy) }
            return []
        }
        defer { closedir(directory) }
        rewinddir(directory)
        var names: [String] = []
        while let entry = readdir(directory) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                String(decoding: bytes.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return names.sorted()
    }

    /// flushes the folder's entries, so renames inside it reach the disk
    public func sync() {
        _ = fsync(descriptor)
    }

    public var isWritable: Bool {
        faccessat(descriptor, ".", W_OK | X_OK, 0) == 0
    }

    public var availableBytes: UInt64? {
        var volume = statfs()
        guard fstatfs(descriptor, &volume) == 0 else { return nil }
        return UInt64(volume.f_bavail) * UInt64(volume.f_bsize)
    }

    /// whether the folder held is gone from where it was opened, deleted or
    /// moved; a deleted folder keeps a link count above zero on APFS, so the
    /// path is compared instead
    public var isGone: Bool {
        var held = stat(), there = stat()
        guard fstat(descriptor, &held) == 0, lstat(path, &there) == 0 else { return true }
        return held.st_dev != there.st_dev || held.st_ino != there.st_ino
    }
}
