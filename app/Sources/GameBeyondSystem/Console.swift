import Darwin
import Foundation

/// Unbuffered lines to stdout and stderr. A reader that went away is not a
/// failure: SIGPIPE is ignored and the write error dropped.
public enum Console {
    public static func ignoreBrokenPipe() {
        signal(SIGPIPE, SIG_IGN)
    }

    public static func out(_ line: String) { emit(line + "\n", to: STDOUT_FILENO) }
    public static func error(_ line: String) { emit(line + "\n", to: STDERR_FILENO) }

    public static func raw(_ data: Data) {
        data.withUnsafeBytes { try? RegularFile.writeAll(STDOUT_FILENO, $0) }
    }

    public static func emit(_ text: String, to descriptor: Int32) {
        var bytes = Array(text.utf8)
        bytes.withUnsafeMutableBytes { buffer in
            try? RegularFile.writeAll(descriptor, UnsafeRawBufferPointer(buffer))
        }
    }
}
