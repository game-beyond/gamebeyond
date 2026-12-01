import Foundation

/// What quitting would end, and how to say it. Quitting stops every game and
/// cancels every runtime command, and an update only installs once the app
/// has quit, so both the quit prompt and the update's relaunch ask this.
public struct QuitWarning: Equatable, Sendable {
    /// games and launchers running, by name
    public let playing: [String]
    /// what each running command is doing, such as "Downloading the Windows engine"
    public let busy: [String]

    /// Nil when nothing would be lost.
    public init?(playing: [String], busy: [String]) {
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
        let names = playing.isEmpty ? busy : playing
        return "\(Self.list(names)) \(names.count == 1 ? "is" : "are") still running."
    }

    public var detail: String {
        let one = busy.count == 1
        guard !playing.isEmpty else {
            return one ? "Quitting stops it; it picks up where it left off next time."
                : "Quitting stops them; they pick up where they left off next time."
        }
        let ends = "Quitting GameBeyond ends \(playing.count == 1 ? "it" : "them"). Anything unsaved is lost."
        guard !busy.isEmpty else { return ends }
        return ends + " It also stops \(Self.list(busy.map(\.lowercasedFirst))), which "
            + "\(one ? "picks" : "pick") up where \(one ? "it" : "they") left off next time."
    }

    /// For an update downloaded while this is so: its relaunch waits.
    public func updateWaiting(version: String) -> String {
        let until = playing.isEmpty
            ? "\(Self.list(busy.map(\.lowercasedFirst))) \(busy.count == 1 ? "finishes" : "finish")"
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
