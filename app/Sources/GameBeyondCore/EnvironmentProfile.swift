import Foundation

/// The compatibility profile a new environment's prefix is built with.
/// `new-env NAME --profile winxp32` is the runtime's own switch; this is only
/// the two choices the app offers and what to call each one.
public enum EnvironmentProfile: String, CaseIterable, Sendable {
    /// 64-bit Windows 10. Suits almost everything.
    case modern
    /// A legacy, 32-bit-only Windows XP prefix. For 32-bit Direct3D 9 titles
    /// that crash in a 64-bit prefix, such as Need for Speed: Most Wanted.
    case winxp32

    public var label: String {
        switch self {
        case .modern: "Modern"
        case .winxp32: "Classic (Windows XP)"
        }
    }

    public var detail: String {
        switch self {
        case .modern: "For almost every game."
        case .winxp32: "For older games from the Windows XP era that will not "
            + "start in Modern, such as Need for Speed: Most Wanted."
        }
    }
}
