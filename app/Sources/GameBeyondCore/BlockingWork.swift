import Foundation

/// Runs work that blocks (a process waited on, a file on a disk that may not
/// answer) on threads of its own rather than Swift's shared pool. That pool
/// has a thread per core: a few stuck readings and a long move filled it, and
/// then no timer, completion or other task ran again.
public enum BlockingWork {
    private static let queue = DispatchQueue(
        label: "io.github.gamebeyond.blocking", qos: .utility, attributes: .concurrent)

    public static func value<Value: Sendable>(
        _ work: @escaping @Sendable () -> Value
    ) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}

/// How long a reading's pieces may take, kept in one place so a piece's
/// budget is never shorter than the command it waits for.
public enum ReadingBudget {
    /// Past this a reading's command is killed.
    public static let command: Double = 10
    /// Past this a piece of a reading is taken as stuck and the reading goes
    /// on without it: a command that outlived its kill, or a file check on a
    /// disk that stopped answering, which cannot be killed.
    public static let piece = command + 5
}
