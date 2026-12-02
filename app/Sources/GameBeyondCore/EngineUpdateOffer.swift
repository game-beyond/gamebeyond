import Foundation

/// What a game's page offers about its Windows engine, from its status: an
/// update, Go Back or Keep after one, or finishing one that was cut short.
/// An interrupted update is never offered as removal: the game still has its
/// engine, kept to go back to, and the next command puts it back.
public enum EngineUpdateOffer: Equatable, Sendable {
    case none
    case available
    case updated(previous: String, on: Date?)
    case interrupted
    /// the record cannot be trusted, so nothing acts on it
    case unreadable(String)

    public init(_ status: EnvironmentStatus) {
        if status.engineUpdateInterrupted == true {
            let problem = status.engineUpdateProblem ?? ""
            self = problem.isEmpty ? .interrupted : .unreadable(problem)
        } else if let previous = status.previousEngine, !previous.isEmpty {
            let seconds = status.engineUpdatedAt ?? 0
            self = .updated(previous: previous, on: seconds > 0 ? Date(timeIntervalSince1970: TimeInterval(seconds)) : nil)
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
        case .updated(let previous, _):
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

    /// what Go Back undoes, read from what it puts back: the engine, the
    /// hives, the renderer record and the Windows folder as they were when the
    /// update was prepared; the user folders and game folders stay
    public static func goBackQuestion(game: String, updated: Date?) -> (title: String, text: String) {
        let since = updated.map { " on " + $0.formatted(date: .long, time: .omitted) } ?? ""
        return ("Go back to the previous Windows engine?",
                "This undoes \(game)'s Windows settings and anything installed into Windows since the update\(since), "
                    + "including sign-ins some launchers keep there. Your games and the files in your user folders "
                    + "are kept. A few older games save into Windows settings; their saves from after the update "
                    + "would be lost.")
    }

    public static func keepQuestion(game: String) -> (title: String, text: String) {
        ("Keep the new Windows engine?",
         "The previous one is deleted to free its space, so \(game) can't go back to it afterwards.")
    }
}
