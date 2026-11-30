import Foundation

/// Locates the GameBeyond installation that owns this app bundle.
///
/// The bundle normally sits at `<root>/app/build/GameBeyond.app`, and
/// `/Applications/GameBeyond.app` is a symbolic link to it, so the search
/// resolves links first and then walks up looking for the runtime command.
/// Nothing is compiled in; `GAMEBEYOND_ROOT` overrides the search entirely.
public enum GameBeyondPaths {
    /// Number of parent directories to examine before giving up.
    static let searchDepth = 6

    public static let root: String = resolveRoot(
        from: Bundle.main.bundleURL,
        bundledRuntime: Bundle.main.resourceURL?.appendingPathComponent("runtime"),
        environment: ProcessInfo.processInfo.environment
    )

    public static var manager: String { "\(root)/bin/gamebeyond" }
    /// The wrapper is generated state, so it is not under `root` once an
    /// installed bundle carries the runtime inside itself.
    public static var wrapper: String { WrapperLocation.wrapper() }

    /// Whether `root` actually contains a usable runtime command.
    public static var isResolved: Bool { isRuntimeRoot(root) }

    public static func isRuntimeRoot(_ path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: "\(path)/bin/gamebeyond")
    }

    /// Exposed for testing so the search can run against a fixture tree.
    ///
    /// A built bundle carries the runtime in `Contents/Resources/runtime`, so it
    /// works wherever it is copied. The walk-up is the development fallback,
    /// for running straight out of a checkout.
    public static func resolveRoot(
        from bundleURL: URL,
        bundledRuntime: URL? = nil,
        environment: [String: String] = [:]
    ) -> String {
        if let override = environment["GAMEBEYOND_ROOT"], !override.isEmpty {
            return override
        }
        if let bundled = bundledRuntime, isRuntimeRoot(bundled.path) {
            return bundled.path
        }
        var directory = bundleURL.resolvingSymlinksInPath()
        for _ in 0..<searchDepth {
            let parent = directory.deletingLastPathComponent()
            // deletingLastPathComponent() is a no-op at the filesystem root, so
            // compare rather than only checking for "/" and looping forever.
            if parent.path == directory.path { break }
            directory = parent
            if isRuntimeRoot(directory.path) { return directory.path }
        }
        return directory.path
    }
}
