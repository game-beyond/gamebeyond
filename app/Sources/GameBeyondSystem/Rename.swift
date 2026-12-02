import Darwin

public enum Rename {
    /// renames, never over an existing file: no gap between a check and the rename
    public static func exclusive(_ from: String, _ to: String, counted: Bool = true) throws {
        if counted { try TestHooks.step("rename") }
        guard renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 else {
            throw RuntimeError.system("cannot rename \(from) to \(to)")
        }
    }

    /// renames over whatever regular file is at `to`
    public static func replacing(_ from: String, _ to: String, counted: Bool = true) throws {
        if counted { try TestHooks.step("rename") }
        guard rename(from, to) == 0 else {
            throw RuntimeError.system("cannot rename \(from) to \(to)")
        }
    }

    /// flushes a folder's entries, so renames inside it survive power loss
    public static func syncDirectory(_ path: String) {
        let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        _ = fsync(descriptor)
        close(descriptor)
    }
}
