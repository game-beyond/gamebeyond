import Foundation

/// The settings-page row for a game's own Windows engine: whether to offer an
/// update, why it cannot happen right now, or the way back after one.
public struct EngineUpdateRow: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case update, goBack, keep, showDetails
    }

    public let title: String
    public let detail: String
    public let actions: [Action]
    /// False while the game runs or its disk is away: the buttons show, greyed.
    public let actionable: Bool

    public init(title: String, detail: String, actions: [Action], actionable: Bool) {
        self.title = title
        self.detail = detail
        self.actions = actions
        self.actionable = actionable
    }

    /// - Parameters:
    ///   - outdated: the game's engine is not the staged one, as last read;
    ///     nil when never read.
    ///   - previousEngine: the engine a Go Back would bring back; empty for none.
    ///   - failed: the last update in this session did not finish.
    public static func make(game: String, outdated: Bool?, previousEngine: String,
                            running: Bool, offline: Bool, failed: Bool) -> EngineUpdateRow? {
        let older = "This game uses an older Windows engine."
        if offline {
            guard outdated == true else { return nil }
            return EngineUpdateRow(title: older,
                                   detail: "On a disk that isn't connected. Connect it to update.",
                                   actions: [.update], actionable: false)
        }
        if failed {
            return EngineUpdateRow(
                title: "The update didn't finish.",
                detail: "\(game) was put back the way it was. Nothing was lost.",
                actions: outdated == true ? [.showDetails, .update] : [.showDetails],
                actionable: !running)
        }
        if !previousEngine.isEmpty {
            return EngineUpdateRow(
                title: "Updated.",
                detail: running ? "Close \(game) to go back or keep the update."
                    : "If \(game) runs worse, you can go back.",
                actions: [.goBack, .keep], actionable: !running)
        }
        guard outdated == true else { return nil }
        return EngineUpdateRow(
            title: older,
            detail: running ? "Close \(game) to update it."
                : "Updating may fix problems or make it run better. You can go back if it doesn't.",
            actions: [.update], actionable: !running)
    }

    /// The confirmation before an update, as message and detail.
    public static func updateConfirmation(game: String) -> (message: String, detail: String) {
        ("Update \(game)'s Windows engine?",
         "It takes about a minute. Your games, saves and settings are kept.")
    }

    public static let goBackConfirmation = (
        message: "Go back to the previous Windows engine?",
        detail: "Windows settings and extras added since the update are undone. Saved games are kept.")

    /// The failure, in the words of the design, for the status line.
    public static func failure(game: String) -> String {
        "The update didn't finish, so \(game) was put back the way it was. Nothing was lost."
    }

    /// What a finished update says: a graphics choice the new engine lacks,
    /// when there was one, else that it is done.
    public static func success(output: String) -> String {
        output.components(separatedBy: .newlines)
            .first { $0.hasPrefix("The graphics choice ") } ?? "Updated the Windows engine"
    }
}
