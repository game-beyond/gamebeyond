import Foundation

/// What the selected game runs through, as far as it is known: nothing is
/// guessed, an unknown part is nil.
public struct GraphicsChain: Equatable, Sendable {
    /// "1.0.0-beta.1"; nil for an engine without a release name.
    public let engineVersion: String?
    /// The graphics choice id drawing it, such as "d3dmetal".
    public let layer: String?
    /// DLSS through Apple's MetalFX: only D3DMetal has it, and only when on.
    public let upscaling: Bool

    public init(engine: String?, layer: String?, dlss: Bool, dlssAvailable: Bool) {
        engineVersion = engine.flatMap(Self.version(ofEngine:))
        self.layer = layer
        upscaling = layer == "d3dmetal" && dlss && dlssAvailable
    }

    private static let enginePrefix = "gamebeyond-engine-"

    /// The version in a release folder's name, `gamebeyond-engine-<version>`.
    public static func version(ofEngine name: String) -> String? {
        guard name.hasPrefix(enginePrefix), name.count > enginePrefix.count else { return nil }
        return String(name.dropFirst(enginePrefix.count))
    }

    /// The layer drawing one game, from its environment's options: an empty
    /// app id, a game of your own or a launcher's default, is the environment's.
    /// Nil when unknown or an id the app has no name for.
    public static func layer(forGame appID: String, options: GraphicsOptions?) -> String? {
        options?.inUse(forGame: appID).flatMap { GraphicsOptions.ids.contains($0) ? $0 : nil }
    }
}
