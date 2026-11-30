import Foundation

/// Waits for work only so long. A reading that touches a disk which stopped
/// answering never returns, and everything waiting on it stopped with it.
public enum Deadline {
    /// The work's result, or nil once `seconds` pass first. The work is not
    /// stopped, only no longer waited for; what it returns late is dropped,
    /// and `whenLate` runs then, so nothing new piles up behind it meanwhile.
    public static func value<Value: Sendable>(
        within seconds: Double, whenLate: (@Sendable () -> Void)? = nil,
        _ work: @escaping @Sendable () async -> Value
    ) async -> Value? {
        await withCheckedContinuation { continuation in
            let first = FirstAnswer(continuation)
            let timer = Task.detached {
                try? await Task.sleep(for: .seconds(seconds))
                first.give(nil)
            }
            Task.detached {
                if !first.give(await work()) { whenLate?() }
                timer.cancel()
            }
        }
    }
}

/// Resumes a continuation once, with whichever answer comes first.
private final class FirstAnswer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value?, Never>?

    init(_ continuation: CheckedContinuation<Value?, Never>) {
        self.continuation = continuation
    }

    /// False when another answer came first.
    @discardableResult
    func give(_ value: Value?) -> Bool {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: value)
        return waiting != nil
    }
}
