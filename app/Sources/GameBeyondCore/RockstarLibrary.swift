import Foundation

/// Games installed through the Rockstar launcher.
///
/// The launcher records each title in the Windows registry with its install
/// folder, beside its own entry and Social Club's. Wine keeps that registry as
/// text, so the titles can be read without starting anything.
public enum RockstarLibrary {
    static let section = "[Software\\\\Wow6432Node\\\\Rockstar Games\\\\"
    /// Recorded the same way as games, but not games.
    static let nonGames: Set<String> = ["Launcher", "Rockstar Games Social Club"]

    /// (name, Windows install folder) for each title in a registry file's text.
    public static func titles(inRegistry text: String) -> [(name: String, folder: String)] {
        var titles: [(String, String)] = []
        var current: String?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("[") {
                current = nil
                guard line.hasPrefix(section), let end = line.firstIndex(of: "]") else { continue }
                let name = String(line[line.index(line.startIndex, offsetBy: section.count)..<end])
                if !name.contains("\\"), !nonGames.contains(name) { current = name }
            } else if let name = current, line.hasPrefix("\"InstallFolder\"=\"") {
                let value = line.dropFirst("\"InstallFolder\"=\"".count)
                    .prefix { $0 != "\"" }
                    .replacingOccurrences(of: "\\\\", with: "\\")
                if !value.isEmpty { titles.append((name, value)) }
                current = nil
            }
        }
        return titles
    }

    /// Titles whose folder still exists: the launcher leaves the record behind
    /// when a game is removed by hand.
    public static func games(
        wrapper: String,
        environment: String,
        fileManager: FileManager = .default
    ) -> [SteamGame] {
        let registry = wrapper + "/Contents/SharedSupport/prefix/system.reg"
        guard let text = cached(registry, fileManager: fileManager) else { return [] }
        return titles(inRegistry: text).compactMap { title in
            guard let path = unixPath(forWindows: title.folder, wrapper: wrapper),
                  fileManager.fileExists(atPath: path) else { return nil }
            return SteamGame(appID: "", name: title.name, installDirectory: "",
                             sizeOnDisk: 0, environment: environment,
                             titleFolder: title.folder)
        }
    }

    /// Where a Windows path is on this Mac. C: is the environment's own
    /// drive; any other letter is whatever the prefix maps it to, and nil
    /// when it maps nothing, rather than guessing it is on C:.
    public static func unixPath(forWindows path: String, wrapper: String) -> String? {
        guard path.count > 3, let letter = path.first, letter.isLetter,
              path.dropFirst().hasPrefix(":\\") else { return nil }
        let relative = path.dropFirst(3).replacingOccurrences(of: "\\", with: "/")
        let drive = letter.lowercased() == "c"
            ? wrapper + "/Contents/drive_c"
            : wrapper + "/Contents/SharedSupport/prefix/dosdevices/" + letter.lowercased() + ":"
        return drive + "/" + relative
    }

    /// Only the Rockstar keys and the uninstall records matter, so the rest
    /// of the file is dropped, but every other key still leaves a bare "["
    /// behind: without it, a later key's InstallFolder was read as the last
    /// Rockstar title's.
    public static func relevantLines(of text: String) -> String {
        var kept: [Substring] = []
        for line in text.split(separator: "\n") {
            if line.hasPrefix("[") {
                if line.hasPrefix(section) || line.contains(uninstallKey) { kept.append(line) }
                else if kept.last != "[" { kept.append("[") }
            } else if keptValues.contains(where: { line.hasPrefix("\"" + $0 + "\"=") }) {
                kept.append(line)
            }
        }
        return kept.joined(separator: "\n")
    }

    static let uninstallKey = "\\\\Uninstall\\\\"
    static let keptValues = ["InstallFolder", "DisplayIcon", "InstallLocation"]

    /// The program each title starts, by its folder (`folderKey`), from the
    /// uninstall records: their DisplayIcon is the game's own executable,
    /// and InstallLocation ties the record to the title's folder.
    public static func programs(inRegistry text: String) -> [String: String] {
        var programs: [String: String] = [:]
        var icon: String?
        var location: String?
        func close() {
            if let icon, let location, programs[folderKey(location)] == nil {
                programs[folderKey(location)] = icon
            }
            icon = nil
            location = nil
        }
        var inRecord = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("[") {
                close()
                inRecord = line.contains(uninstallKey)
            } else if inRecord, let value = value(named: "DisplayIcon", in: line) {
                icon = program(inIcon: value)
            } else if inRecord, let value = value(named: "InstallLocation", in: line) {
                location = value.isEmpty ? nil : value
            }
        }
        close()
        return programs
    }

    /// A folder as compared: Windows ignores case and a trailing backslash.
    public static func folderKey(_ folder: String) -> String {
        var key = folder.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")).lowercased()
        while key.hasSuffix("\\") { key.removeLast() }
        return key
    }

    /// A value as Wine writes it, `"Name"="text"` or `"Name"=str(2):"text"`,
    /// with its escapes undone.
    static func value(named name: String, in line: Substring) -> String? {
        var rest = Substring(line)
        guard rest.hasPrefix("\"" + name + "\"=") else { return nil }
        rest = rest.dropFirst(name.count + 3)
        if rest.hasPrefix("str(2):") { rest = rest.dropFirst("str(2):".count) }
        guard rest.hasPrefix("\"") else { return nil }
        var text = ""
        var escaped = false
        for character in rest.dropFirst() {
            if escaped {
                text.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\"" {
                return text
            } else {
                text.append(character)
            }
        }
        return nil
    }

    /// The executable in a DisplayIcon: `"C:\…\RDR2.exe"`, maybe quoted,
    /// maybe with an icon index (`,0`) after it; nil when it is no program.
    static func program(inIcon icon: String) -> String? {
        var path = icon.trimmingCharacters(in: .whitespaces)
        if path.hasPrefix("\"") {
            path = String(path.dropFirst().prefix { $0 != "\"" })
        } else if let comma = path.lastIndex(of: ","),
                  path[path.index(after: comma)...].allSatisfy({ $0.isNumber || $0 == "-" }) {
            path = String(path[..<comma])
        }
        return path.lowercased().hasSuffix(".exe") ? path : nil
    }

    /// The program a title starts, as a Windows path: its uninstall record's,
    /// else the largest executable directly inside its folder.
    public static func program(
        forTitle folder: String, wrapper: String, fileManager: FileManager = .default
    ) -> String? {
        let registry = wrapper + "/Contents/SharedSupport/prefix/system.reg"
        if let text = cached(registry, fileManager: fileManager),
           let program = programs(inRegistry: text)[folderKey(folder)] {
            return program
        }
        guard let path = unixPath(forWindows: folder, wrapper: wrapper) else { return nil }
        let folderURL = URL(fileURLWithPath: path)
        let largest = ((try? fileManager.contentsOfDirectory(
            at: folderURL, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
            .filter { $0.pathExtension.lowercased() == "exe" }
            .max { ($0.fileSize ?? 0) < ($1.fileSize ?? 0) }
        return largest.map {
            (folder.hasSuffix("\\") ? folder : folder + "\\") + $0.lastPathComponent
        }
    }

    /// When the registry last changed, so a title's program is looked for
    /// again only then.
    public static func registryModified(wrapper: String, fileManager: FileManager = .default) -> Date? {
        (try? fileManager.attributesOfItem(
            atPath: wrapper + "/Contents/SharedSupport/prefix/system.reg"))?[.modificationDate] as? Date
    }

    /// The registry is megabytes and the library is read every few seconds, so
    /// the text is re-read only when the file changes.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var remembered: [String: (modified: Date, text: String)] = [:]

    private static func cached(_ path: String, fileManager: FileManager) -> String? {
        guard let modified = (try? fileManager.attributesOfItem(atPath: path))?[.modificationDate]
                as? Date else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let hit = remembered[path], hit.modified == modified { return hit.text }
        guard let data = fileManager.contents(atPath: path) else { return nil }
        let text = relevantLines(of: String(decoding: data, as: UTF8.self))
        remembered[path] = (modified, text)
        return text
    }
}

private extension URL {
    var fileSize: Int? { (try? resourceValues(forKeys: [.fileSizeKey]))?.fileSize }
}
