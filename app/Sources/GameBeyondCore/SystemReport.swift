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

    /// Apple's Command Line Tools, which the runtime's helpers need. Optional
    /// so older bundled runtimes remain decodable.
    public let developerTools: Bool?

    /// Everything a game needs before it can run.
    public var isReady: Bool {
        rosetta && !blocksInstalls
    }

    public var needsDeveloperTools: Bool { developerTools == false }

    /// Nothing can be added until these are here.
    public var blocksInstalls: Bool { needsEngine || needsDeveloperTools }

    /// Nothing can be installed or played until the engine is downloaded.
    public var needsEngine: Bool { (gameBeyondEngine ?? "").isEmpty }

    /// What the download offer says, with its size when it is known.
    public var engineDownloadPrompt: String {
        let size = engineDownloadMegabytes.map { " (about \($0) MB)" } ?? ""
        return "GameBeyond needs its Windows engine\(size)."
    }

    public static func parse(_ output: String) -> SystemReport? {
        guard let start = output.firstIndex(of: "{"),
              let end = output.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONDecoder().decode(
            SystemReport.self, from: Data(String(output[start...end]).utf8))
    }
}
