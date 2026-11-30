import Foundation

/// Maps Wine server processes back to the environment bundles that own them.
/// Every wrapper has its own server, which is the session boundary for its
/// game, virtual desktop, helper processes, and crash debugger.
public enum EnvironmentSessions {
    /// - Parameter moved: id by where a moved environment's files really are.
    ///   Its processes run from there, not from the link left in the root.
    public static func runningIDs(
        inCommands commands: [String],
        environmentsRoot: String,
        moved: [String: String] = [:]
    ) -> Set<String> {
        let prefix = environmentsRoot + "/"
        // The legacy marker stays so an environment an older version created
        // still shows as running, which is what keeps the app from offering to
        // delete one out from under a live game. Recognising it is not running
        // it.
        let markers = [
            "/Contents/SharedSupport/wine/",
            "/Contents/SharedSupport/gamebeyond-engine/",
        ]
        return Set(commands.compactMap { command in
            guard command.contains("wineserver"),
                  let end = markers.compactMap({ command.range(of: $0) }).first
            else { return nil }
            let bundle = String(command[..<end.lowerBound])
            if let id = moved[bundle] { return id }
            guard bundle.hasPrefix(prefix), bundle.hasSuffix(".app") else { return nil }
            let id = String(bundle.dropFirst(prefix.count).dropLast(".app".count))
            guard !id.isEmpty, !id.contains("/") else { return nil }
            return id
        })
    }
}
