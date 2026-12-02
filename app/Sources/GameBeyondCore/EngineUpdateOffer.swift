import Foundation

/// What a game's page offers about its Windows engine, from its status: an
/// update, Go Back or Keep after one, or finishing one that was cut short.
/// An interrupted update is never offered as removal: the game still has its
/// engine, kept to go back to, and the next command puts it back.
public enum EngineUpdateOffer: Equatable, Sendable {
    case none
    case available
    case updated(previous: String)
    case interrupted
    /// the record cannot be trusted, so nothing acts on it
    case unreadable(String)

    public init(_ status: EnvironmentStatus) {
        if status.engineUpdateInterrupted == true {
            let problem = status.engineUpdateProblem ?? ""
            self = problem.isEmpty ? .interrupted : .unreadable(problem)
        } else if let previous = status.previousEngine, !previous.isEmpty {
            self = .updated(previous: previous)
        } else if status.engineUpdateAvailable == true {
            self = .available
        } else {
            self = .none
        }
    }

    public var title: String {
        switch self {
        case .none, .available: return "Windows engine"
        case .updated: return "Windows engine updated"
        case .interrupted: return "The last engine update didn't finish"
        case .unreadable: return "The last engine update can't be read"
        }
    }

    /// one short line beside the buttons
    public func detail(game: String, running: Bool) -> String {
        switch self {
        case .none: return ""
        case .available: return running ? "Close \(game) to update it." : "A newer one is ready. You can go back if it doesn't help."
        case .updated: return "If \(game) runs worse, you can go back."
        case .interrupted: return "Finish puts \(game) back the way it was. Nothing is lost."
        case .unreadable(let problem): return problem
        }
    }

    /// the whole story, for the row's tooltip and the confirmation
    public func explanation(game: String, launcher: Bool) -> String {
        let scope = launcher ? " It applies to every game in \(game)." : ""
        switch self {
        case .none: return ""
        case .available:
            return "\(game) uses an older Windows engine. Updating may fix problems or make it run better. "
                + "You can go back if it doesn't." + scope
        case .updated(let previous):
            return "The previous engine (\(previous)) is kept until you choose Keep." + scope
        case .interrupted:
            return "GameBeyond was stopped while it changed \(game)'s engine. Finishing puts it back the way it "
                + "was; it also happens by itself the next time you play."
        case .unreadable(let problem):
            return "GameBeyond can't tell how far the last engine update got (\(problem)), so it changed nothing. "
                + "Leave \(game)'s files as they are and ask for help."
        }
    }

    public static func updateQuestion(game: String) -> (title: String, text: String) {
        ("Update \(game)'s Windows engine?",
         "It takes about a minute. Your games, saves and settings are kept.")
    }

    public static func goBackQuestion(game: String) -> (title: String, text: String) {
        ("Go back to the previous Windows engine?",
         "Windows settings and extras added to \(game) since the update are undone, and games installed since "
            + "may need installing again. Saved games are kept.")
    }

    public static func keepQuestion(game: String) -> (title: String, text: String) {
        ("Keep the new Windows engine?",
         "The previous one is deleted to free its space, so \(game) can't go back to it afterwards.")
    }
}
