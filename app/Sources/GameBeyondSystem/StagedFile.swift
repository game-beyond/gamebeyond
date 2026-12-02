import CryptoKit
import Darwin
import Foundation

/// A new file under a temporary name beside its destination: created
/// exclusively in a held folder, never through a link, and flushed to the
/// disk before a rename can make it visible. A failure removes what was
/// written and nothing else.
public enum StagedFile {
    public static func write(_ data: Data, to folder: Folder, _ name: String, mode: mode_t) throws {
        try create(folder, name, mode: mode) { descriptor in
            try data.withUnsafeBytes { try RegularFile.writeAll(descriptor, $0) }
        }
    }

    /// copies a regular file, returning the sha256 of the bytes it read
    public static func copy(from source: String, to folder: Folder, _ name: String, mode: mode_t) throws -> String {
        try TestHooks.step("copy")
        guard let input = RegularFile.open(source) else {
            throw RuntimeError("cannot read \(source)", code: 2)
        }
        defer { close(input) }
        var hasher = SHA256()
        try create(folder, name, mode: mode) { output in
            try RegularFile.chunks(input) { chunk in
                hasher.update(bufferPointer: chunk)
                try RegularFile.writeAll(output, chunk)
            }
        }
        return SHA256File.hex(hasher.finalize())
    }

    private static func create(_ folder: Folder, _ name: String, mode: mode_t, _ fill: (Int32) throws -> Void) throws {
        let descriptor = try folder.create(name)
        var failure: Error?
        do {
            try fill(descriptor)
            guard fchmod(descriptor, mode) == 0 else { throw RuntimeError.system("cannot set the mode of \(name)") }
            // F_FULLFSYNC reaches the platter; a volume without it still gets fsync
            guard fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else {
                throw RuntimeError.system("cannot flush \(name)")
            }
        } catch {
            failure = error
        }
        if close(descriptor) != 0, failure == nil { failure = RuntimeError.system("cannot close \(name)") }
        if let failure {
            folder.remove(name)
            throw failure
        }
    }
}
