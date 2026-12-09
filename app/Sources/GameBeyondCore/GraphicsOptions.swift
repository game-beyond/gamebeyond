import Foundation

/// `gamebeyond graphics --json`: the environment's graphics choice and, for a
/// launcher, each game's. A game absent from `games` is on "auto".
public struct GraphicsOptions: Equatable, Sendable, Decodable {
    public struct Environment: Equatable, Sendable, Decodable {
        public let choice: String
        /// What "auto" resolves to right now; nil when the runtime did not say.
        public let effective: String?
        public let available: [String]
    }

    /// One installed game, keyed by Steam app id, or "" for a game of your own.
    public struct Game: Equatable, Sendable, Decodable {
        public let choice: String
        /// Direct3D versions its files import; empty is unknown.
        public let direct3d: [Int]
        /// The choices worth offering it: those that can run it, Built-in
        /// and its saved choice.
        public let available: [String]
        /// Whether its saved choice can run it.
        public let choiceFits: Bool
        /// A Direct3D 12 game, and D3DMetal is not added on this Mac.
        public let d3dmetalMissing: Bool
        /// What draws it, when known: d3dmetal, dxvk, dxmt or builtin.
        public let layer: String?
        /// What Automatic would draw it with, when known.
        public let automatic: String?
        /// Its profile's note, settings checked on a Mac.
        public let note: String?
    }

    public let environment: Environment
    public let games: [String: Game]
    public let gameAvailable: [String]
    /// What a launcher game can change to while its launcher runs; none from a
    /// runtime that predates it.
    let gameLive: [String]

    /// Every choice the app knows, in menu order. An id the runtime offers
    /// beyond these has no name to show, so it is left out.
    public static let ids = ["auto", "d3dmetal", "dxvk", "dxmt", "builtin"]

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        environment = try container.decode(Environment.self, forKey: .environment)
        games = try container.decodeIfPresent([String: Game].self, forKey: .games) ?? [:]
        gameAvailable = try container.decodeIfPresent([String].self, forKey: .gameAvailable) ?? []
        gameLive = try container.decodeIfPresent([String].self, forKey: .gameLive) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case environment, games, gameAvailable, gameLive
    }

    /// Tolerates text before and after the object.
    public static func parse(_ output: String) -> GraphicsOptions? {
        guard let start = output.firstIndex(of: "{"),
              let end = output.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONDecoder().decode(
            GraphicsOptions.self, from: Data(String(output[start...end]).utf8))
    }

    /// The environment's own choices, in menu order.
    public var environmentChoices: [String] { Self.ids.filter(environment.available.contains) }

    /// A launcher's per-game choices; empty for a game of your own.
    public var gameChoices: [String] { Self.ids.filter(gameAvailable.contains) }

    public func choice(forGame appID: String) -> String {
        games[appID]?.choice ?? "auto"
    }

    /// A launcher game's choices while its launcher runs, its own among them.
    /// None from Built-in, which reaches the game only as the launcher starts.
    public func liveChoices(forGame appID: String) -> [String] {
        let current = choice(forGame: appID)
        guard current != "builtin" else { return [] }
        return choices(forGame: appID).filter { gameLive.contains($0) || $0 == current }
    }

    /// What draws the game: the runtime's word where it knows; else what
    /// its settings ask for: the game's own choice, the environment's, or what "auto" resolves to.
    /// An empty `appID` is the environment's own game.
    public func inUse(forGame appID: String) -> String? {
        if let game = games[appID] {
            if let layer = game.layer { return layer }
            // nothing here can draw it: no layer to name
            guard game.choiceFits, !game.d3dmetalMissing else { return nil }
            if game.choice == "auto", let automatic = game.automatic { return automatic }
        }
        let own = appID.isEmpty ? "auto" : choice(forGame: appID)
        if own != "auto" { return own }
        if environment.choice != "auto" { return environment.choice }
        return environment.effective.flatMap { $0.isEmpty || $0 == "auto" ? nil : $0 }
    }

    /// What to set so the game draws with `id`: Automatic when that is what
    /// Automatic already means for it, since only Automatic is offered then.
    public func choiceToSet(_ id: String, forGame appID: String) -> String {
        id == automatic(forGame: appID) ? "auto" : id
    }

    /// The choices offered to one game: a listed game's own, else a launcher
    /// game's list or the environment's for a game of your own.
    public func choices(forGame appID: String) -> [String] {
        if appID.isEmpty { return environmentChoices }
        return games[appID].map { game in Self.ids.filter(game.available.contains) } ?? gameChoices
    }

    /// What Automatic draws the game with, when known.
    public func automatic(forGame appID: String) -> String? {
        if let game = games[appID] { return game.automatic }
        if !appID.isEmpty, environment.choice != "auto" { return environment.choice }
        return environment.effective.flatMap { $0.isEmpty || $0 == "auto" ? nil : $0 }
    }

    /// The game's saved choice when it looks unable to run the game: kept and
    /// still offered, with a note.
    public func unfitChoice(forGame appID: String) -> String? {
        guard let game = games[appID], !game.choiceFits else { return nil }
        return game.choice
    }

    /// The Direct3D 12 games here that D3DMetal, not added, would draw.
    public var missingD3DMetal: [String] {
        games.filter { $0.value.d3dmetalMissing }.keys.sorted()
    }
}

/// `gamebeyond performance --since EPOCH --json`. Only `seconds` is always
/// present; it is 0 when nothing was measured.
public struct PerformanceReport: Equatable, Sendable, Decodable {
    public let seconds: Double
    public let fps: Double?
    public let gpuMs: Double?
    public let frameMs: Double?
    /// "gpu", "cpu" or "none".
    public let limit: String?

    public init(seconds: Double, fps: Double? = nil, gpuMs: Double? = nil,
                frameMs: Double? = nil, limit: String? = nil) {
        self.seconds = seconds
        self.fps = fps
        self.gpuMs = gpuMs
        self.frameMs = frameMs
        self.limit = limit
    }

    public static func parse(_ output: String) -> PerformanceReport? {
        guard let start = output.firstIndex(of: "{"),
              let end = output.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONDecoder().decode(
            PerformanceReport.self, from: Data(String(output[start...end]).utf8))
    }
}
