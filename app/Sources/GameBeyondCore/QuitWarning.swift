import Foundation

/// What quitting would end, and how to say it. Quitting stops every game and
/// cancels every runtime command, and an update only installs once the app
/// has quit, so both the quit prompt and the update's relaunch ask this.
public struct QuitWarning: Equatable, Sendable {
    /// games and launchers running, by name
    public let playing: [String]
    public let busy: [Work]

    /// A running command: what it is doing, such as "Downloading the Windows
    /// engine", and what cancelling it leaves behind.
    public struct Work: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// carries on from where it stopped next time
            case resumes
            /// undone; has to be started again
            case move
            /// part done: some things are gone, the rest stays until run again
            case removeAll
            case other
        }

        public let label: String
        public let kind: Kind

        public init(label: String, kind: Kind) {
            self.label = label
            self.kind = kind
        }

        /// By the runtime command it runs.
        public init(label: String, command: String?) {
            switch command {
            case "engine-fetch": self.init(label: label, kind: .resumes)
            // a cut-short engine update is put back, like a move
            case "move-env", "engine-update": self.init(label: label, kind: .move)
            case "remove-all": self.init(label: label, kind: .removeAll)
            default: self.init(label: label, kind: .other)
            }
        }
    }

    /// Nil when nothing would be lost.
    public init?(playing: [String], busy: [Work]) {
        guard !playing.isEmpty || !busy.isEmpty else { return nil }
        self.playing = playing
        self.busy = busy
    }

    /// A running environment, by its name, and the games running in it.
    public struct Environment: Equatable, Sendable {
        public let name: String
        public let games: [String]

        public init(name: String, games: [String]) {
            self.name = name
            self.games = games
        }
    }

    /// One name per thing quitting ends: each running game, or the
    /// environment itself (a launcher, or a game of your own) when no game is
    /// known in it. `processGame` is a fresh look at the processes, for a game
    /// the last reading has not seen yet.
    public static func playing(_ environments: [Environment], processGame: String?) -> [String] {
        var names: [String] = []
        for environment in environments {
            for name in environment.games.isEmpty ? [environment.name] : environment.games
            where !names.contains(name) {
                names.append(name)
            }
        }
        if let processGame, !names.contains(processGame) { names.append(processGame) }
        return names
    }

    public var message: String {
        let names = playing.isEmpty ? busy.map(\.label) : playing
        return "\(Self.list(names)) \(names.count == 1 ? "is" : "are") still running."
    }

    /// What is lost, and for each command what cancelling it leaves.
    public var detail: String {
        var sentences: [String] = []
        if !playing.isEmpty {
            sentences.append("Quitting GameBeyond ends \(playing.count == 1 ? "it" : "them"). "
                + "Anything unsaved is lost.")
        }
        // the message already names a lone command
        let alone = playing.isEmpty && busy.count == 1
        for work in busy {
            sentences.append(Self.consequence(of: work, named: alone ? "it" : work.label.lowercasedFirst))
        }
        return sentences.joined(separator: " ")
    }

    private static func consequence(of work: Work, named name: String) -> String {
        switch work.kind {
        case .resumes:
            return "Quitting stops \(name); it picks up where it left off next time."
        case .move:
            return "Quitting stops \(name) and undoes it; it has to be started again."
        case .removeAll:
            return "Quitting stops \(name) part way: some things will already be gone, "
                + "and Remove Everything has to be run again to finish."
        case .other:
            return "Quitting stops \(name)."
        }
    }

    /// For an update downloaded while this is so: its relaunch waits.
    public func updateWaiting(version: String) -> String {
        let until = playing.isEmpty
            ? "\(Self.list(busy.map(\.label.lowercasedFirst))) \(busy.count == 1 ? "finishes" : "finish")"
            : "you close \(Self.list(playing))"
        return "GameBeyond \(version) is ready. It installs when \(until)."
    }

    /// "A", "A and B", "A, B and C".
    public static func list(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
