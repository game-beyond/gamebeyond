import Darwin
import Foundation

/// How many entries a tree holds and how many bytes its files take, walked
/// through held folders without following a link.
public struct TreeCensus: Equatable, Sendable {
    public var entries = 0
    public var bytes: Int64 = 0

    public init() {}

    /// the census of name in folder: a file counts as itself, a folder as
    /// everything under it
    public static func of(_ name: String, in folder: Folder) -> TreeCensus {
        var census = TreeCensus()
        census.add(name, in: folder)
        return census
    }

    private mutating func add(_ name: String, in folder: Folder) {
        let status = folder.status(name)
        guard status.exists else { return }
        entries += 1
        if status.kind == .regular { bytes += status.size }
        guard status.kind == .directory, let inner = folder.folder(name) else { return }
        for entry in inner.names() { add(entry, in: inner) }
    }
}

/// Copies a file or a folder tree to a new name. On one APFS volume it is a
/// clone, instant and sharing blocks; elsewhere, another disk or another file
/// system, ditto copies it. Links are copied as links.
public enum TreeCopy {
    public static func copy(_ name: String, in source: Folder, to target: Folder, as newName: String) throws {
        try TestHooks.step("copy")
        guard !target.status(newName).exists else {
            throw RuntimeError("cannot copy to \(target.path)/\(newName): it already exists", code: 2)
        }
        if clonefileat(source.descriptor, name, target.descriptor, newName, UInt32(CLONE_NOFOLLOW)) == 0 { return }
        let failure = errno
        guard failure == EXDEV || failure == ENOTSUP else {
            throw RuntimeError("cannot copy \(source.path)/\(name): \(String(cString: strerror(failure)))", code: 2)
        }
        try ditto(source.path + "/" + name, target.path + "/" + newName)
        guard !target.isGone, !source.isGone else {
            throw RuntimeError("\(target.path) was moved while copying into it", code: 2)
        }
    }

    private static func ditto(_ from: String, _ to: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = [from, to]
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw RuntimeError("cannot run ditto: \(error.localizedDescription)", code: 2)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw RuntimeError("could not copy \(from) to \(to)", code: 2)
        }
    }
}
