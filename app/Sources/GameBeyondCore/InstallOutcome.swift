import Foundation

/// How a client install went. The installer exits 0 whether or not it
/// finished, so the client's state after it is the judge, but only when the
/// catalogue answered: a stale one still shows the state from before.
public enum InstallOutcome: Equatable, Sendable {
    case installed
    /// The reason the runtime gave, such as a full disk.
    case stated(String)
    case unfinished
    case notInstalled

    public static func judge(state: GameClient.State?, catalogueAnswered: Bool,
                             code: Int32, output: String) -> InstallOutcome {
        if catalogueAnswered ? state == .installed : code == 0 { return .installed }
        if code != 0, let reason = CommandFailure.statedReason(output) { return .stated(reason) }
        if catalogueAnswered, state == .incomplete { return .unfinished }
        return .notInstalled
    }
}
