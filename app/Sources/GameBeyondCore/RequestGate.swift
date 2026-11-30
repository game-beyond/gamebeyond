import Foundation

/// A few requests at a time, and none once closed: closing turns away those
/// still waiting for a turn, not only the ones yet to come. Set synchronously,
/// so nothing slips out between a switch being turned off and the gate.
public final class RequestGate: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Bool, Never>] = []
    private var open: Bool

    public init(limit: Int, open: Bool = true) {
        self.limit = limit
        self.open = open
    }

    public var isOpen: Bool {
        get { lock.withLock { open } }
        set {
            let turnedAway = lock.withLock {
                open = newValue
                defer { if !newValue { waiting = [] } }
                return newValue ? [] : waiting
            }
            turnedAway.forEach { $0.resume(returning: false) }
        }
    }

    /// True once it is this request's turn; false when the gate is closed,
    /// then or while it waited. Each true is followed by one `leave`.
    public func enter() async -> Bool {
        await withCheckedContinuation { continuation in
            let answer: Bool? = lock.withLock {
                guard open else { return false }
                guard running >= limit else {
                    running += 1
                    return true
                }
                waiting.append(continuation)
                return nil
            }
            if let answer { continuation.resume(returning: answer) }
        }
    }

    /// Hands the turn to the next one waiting.
    public func leave() {
        let next: CheckedContinuation<Bool, Never>? = lock.withLock {
            guard open, !waiting.isEmpty else {
                running -= 1
                return nil
            }
            return waiting.removeFirst()
        }
        next?.resume(returning: true)
    }
}
