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

    struct Game: Equatable, Sendable, Decodable {
        let choice: String
    }

    public let environment: Environment
    let games: [String: Game]
    public let gameAvailable: [String]

    /// Every choice the app knows, in menu order. An id the runtime offers
    /// beyond these has no name to show, so it is left out.
    public static let ids = ["auto", "d3dmetal", "dxvk", "dxmt", "builtin"]

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        environment = try container.decode(Environment.self, forKey: .environment)
        games = try container.decodeIfPresent([String: Game].self, forKey: .games) ?? [:]
        gameAvailable = try container.decodeIfPresent([String].self, forKey: .gameAvailable) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case environment, games, gameAvailable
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

    /// What actually drew the game: its own choice, else the environment's,
    /// else what "auto" resolves to. Nil when that is unknown. An empty
    /// `appID` is the environment's own game.
    public func inUse(forGame appID: String) -> String? {
        let own = appID.isEmpty ? "auto" : choice(forGame: appID)
        if own != "auto" { return own }
        if environment.choice != "auto" { return environment.choice }
        return environment.effective.flatMap { $0.isEmpty || $0 == "auto" ? nil : $0 }
    }

    /// What to set so the game draws with `id`: Automatic when that is what
    /// Automatic already means for it, since only Automatic is offered then.
    public func choiceToSet(_ id: String, forGame appID: String) -> String {
        let automatic = appID.isEmpty || environment.choice == "auto"
            ? environment.effective : environment.choice
        return id == automatic ? "auto" : id
    }

    /// The choices offered to one game: a launcher game's own list, or the
    /// environment's for a game of your own.
    public func choices(forGame appID: String) -> [String] {
        appID.isEmpty ? environmentChoices : gameChoices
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
