import Foundation

/// A game Steam has installed in the wrapper.
public struct SteamGame: Equatable, Sendable, Identifiable {
    public let appID: String
    public let name: String
    public let installDirectory: String
    /// Bytes on disk, as Steam last recorded them. Zero when unknown.
    public let sizeOnDisk: Int64
    /// When Steam last launched it. Nil for a game never played here.
    public let lastPlayed: Date?
    /// Which environment holds it. Home lists every environment's library at
    /// once, so a game has to carry its own environment: playing one from the
    /// shelf otherwise ran `play` against whichever environment was selected.
    public let environment: String

    /// Unique across environments, so the same game installed twice does not
    /// collapse into one row.
    public var id: String { environment + ":" + (titleFolder ?? appID) }

    /// For a game started through another launcher than Steam: its Windows
    /// install folder, which that launcher is asked to start.
    public let titleFolder: String?

    public init(
        appID: String,
        name: String,
        installDirectory: String,
        sizeOnDisk: Int64,
        lastPlayed: Date? = nil,
        environment: String = "",
        titleFolder: String? = nil
    ) {
        self.titleFolder = titleFolder
        self.appID = appID
        self.name = name
        self.installDirectory = installDirectory
        self.sizeOnDisk = sizeOnDisk
        self.lastPlayed = lastPlayed
        self.environment = environment
    }
}

/// Reads Steam's own installation records.
///
/// Steam writes one `appmanifest_<appid>.acf` per installed game. They are
/// Valve's KeyValues format, but the fields needed here are flat quoted pairs,
/// so a full parser would be more machinery than the job needs.
public enum SteamLibrary {
    public static func steamRoot(wrapper: String) -> String {
        wrapper + "/Contents/drive_c/Program Files (x86)/Steam"
    }

    /// Parses one manifest. Returns nil when the required fields are absent, so
    /// a partial download or a file Steam is mid-write cannot produce a
    /// half-populated entry.
    public static func game(fromManifest text: String, environment: String = "") -> SteamGame? {
        func value(_ key: String) -> String? {
            for line in text.components(separatedBy: .newlines) {
                let fields = line.components(separatedBy: "\"").filter { !$0.isBlank }
                guard fields.count >= 2, fields[0] == key else { continue }
                return fields[1]
            }
            return nil
        }
        guard let appID = value("appid"),
              let name = value("name"),
              let installDirectory = value("installdir"),
              !appID.isEmpty, !name.isEmpty else { return nil }
        // Steam writes 0 for a game it has never launched.
        let played = TimeInterval(value("LastPlayed") ?? "") ?? 0
        return SteamGame(
            appID: appID,
            name: name,
            installDirectory: installDirectory,
            sizeOnDisk: Int64(value("SizeOnDisk") ?? "") ?? 0,
            lastPlayed: played > 0 ? Date(timeIntervalSince1970: played) : nil,
            environment: environment
        )
    }

    /// Steam installs these like games, but nothing in them can be played.
    public static let nonGames: Set<String> = ["228980"] // Steamworks Common Redistributables

    /// Every installed game, most recently played first so the list doubles as
    /// a quick-launch shelf. Games never played fall to the end, by name.
    /// Every game a launcher's environment holds, whichever launcher it is.
    public static func library(wrapper: String, environment: String) -> [SteamGame] {
        environment == "rockstar"
            ? RockstarLibrary.games(wrapper: wrapper, environment: environment)
            : games(wrapper: wrapper, environment: environment)
    }

    public static func games(
        wrapper: String,
        environment: String = "",
        fileManager: FileManager = .default
    ) -> [SteamGame] {
        let steamapps = steamRoot(wrapper: wrapper) + "/steamapps"
        guard let entries = try? fileManager.contentsOfDirectory(atPath: steamapps) else {
            return []
        }
        return entries
            .filter { $0.hasPrefix("appmanifest_") && $0.hasSuffix(".acf") }
            .compactMap { entry in
                guard let text = try? String(contentsOfFile: steamapps + "/" + entry,
                                             encoding: .utf8) else { return nil }
                return game(fromManifest: text, environment: environment)
            }
            .filter { !nonGames.contains($0.appID) }
            .sorted(by: recentlyPlayedFirst)
    }

    /// The portrait cover Steam cached for a game it has shown in its library,
    /// read from the user's own client rather than kept here; see
    /// docs/licensing.md. Older clients kept it flat beside the others.
    public static func cover(
        wrapper: String, appID: String, fileManager: FileManager = .default
    ) -> String? {
        cached("library_600x900.jpg", wrapper: wrapper, appID: appID, fileManager: fileManager)
    }

    /// The wide banner Steam cached beside the cover.
    public static func banner(
        wrapper: String, appID: String, fileManager: FileManager = .default
    ) -> String? {
        cached("library_hero.jpg", wrapper: wrapper, appID: appID, fileManager: fileManager)
    }

    private static func cached(
        _ file: String, wrapper: String, appID: String, fileManager: FileManager
    ) -> String? {
        guard !appID.isEmpty else { return nil }
        let cache = steamRoot(wrapper: wrapper) + "/appcache/librarycache"
        return [cache + "/\(appID)/" + file, cache + "/\(appID)_" + file]
            .first(where: fileManager.fileExists(atPath:))
    }

    /// Exposed so the ordering can be tested without a filesystem.
    public static func recentlyPlayedFirst(_ a: SteamGame, _ b: SteamGame) -> Bool {
        switch (a.lastPlayed, b.lastPlayed) {
        case let (x?, y?):
            return x == y
                ? a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                : x > y
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil):
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }
}

private extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespaces).isEmpty }
}
