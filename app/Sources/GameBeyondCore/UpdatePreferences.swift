import Foundation

/// Hidden defaults for testing updates. Neither weakens them: every update
/// must still carry the EdDSA signature of the key in Info.plist.
public enum UpdatePreferences {
    /// "beta" also offers test releases: `defaults write <bundle id> GameBeyondUpdateChannel beta`
    public static let channelKey = "GameBeyondUpdateChannel"
    /// a feed to read instead of Info.plist's, such as a local `file://` one
    public static let feedKey = "GameBeyondUpdateFeedURL"

    public static func channels(from value: String?) -> Set<String> {
        value == "beta" ? ["beta"] : []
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
