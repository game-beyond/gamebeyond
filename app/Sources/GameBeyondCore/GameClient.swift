import Foundation

/// A Windows game client the runtime can fetch and install.
///
/// The runtime owns the catalogue, including every download URL, so this is
/// only what the app needs to draw a row: `gamebeyond clients` prints it.
public struct GameClient: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public enum State: String, Sendable {
        /// No environment.
        case available
        /// An environment exists but the client is not in it, which is what an
        /// interrupted install leaves. Usable, so it can be retried or
        /// repaired rather than thrown away.
        case incomplete
        /// Environment and client both present.
        case installed
        /// Moved to a disk that is not connected.
        case offline
    }

    public let state: State
    /// The icon the game's executable carries, extracted by the runtime.
    public let icon: String?
    /// When Play last started this environment.
    public let lastPlayed: Date?
    /// Whether Play would do anything: an installed launcher, or a game with
    /// its executable chosen.
    public let playable: Bool

    /// Whether an environment exists, finished or not.
    public var hasEnvironment: Bool { state != .available }
    /// Whether the client itself is there.
    public var installed: Bool { state == .installed }

    /// The catalogue knows a launcher's name and state; only the environment
    /// list knows its icon and when it was last played. One list of both,
    /// with launchers keeping those, and games of your own added after them.
    public static func merged(catalogue: [GameClient],
                              environments: [GameClient]) -> [GameClient] {
        let known = Set(catalogue.map(\.id))
        let listed = Dictionary(environments.map { ($0.id, $0) },
                                uniquingKeysWith: { first, _ in first })
        return catalogue.map { client in
            GameClient(id: client.id, name: client.name, state: client.state,
                       icon: client.icon ?? listed[client.id]?.icon,
                       lastPlayed: client.lastPlayed ?? listed[client.id]?.lastPlayed,
                       playable: client.playable)
        } + environments.filter { !known.contains($0.id) }
    }

    public init(id: String, name: String, state: State = .available,
                icon: String? = nil, lastPlayed: Date? = nil, playable: Bool = false) {
        self.id = id
        self.name = name
        self.state = state
        self.icon = icon
        self.lastPlayed = lastPlayed
        self.playable = playable
    }

    /// The library from the runtime's last answers to `clients` and
    /// `environments`, nil for one never answered. An answer that is empty
    /// counts; with no catalogue at all the known list stands.
    public static func library(catalogue: String?, environments: String?,
                               known: [GameClient]) -> [GameClient] {
        guard let catalogue else { return known }
        return merged(catalogue: parse(catalogue),
                      environments: parseEnvironments(environments ?? ""))
    }

    /// Parses `gamebeyond environments` output: `id|name`. These may include
    /// environments the catalogue knows nothing about, made for an installer
    /// of the user's own.
    public static func parseEnvironments(_ output: String) -> [GameClient] {
        output.components(separatedBy: .newlines).compactMap { line in
            let fields = line.trimmingCharacters(in: .whitespaces)
                .components(separatedBy: "|")
            guard fields.count >= 2 else { return nil }
            let id = fields[0].trimmingCharacters(in: .whitespaces)
            let name = fields[1].trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, !name.isEmpty else { return nil }
            let field = { (index: Int) -> String in
                fields.count > index ? fields[index].trimmingCharacters(in: .whitespaces) : ""
            }
            let icon = field(3)
            let played = TimeInterval(field(4)).map { Date(timeIntervalSince1970: $0) }
            return GameClient(id: id, name: name,
                              state: field(2) == "offline" ? .offline : .installed,
                              icon: icon.isEmpty ? nil : icon, lastPlayed: played,
                              playable: field(5) == "yes")
        }
    }

    /// The ids `gamebeyond environments` marks `running`. The runtime finds
    /// Wine processes by the engine they map, orphans included, which a
    /// command-line scan cannot.
    public static func runningEnvironmentIDs(_ output: String) -> Set<String> {
        Set(output.components(separatedBy: .newlines).compactMap { line in
            let fields = line.components(separatedBy: "|")
            guard fields.count >= 3, fields[2].trimmingCharacters(in: .whitespaces) == "running"
            else { return nil }
            return fields[0].trimmingCharacters(in: .whitespaces)
        })
    }

    /// Parses `gamebeyond clients` output: `id|name|installed`. The runtime
    /// keeps the order, which runs from the most used client downwards.
    public static func parse(_ output: String) -> [GameClient] {
        output.components(separatedBy: .newlines).compactMap { line in
            let fields = line.trimmingCharacters(in: .whitespaces)
                .components(separatedBy: "|")
            guard fields.count >= 3 else { return nil }
            let id = fields[0].trimmingCharacters(in: .whitespaces)
            let name = fields[1].trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, !name.isEmpty else { return nil }
            let state = State(rawValue: fields[2].trimmingCharacters(in: .whitespaces))
            return GameClient(id: id, name: name, state: state ?? .available)
        }
    }

    /// A stand-in mark. Vendor logos are not committed here, and extracting
    /// them from a vendor's own binaries is worse than a clear placeholder, so
    /// each client gets a distinct symbol and colour instead. Steam is the
    /// exception: its icon is read from the installed client at runtime.
    public var symbol: String {
        switch id {
        case "steam": "cloud.fill"
        case "epic": "gamecontroller.fill"
        case "gog": "hexagon.fill"
        case "battlenet": "shield.lefthalf.filled"
        case "ea": "a.circle.fill"
        case "ubisoft": "circle.circle.fill"
        case "rockstar": "star.fill"
        default: "square.and.arrow.down"
        }
    }

    /// Roughly the vendor's own colour, so the list is scannable at a glance.
    /// Returned as components rather than a Color, to keep this free of
    /// SwiftUI.
    public var tint: (red: Double, green: Double, blue: Double) {
        switch id {
        case "steam": (0.10, 0.40, 0.68)
        case "epic": (0.55, 0.55, 0.58)
        case "gog": (0.53, 0.24, 0.72)
        case "battlenet": (0.09, 0.47, 0.85)
        case "ea": (0.90, 0.30, 0.24)
        case "ubisoft": (0.20, 0.62, 0.90)
        case "rockstar": (0.96, 0.72, 0.12)
        default: (0.45, 0.45, 0.48)
        }
    }
}
