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

    /// The engine this version of GameBeyond is pinned to. Optional so an
    /// older runtime still decodes; absent means no offer.
    public let pinnedEngine: String?

    /// After an app update, the engine it is pinned to is not the one staged.
    /// Until it is downloaded, the staged one keeps serving new games.
    public var engineUpdateAvailable: Bool {
        guard !needsEngine, let pinned = pinnedEngine, !pinned.isEmpty else { return false }
        return pinned != gameBeyondEngine
    }

    /// What the download offer says, with its size when it is known.
    public var engineDownloadPrompt: String {
        "GameBeyond needs its Windows engine\(sizeNote)."
    }

    public struct EngineOffer: Equatable, Sendable {
        public let title: String
        public let detail: String
    }

    /// The download row: the first engine, or a newer one; nil for none.
    public var engineOffer: EngineOffer? {
        if needsEngine {
            return EngineOffer(title: engineDownloadPrompt, detail: "Downloaded once, for every game.")
        }
        guard engineUpdateAvailable else { return nil }
        return EngineOffer(title: "A newer Windows engine is available\(sizeNote).",
                           detail: "New games use it; your games keep theirs until you update them.")
    }

    private var sizeNote: String {
        engineDownloadMegabytes.map { " (about \($0) MB)" } ?? ""
    }

    public static func parse(_ output: String) -> SystemReport? {
        guard let start = output.firstIndex(of: "{"),
              let end = output.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONDecoder().decode(
            SystemReport.self, from: Data(String(output[start...end]).utf8))
    }
}
