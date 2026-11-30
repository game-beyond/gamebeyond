import Foundation

/// Work that may never return (a file on a disk that stopped answering), by
/// key. Once one under a key is past its budget, no other starts under it
/// until it comes back: a stuck piece holds a thread or two, never one per
/// poll, and the rest of a reading goes on without it. Pieces still within
/// their budget do not hold others back: readings side by side each read.
public final class StuckWork: @unchecked Sendable {
    private struct Latest {
        let number: Int
        let value: any Sendable
    }

    private let lock = NSLock()
    private var lastNumber = 0
    /// When each piece still out is past its budget, by key and number.
    private var running: [String: [Int: Date]] = [:]
    private var latest: [String: Latest] = [:]

    public init() {}

    /// The work's result when it finishes within `seconds`; nil when it does
    /// not, or when one under `key` is still out past its own budget (then
    /// none starts). A late result is kept as the key's `last`, when it is
    /// one `keeping` accepts: a failed run does not replace the last good one.
    public func value<Value: Sendable>(
        _ key: String, within seconds: Double,
        keeping: @escaping @Sendable (Value) -> Bool = { _ in true },
        _ work: @escaping @Sendable () async -> Value
    ) async -> Value? {
        let number: Int? = lock.withLock {
            let now = Date()
            guard !running[key, default: [:]].values.contains(where: { $0 <= now }) else {
                return nil
            }
            lastNumber += 1
            running[key, default: [:]][lastNumber] = now.addingTimeInterval(seconds)
            return lastNumber
        }
        guard let number else { return nil }
        return await Deadline.value(within: seconds) {
            let value = await work()
            self.lock.withLock {
                self.running[key]?[number] = nil
                // One that began earlier and finished later is older news.
                if keeping(value), (self.latest[key]?.number ?? 0) < number {
                    self.latest[key] = Latest(number: number, value: value)
                }
            }
            return value
        }
    }

    /// The last result finished under `key`, a late one included.
    public func last<Value: Sendable>(_ key: String, as type: Value.Type = Value.self) -> Value? {
        lock.withLock { latest[key]?.value as? Value }
    }

    public func isRunning(_ key: String) -> Bool {
        lock.withLock { !(running[key]?.isEmpty ?? true) }
    }
}
