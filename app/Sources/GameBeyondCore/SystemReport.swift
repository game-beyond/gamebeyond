import Foundation

/// What `gamebeyond doctor --json` reports: the machine's readiness, so a new
/// user can see what is missing without opening a terminal.
public struct SystemReport: Equatable, Sendable, Decodable {
    public let macOS: String
    public let architecture: String
    /// Free space on the volume holding the home folder, already formatted.
    public let freeDisk: String
    public let rosetta: Bool
    /// The staged GameBeyondEngine beta artifact, if one is available for new
    /// environments. Optional so older bundled runtimes remain decodable.
    public let gameBeyondEngine: String?
    /// The size of the engine download, nil while the release is not pinned.
    public let engineDownloadMegabytes: Int?
    /// Whether the engine this app pins is downloaded. After an app update
    /// it is not, while the one staged before stays in use for new games.
    public let pinnedEngineStaged: Bool

    /// The newest copy of Apple's D3DMetal the user has added; empty or
    /// absent when there is none.
    public let d3dmetal: String?

    /// Everything a game needs before it can run.
    public var isReady: Bool {
        !blocksInstalls
    }

    /// Nothing can be added until the engine and Rosetta are here.
    public var blocksInstalls: Bool { needsEngine || !rosetta }

    public var hasD3DMetal: Bool { !(d3dmetal ?? "").isEmpty }

    /// Nothing can be installed or played until the engine is downloaded.
    public var needsEngine: Bool { (gameBeyondEngine ?? "").isEmpty }

    /// The staged engine still works, so this is an offer, not a requirement.
    public var engineUpdateAvailable: Bool { !needsEngine && !pinnedEngineStaged }

    public var offersEngineDownload: Bool { needsEngine || engineUpdateAvailable }

    /// What the download offer says, with its size when it is known.
    public var engineDownloadPrompt: String {
        let size = engineDownloadMegabytes.map { " (about \($0) MB)" } ?? ""
        return engineUpdateAvailable
            ? "This version of GameBeyond uses a different Windows engine\(size)."
            : "GameBeyond needs its Windows engine\(size)."
    }

    public var engineDownloadDetail: String {
        engineUpdateAvailable
            ? "New games will use it. Your games keep the one they have."
            : "Downloaded once, for every game."
    }

    public static func parse(_ output: String) -> SystemReport? {
        guard let start = output.firstIndex(of: "{"),
              let end = output.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONDecoder().decode(
            SystemReport.self, from: Data(String(output[start...end]).utf8))
    }
}
