import Foundation

/// Finds the Wine wrapper holding the prefix, Steam and games.
///
/// This mirrors `bin/gamebeyond`, which is the source of truth: generated state
/// lives under `GAMEBEYOND_DATA`, defaulting to
/// `~/Library/Application Support/GameBeyond`. The rule is duplicated here only
/// because the app needs the answer synchronously; `status` reports the same
/// path and they must agree.
public enum WrapperLocation {
    public static func dataRoot(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> String {
        if let override = environment["GAMEBEYOND_DATA"], !override.isEmpty {
            return override
        }
        return "\(home)/Library/Application Support/GameBeyond"
    }

    /// Known without asking the runtime, so the library can be read whether
    /// or not the selected game's status can.
    public static func environments(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> String {
        "\(dataRoot(environment: environment, home: home))/Environments"
    }

    public static func wrapper(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> String {
        "\(environments(environment: environment, home: home))/steam.app"
    }
}
