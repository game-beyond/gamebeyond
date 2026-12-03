import Foundation

/// Hidden defaults for testing updates. Every update must still carry the
/// EdDSA signature of the key in Info.plist, so neither can get anything
/// unsigned installed; but a local process can point the feed at an empty
/// one and so stop updates arriving.
public enum UpdatePreferences {
    /// "beta" also offers test releases: `defaults write <bundle id> GameBeyondUpdateChannel beta`
    public static let channelKey = "GameBeyondUpdateChannel"
    /// a feed to read instead of Info.plist's, such as a local `file://` one
    public static let feedKey = "GameBeyondUpdateFeedURL"

    /// A test release keeps getting test releases: someone who installed a
    /// beta would otherwise never be offered the next one.
    public static func channels(from value: String?, version: String?) -> Set<String> {
        value == "beta" || isTestRelease(version) ? ["beta"] : []
    }

    /// 0.1.0-beta.1, 1.0.0-rc.2: bin/release's spelling of a test release.
    public static func isTestRelease(_ version: String?) -> Bool {
        guard let version else { return false }
        return ["-alpha.", "-beta.", "-rc."].contains { version.contains($0) }
    }

    /// A developer build carries no feed (bin/release adds it), so without an
    /// override it never starts the updater: Sparkle refuses to start feedless.
    public static func hasFeed(bundled: String?, override: String?) -> Bool {
        feed(from: override) != nil || feed(from: bundled) != nil
    }

    /// Nil keeps Info.plist's feed.
    public static func feed(from value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty,
              let url = URL(string: value), url.scheme != nil else { return nil }
        return value
    }
}
