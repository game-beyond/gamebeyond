import Darwin
import Foundation

/// Folders, links and markers directly in a held folder, every call relative
/// to its descriptor and never following a link at the name.
extension Folder {
    /// a new, empty folder; one already there is refused
    public func makeFolder(_ name: String, mode: mode_t = 0o755) throws {
        try TestHooks.step("write")
        guard mkdirat(descriptor, name, mode) == 0 else { throw RuntimeError.system("cannot create \(path)/\(name)") }
    }

    /// an empty file whose name is the record, flushed with the folder holding
    /// it, so it survives a power loss once this returns
    public func makeMarker(_ name: String) throws {
        try TestHooks.step("write")
        let created = try create(name)
        let flushed = fcntl(created, F_FULLFSYNC) == 0 || fsync(created) == 0
        close(created)
        guard flushed else {
            remove(name)
            throw RuntimeError.system("cannot flush \(path)/\(name)")
        }
        sync()
    }

    /// where a link here points; nil unless the name is a link
    public func linkTarget(_ name: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = readlinkat(descriptor, name, &buffer, buffer.count - 1)
        guard count >= 0 else { return nil }
        return String(decoding: buffer[..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    public func makeLink(_ name: String, to target: String) throws {
        guard symlinkat(target, descriptor, name) == 0 else { throw RuntimeError.system("cannot link \(path)/\(name)") }
    }

    /// deletes an empty folder here
    @discardableResult
    public func removeEmptyFolder(_ name: String) -> Bool {
        unlinkat(descriptor, name, AT_REMOVEDIR) == 0
    }

    /// deletes whatever is at name and, for a real folder, everything in it;
    /// a link is deleted as itself, so nothing outside is ever reached
    @discardableResult
    public func removeTree(_ name: String) -> Bool {
        switch status(name).kind {
        case .missing: return true
        case .directory:
            guard let inner = folder(name) else { return false }
            var emptied = true
            for entry in inner.names() where !inner.removeTree(entry) { emptied = false }
            return emptied && removeEmptyFolder(name)
        default:
            return remove(name)
        }
    }

    /// flushes the folder's entries to the disk itself where the disk allows
    public func flush() {
        if fcntl(descriptor, F_FULLFSYNC) != 0 { sync() }
    }

    /// an extended attribute, read by its name alone: a mark that travels with
    /// the file or folder through renames, clones and ditto
    public func hasTag(_ name: String, _ tag: String) -> Bool {
        withEntry(name) { fgetxattr($0, tag, nil, 0, 0, 0) >= 0 } ?? false
    }

    public func setTag(_ name: String, _ tag: String) throws {
        try TestHooks.step("write")
        // one byte, never read: ditto drops an empty attribute from a folder
        var mark: UInt8 = 49
        guard withEntry(name, { fsetxattr($0, tag, &mark, 1, 0, 0) == 0 }) == true else {
            throw RuntimeError.system("cannot mark \(path)/\(name)")
        }
    }

    public func removeTag(_ name: String, _ tag: String) {
        _ = withEntry(name) { fremovexattr($0, tag, 0) }
    }

    /// removes every attribute here whose name starts with prefix
    public func removeTags(_ name: String, prefix: String) {
        _ = withEntry(name) { entry -> Void in
            let size = flistxattr(entry, nil, 0, 0)
            guard size > 0 else { return }
            var buffer = [CChar](repeating: 0, count: size)
            guard flistxattr(entry, &buffer, size, 0) == size else { return }
            for attribute in buffer.split(separator: 0).map({ String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) })
            where attribute.hasPrefix(prefix) {
                fremovexattr(entry, attribute, 0)
            }
        }
    }

    /// a descriptor for a file or folder here, never through a link
    private func withEntry<Result>(_ name: String, _ body: (Int32) -> Result) -> Result? {
        let kind = status(name).kind
        guard kind == .regular || kind == .directory else { return nil }
        let entry = openat(descriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard entry >= 0 else { return nil }
        defer { close(entry) }
        return body(entry)
    }

    public var device: dev_t? {
        var info = stat()
        return fstat(descriptor, &info) == 0 ? info.st_dev : nil
    }

    public var fileSystem: String? {
        var volume = statfs()
        guard fstatfs(descriptor, &volume) == 0 else { return nil }
        return withUnsafeBytes(of: volume.f_fstypename) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
