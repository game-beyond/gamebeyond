import Foundation

/// Which launcher titles' icons to ask the runtime for, by game id. An answer
/// (an icon, or none) is believed until the registry changes; a failure (an
/// error, or no answer in time from a slow disk) is asked again on a later
/// reading, a few times at most. Each request has a number, and only the
/// latest one's answer counts: an older one finishing last never wins.
public struct TitleIconRequests: Sendable {
    public enum Outcome: Equatable, Sendable {
        case icon(String)
        case none
        case failed

        /// What `exe-icon` said: a path on success, nothing when the
        /// program has no icon, any other exit (a kill on timeout too) failed.
        public init(code: Int32, output: String) {
            guard code == 0 else { self = .failed; return }
            let path = output.split(separator: "\n").last
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            self = path.hasPrefix("/") ? .icon(path) : .none
        }
    }

    public static let attempts = 3

    private struct Entry: Sendable {
        let program: String
        var tries: Int
        var asking: Int?
        var answered: Bool
    }

    private var entries: [String: Entry] = [:]
    private var lastNumber = 0

    public init() {}

    /// A request's number, or nil when there is nothing to ask: one is out,
    /// it was answered, or it failed too often.
    public mutating func start(_ id: String, program: String) -> Int? {
        var entry = entries[id].flatMap { $0.program == program ? $0 : nil }
            ?? Entry(program: program, tries: 0, asking: nil, answered: false)
        guard entry.asking == nil, !entry.answered, entry.tries < Self.attempts else { return nil }
        lastNumber += 1
        entry.tries += 1
        entry.asking = lastNumber
        entries[id] = entry
        return lastNumber
    }

    /// True when this is the latest request's answer and it is to be shown
    /// (an icon, or none in place of an older one); false for a failure or a
    /// stale answer.
    public mutating func finish(_ id: String, number: Int, _ outcome: Outcome) -> Bool {
        guard var entry = entries[id], entry.asking == number else { return false }
        entry.asking = nil
        entry.answered = outcome != .failed
        entries[id] = entry
        return entry.answered
    }

    /// Every title of an environment, once its registry changed.
    public mutating func forget(environment: String) {
        entries = entries.filter { !$0.key.hasPrefix(environment + ":") }
    }
}
