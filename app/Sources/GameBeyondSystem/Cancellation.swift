import Darwin

/// A signal that arrived while signals were held: the work stops at the next
/// check and exits with 128 + signal.
public struct Cancelled: Error, Equatable {
    public let signal: Int32
    public var exitCode: Int32 { 128 + signal }
}

/// INT, TERM and HUP are blocked rather than handled, so they stay pending
/// and nothing runs asynchronously: long work polls `check()` between steps,
/// and a sequence that must not stop half-way simply does not call it.
public enum Cancellation {
    static let signals: [Int32] = [SIGINT, SIGTERM, SIGHUP]

    public static func holdSignals() {
        var set = signalSet()
        sigprocmask(SIG_BLOCK, &set, nil)
    }

    /// throws Cancelled for a pending signal, consuming it
    public static func check() throws {
        var pending = sigset_t()
        sigpending(&pending)
        for signal in signals where sigismember(&pending, signal) == 1 {
            var only = sigset_t()
            sigemptyset(&only)
            sigaddset(&only, signal)
            var received: Int32 = 0
            sigwait(&only, &received)
            throw Cancelled(signal: signal)
        }
    }

    private static func signalSet() -> sigset_t {
        var set = sigset_t()
        sigemptyset(&set)
        for signal in signals { sigaddset(&set, signal) }
        return set
    }
}
