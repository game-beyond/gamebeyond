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

    /// One game, keyed by Steam app id, or "" for a game of your own. All but
    /// `choice` are absent from a runtime that predates them, and for a game
    /// with a saved choice that is no longer installed.
    public struct Game: Equatable, Sendable, Decodable {
        public let choice: String
        /// Direct3D versions its files import; empty is unknown.
        public let direct3d: [Int]?
        public let dotnet: Bool?
        /// The choices that can run it.
        public let available: [String]?
        /// The layer that actually draws it: d3dmetal, dxvk, dxmt or builtin.
        public let layer: String?
        /// Whether that layer can run it.
        public let works: Bool?
        /// The layer Automatic would draw it with.
        public let automatic: String?
        /// Automatic would draw it with D3DMetal, which is not added.
        public let d3dmetalMissing: Bool?
        /// Known-good settings checked on a Mac, when there are any.
        public let profile: Profile?
    }

    public struct Profile: Equatable, Sendable, Decodable {
        public let graphics: String?
        public let avoid: [String]?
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

    /// What actually draws the game: the runtime's word for it, else its own
    /// choice, the environment's, or what "auto" resolves to. Nil when that is
    /// unknown. An empty `appID` is the environment's own game.
    public func inUse(forGame appID: String) -> String? {
        if let layer = games[appID]?.layer { return layer }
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

    /// The choices offered to one game: those that can run it, or, from a
    /// runtime that does not say, a launcher game's list or the environment's
    /// for a game of your own.
    public func choices(forGame appID: String) -> [String] {
        if appID.isEmpty { return environmentChoices }
        return games[appID]?.available.map { available in Self.ids.filter(available.contains) }
            ?? gameChoices
    }

    /// What Automatic draws the game with, when known.
    public func automatic(forGame appID: String) -> String? {
        if let automatic = games[appID]?.automatic { return automatic }
        if !appID.isEmpty, environment.choice != "auto" { return environment.choice }
        return environment.effective.flatMap { $0.isEmpty || $0 == "auto" ? nil : $0 }
    }

    /// The game's saved choice when it cannot run the game: kept, not offered.
    public func unfitChoice(forGame appID: String) -> String? {
        guard let game = games[appID], let available = game.available,
              game.choice != "auto", !available.contains(game.choice) else { return nil }
        return game.choice
    }

    /// The games Automatic would draw with D3DMetal, were it added, by key.
    public var missingD3DMetal: [String] {
        games.filter { $0.value.d3dmetalMissing == true }.keys.sorted()
    }

    /// False only when the runtime says nothing it uses can run the game.
    public func works(forGame appID: String) -> Bool {
        games[appID]?.works ?? true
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
