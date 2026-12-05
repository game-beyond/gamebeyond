import Foundation

/// Identifies a Steam game running inside the wrapper.
///
/// Quitting GameBeyond stops the whole environment, so it has to be able to say
/// whether that would close a game someone is playing.
public enum RunningGame {
    /// Steam installs every game under `steamapps/common/<name>`, so a wrapper
    /// process running from there is a game rather than Steam or a helper.
    static let marker = "/steamapps/common/"

    /// Extracts the game's folder name from a process command line, or nil if
    /// the line is not a running game.
    ///
    /// Only Wine processes count, and Wine reports a Windows path as argv[0],
    /// so the line must *begin* with a drive letter. Matching anywhere in the
    /// line instead would count any command that merely mentions a game — a
    /// shell copying files into the folder, or this project's own tests.
    public static func name(fromCommand command: String) -> String? {
        guard startsWithDriveLetter(command) else { return nil }
        let windowsMarker = marker.replacingOccurrences(of: "/", with: "\\")
        for separator in [windowsMarker, marker] {
            guard let range = command.range(of: separator) else { continue }
            let rest = command[range.upperBound...]
            let folder = rest.prefix { $0 != "/" && $0 != "\\" }
            guard !folder.isEmpty, folder.endIndex < rest.endIndex else { continue }
            let afterFolder = rest[rest.index(after: folder.endIndex)...]
            let executable = afterFolder.prefix { !$0.isWhitespace }
            guard executable.lowercased().hasSuffix(".exe") else { continue }
            let name = folder.trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return name }
        }
        return nil
    }

    /// True for `C:\...`, which is how Wine renders a Windows executable path.
    static func startsWithDriveLetter(_ command: String) -> Bool {
        let characters = Array(command.prefix(3))
        guard characters.count == 3 else { return false }
        return characters[0].isLetter && characters[1] == ":" && characters[2] == "\\"
    }

    /// Whether a game installed by another launcher than Steam is running:
    /// a Wine process whose executable lies inside the title's own folder, or
    /// its launcher still starting it (Rockstar takes a minute to get there).
    /// Windows paths ignore case, so the comparison does too.
    public static func isRunning(titleFolder: String, inCommands commands: [String]) -> Bool {
        var folder = titleFolder.lowercased()
        while folder.hasSuffix("\\") { folder.removeLast() }
        guard !folder.isEmpty else { return false }
        return commands.contains { command in
            guard startsWithDriveLetter(command) else { return false }
            let line = command.lowercased()
            if line.hasPrefix(folder + "\\") {
                return line.dropFirst(folder.count + 1).contains(".exe")
            }
            guard let asked = line.range(of: " -launchtitleinfolder " + folder) else { return false }
            return line[asked.upperBound...].first.map { $0 == " " || $0 == "\\" } ?? true
        }
    }

    /// The first game found among the given command lines.
    public static func first(inCommands commands: [String]) -> String? {
        for command in commands {
            if let name = name(fromCommand: command) { return name }
        }
        return nil
    }

    /// The first running game that is one of these install folders: process
    /// names say nothing of the environment, so a game running in Steam is
    /// not shown on another launcher's page.
    public static func first(inCommands commands: [String], installedIn folders: [String]) -> String? {
        let installed = Set(folders.map { $0.lowercased() })
        for command in commands {
            if let name = name(fromCommand: command), installed.contains(name.lowercased()) { return name }
        }
        return nil
    }

}
