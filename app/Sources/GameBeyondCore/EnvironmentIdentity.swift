import Foundation

/// The runtime uses a small ASCII slug for an environment directory. Keeping
/// the same rule here lets the UI select a new environment before its clone has
/// finished, while parsing the command output prevents progress text becoming
/// an environment id.
public enum EnvironmentIdentity {
    /// The runtime's rule exactly: ASCII letters, lowercased, and digits are
    /// kept, every other run becomes one `-`, none leads, at most forty
    /// characters, none trails. Cutting before trimming left "…a-".
    public static func identifier(for name: String) -> String {
        var slug = ""
        for scalar in name.unicodeScalars {
            switch scalar.value {
            case 48...57, 97...122: slug.unicodeScalars.append(scalar)
            case 65...90: slug.unicodeScalars.append(UnicodeScalar(UInt8(scalar.value + 32)))
            default: if !slug.isEmpty, slug.last != "-" { slug.append("-") }
            }
        }
        var identifier = String(slug.prefix(40))
        while identifier.last == "-" { identifier.removeLast() }
        return identifier
    }

    /// Why a name cannot be used for a new game; nil when it can, or when
    /// nothing has been typed yet.
    public enum NameProblem: Equatable, Sendable {
        /// Nothing in it the runtime can name a folder by, such as "ゼルダ".
        case noLetters
        /// A launcher's, which is added from the list rather than as a game.
        case launcher(String)
        /// A game or launcher already in the library.
        case taken
        /// A game of your own already there that cannot be played, such as
        /// one left half-made by a cancelled add: removing it frees the name.
        case unfinished
    }

    /// - Parameters:
    ///   - existing: ids already in the library, including ones being made
    ///     right now.
    ///   - unfinished: those of them that are games of your own not ready to
    ///     play.
    public static func problem(withName name: String, launchers: [GameClient],
                               existing: Set<String>,
                               unfinished: Set<String> = []) -> NameProblem? {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let id = identifier(for: name)
        guard !id.isEmpty else { return .noLetters }
        if unfinished.contains(id) { return .unfinished }
        if existing.contains(id) { return .taken }
        if let launcher = launchers.first(where: { $0.id == id }) {
            return launcher.hasEnvironment ? .taken : .launcher(launcher.name)
        }
        return nil
    }

    /// Words an installer is named with that say nothing about the game.
    static let installerWords: Set<String> = [
        "setup", "install", "installer", "installshield", "autorun", "start",
    ]
    /// Words that end a name once one has started: platform, language and
    /// packaging tags. Leading, they are the name's own ("Windows 95 Games",
    /// "GOG Galaxy").
    static let tags: Set<String> = [
        "win32", "win64", "x86", "x64", "windows", "setup", "installer", "install",
        "portable", "english", "multi", "gog",
    ]
    /// An installer word run onto the name, as in "SteamSetup".
    static let gluedInstallerWords = ["Installer", "Install", "Setup"]
    /// Folders a file is downloaded or saved into, never the game's name.
    static let genericFolders: Set<String> = [
        "downloads", "download", "desktop", "documents", "games", "installers",
        "setup", "temp", "tmp", "volumes", "",
    ]

    /// A first guess at a game's name from the file chosen to install it, so
    /// the name can be confirmed rather than typed. A file called just setup
    /// or install says nothing, so its folder is used, unless that is only
    /// Downloads or the like: then nothing is suggested. Version numbers and
    /// platform tags after the name are dropped; a sequel's number is kept.
    /// A guess the runtime could not name a folder by is no guess.
    public static func suggestedName(forInstaller url: URL) -> String {
        var base = url.deletingPathExtension().lastPathComponent
        if base.lowercased().hasSuffix(".paf") { base = String(base.dropLast(4)) }
        let name = guess(from: base)
        if !name.isEmpty { return name }
        let folder = url.deletingLastPathComponent().lastPathComponent
        guard !genericFolders.contains(folder.lowercased()) else { return "" }
        return guess(from: folder)
    }

    private static func guess(from text: String) -> String {
        let words = tokens(of: text).drop { installerWords.contains($0.text.lowercased()) }
        let name = nameWords(Array(words))
        guard !identifier(for: name).isEmpty else { return "" }
        // All lower case is how a file is named, not how the game is.
        return name == name.lowercased()
            ? name.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }
                .joined(separator: " ")
            : name
    }

    /// Words split on spaces, underscores, hyphens and dots, remembering a
    /// hyphen so "Half-Life" stays one word. A dot between digits is a
    /// version's ("1.6.14"), so it does not split.
    private static func tokens(of text: String) -> [(text: String, hyphenated: Bool)] {
        var tokens: [(text: String, hyphenated: Bool)] = []
        var current = ""
        var hyphenated = false
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            let inNumber = character == "." && index > 0 && index + 1 < characters.count
                && characters[index - 1].isNumber && characters[index + 1].isNumber
            if " _-".contains(character) || (character == "." && !inNumber) {
                if !current.isEmpty { tokens.append((current, hyphenated)) }
                current = ""
                hyphenated = character == "-"
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { tokens.append((current, hyphenated)) }
        return tokens
    }

    /// The leading words that make up the name.
    private static func nameWords(_ tokens: [(text: String, hyphenated: Bool)]) -> String {
        var name = ""
        var previousIsWord = false
        for (index, token) in tokens.enumerated() {
            let lower = token.text.lowercased()
            let digits = lower.allSatisfy(\.isNumber)
            // "15.3", "2.6.5", "v2", "(66118)", a long build number.
            let version = lower.contains(".") && lower.first?.isNumber == true
                || (lower.first == "v" && lower.count > 1 && lower.dropFirst().allSatisfy {
                    $0.isNumber || $0 == "." })
                || (digits && lower.count > 4)
                || !(lower.first?.isLetter ?? false || lower.first?.isNumber ?? false)
            if version {
                if name.isEmpty { continue }
                break
            }
            // A number followed by another is a version ("1 0 5"); otherwise
            // it is the name's own, as in "Fallout 3" or "2048".
            let nextIsNumber = index + 1 < tokens.count
                && tokens[index + 1].text.allSatisfy(\.isNumber)
            if !name.isEmpty, tags.contains(lower) || (digits && nextIsNumber) { break }
            let glued = gluedInstallerWords.first {
                token.text.hasSuffix($0) && token.text.count > $0.count
            }
            let isWord = !digits
            if !name.isEmpty {
                name += token.hyphenated && isWord && previousIsWord ? "-" : " "
            }
            name += glued.map { String(token.text.dropLast($0.count)) } ?? token.text
            if glued != nil { break }
            previousIsWord = isWord
        }
        return name
    }

    /// `new-env` reports cloning progress before printing the id on its final
    /// line. Only accept a line already in canonical form.
    public static func createdIdentifier(from output: String) -> String? {
        output.components(separatedBy: .newlines).reversed().compactMap { line in
            let candidate = line.trimmingCharacters(in: .whitespaces)
            guard !candidate.isEmpty, identifier(for: candidate) == candidate else {
                return nil
            }
            return candidate
        }.first
    }
}
