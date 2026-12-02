import CryptoKit
import Darwin

public enum SHA256File {
    /// the lowercase hex sha256 of a regular file, streamed; nil for anything else
    public static func hash(_ path: String) -> String? {
        guard !TestHooks.hashFails else { return nil }
        return RegularFile.open(path).flatMap(hash(descriptor:))
    }

    /// hashes to the end and closes the descriptor
    static func hash(descriptor: Int32) -> String? {
        defer { close(descriptor) }
        var hasher = SHA256()
        do {
            try RegularFile.chunks(descriptor) { hasher.update(bufferPointer: $0) }
        } catch {
            return nil
        }
        return hex(hasher.finalize())
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { byte in
            let text = String(byte, radix: 16)
            return byte < 16 ? "0" + text : text
        }.joined()
    }

    public static func isValid(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
