import Foundation

/// What `gamebeyond status --json` reports.
///
/// The runtime is the single source of truth for wrapper state. The app used
/// to read the property list and derive paths itself, which meant two readers
/// of the same state — and twice, two different answers.
public struct EnvironmentStatus: Equatable, Sendable, Decodable {
    public let wrapper: String
    public let dataRoot: String
    /// Where the per-client environments live, so the app can address one
    /// other than the selected environment.
    public let environments: String
    public let engine: String
    /// False for an environment an older version created. GameBeyondEngine is
    /// the only engine, so such an environment can only be listed, stopped and
    /// removed — never launched or configured.
    ///
    /// Optional, and treated as supported when absent, so a runtime predating
    /// the field still decodes.
    public let supported: Bool?
    public var isSupported: Bool { supported ?? true }
    /// The compatibility profile this environment's prefix was built with:
    /// "modern" (64-bit) or "winxp32" (legacy, 32-bit-only). Optional so a
    /// runtime predating profiles still decodes; absent means modern.
    public let profile: String?
    public var isLegacyProfile: Bool { profile == "winxp32" }
    /// `WIDTHxHEIGHT`, or `off` for native windows.
    public let desktop: String
    public let msync: Bool
    /// Which Windows the prefix reports: win10, win81, win7 or winxp.
    public let windows: String
    /// "on" when Windows programs can reach the Mac's own Desktop, Documents
    /// and so on, "off" otherwise — read from the prefix, not the property
    /// list. Optional so a runtime predating the field still decodes.
    public let homeAccess: String?
    public var sharesHomeFolders: Bool { homeAccess == "on" }
    /// "on" when Windows programs draw at the display's full pixel density.
    /// Optional so a runtime predating the field still decodes.
    public let retina: String?
    public var drawsAtRetina: Bool { retina == "on" }
    /// "on" when games that offer NVIDIA DLSS get Apple's MetalFX instead.
    /// Optional so a runtime predating the field still decodes.
    public let dlss: String?
    public var usesDLSS: Bool { dlss == "on" }
    /// Whether the user's D3DMetal copy can do DLSS at all.
    public let dlssAvailable: Bool?
    public var offersDLSS: Bool { dlssAvailable ?? false }
    /// Windows extras whose every part winetricks has logged as installed.
    /// Optional so a runtime predating the field still decodes.
    public let installedComponents: [String]?
    public let steamInstalled: Bool
    public let steamUIFix: Bool
    /// Any wrapper process, which outlives Steam itself.
    public let running: Bool
    /// Path to the icon extracted from the game's own executable; empty
    /// until there is one.
    public let icon: String?
    /// Unix time of the last Play, as a string; empty when never.
    public let lastPlayed: String?
    public let steamRunning: Bool
    /// The engine update this environment can have, a way back from one, or
    /// one cut short; all optional, so a runtime without them still decodes.
    public let engineUpdateAvailable: Bool?
    public let previousEngine: String?
    public let engineUpdateInterrupted: Bool?
    public let engineUpdateProblem: String?
    /// when the kept update was prepared, in seconds since 1970
    public let engineUpdatedAt: Int?
    /// a finished update whose copies cannot be confirmed: why Go Back is not possible
    public let engineGoBackProblem: String?
    /// a record that cannot be trusted, with an engine in place to stay on
    public let engineUpdateCanForget: Bool?

    public init(json: Data) throws {
        self = try JSONDecoder().decode(EnvironmentStatus.self, from: json)
    }

    /// Tolerates leading noise, so the object need not start at the first byte.
    public static func parse(_ output: String) -> EnvironmentStatus? {
        guard let start = output.firstIndex(of: "{"),
              let end = output.lastIndex(of: "}"), start < end else { return nil }
        let slice = String(output[start...end])
        return try? EnvironmentStatus(json: Data(slice.utf8))
    }

    /// Whether a reading without a status should leave the page as it was:
    /// a status that did not answer in time, for an environment whose files
    /// are there on a connected disk or could not be read yet, is slow, not
    /// missing.
    public static func keepsPreviousDetails(answered: Bool, files: EnvironmentFiles?,
                                            filesRead: Bool = true) -> Bool {
        !answered && (files?.connected == true || !filesRead)
    }
}
