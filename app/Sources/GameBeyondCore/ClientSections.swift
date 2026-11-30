import Foundation

/// How the client list divides into the sidebar's two sections.
///
/// This lived in the view as two inline filters, and a client went missing
/// from both at once — an environment that existed but had not finished
/// installing appeared in neither. Splitting it here makes that provable.
public enum ClientSections {
    /// Clients with an environment, finished or not, plus any being built.
    /// An unfinished install belongs here: the environment exists and can be
    /// worked with.
    public static func environments(
        _ clients: [GameClient],
        installing: Set<String> = []
    ) -> [GameClient] {
        clients.filter { $0.hasEnvironment || installing.contains($0.id) }
    }

    /// Clients with no environment yet.
    public static func available(
        _ clients: [GameClient],
        installing: Set<String> = []
    ) -> [GameClient] {
        clients.filter { !$0.hasEnvironment && !installing.contains($0.id) }
    }
}
