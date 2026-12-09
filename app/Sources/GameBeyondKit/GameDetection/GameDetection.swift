import Foundation

/// What a game's own files say about it, read rather than looked up. An empty
/// `direct3d` is unknown: a packed program, or one loading Direct3D itself.
public struct GameDetection: Encodable, Equatable, Sendable {
    /// Direct3D versions its main program imports, such as [9] or [11, 12].
    public var direct3d: [Int] = []
    /// The main program or a program beside it, such as its launcher, is .NET.
    public var dotnet = false
    /// The main program, relative to the game's folder.
    public var program: String?
    /// What Steam's installscript.vdf runs before the first start.
    public var redistributables: [String] = []

    public init() {}

    /// Direct3D versions named by one program's imports.
    public static func direct3d(imports: [String]) -> [Int] {
        let versions: [String: Int] = [
            "d3d8.dll": 8, "d3d9.dll": 9, "d3d10.dll": 10, "d3d10_1.dll": 10,
            "d3d10core.dll": 10, "d3d11.dll": 11, "d3d12.dll": 12,
        ]
        return Array(Set(imports.compactMap { versions[$0] })).sorted()
    }

    /// `path` is a game's folder, or the one program a game of your own starts.
    public static func detect(path: String) -> GameDetection {
        let path = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        var detection = GameDetection()
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { return detection }
        let folder = isFolder.boolValue ? path : (path as NSString).deletingLastPathComponent
        let programs = GamePrograms.find(in: folder, depth: isFolder.boolValue ? GamePrograms.maximumDepth : 1)
        guard let main = isFolder.boolValue ? GamePrograms.largest(programs) : path,
              let executable = PortableExecutable(path: main) else { return detection }
        detection.program = String(main.dropFirst(folder.count + 1))
        let mainFolder = (main as NSString).deletingLastPathComponent
        detection.direct3d = direct3d(imports: executable.imports)
        if detection.direct3d.isEmpty {
            detection.direct3d = Array(Set(GamePrograms.libraries(beside: main).flatMap {
                direct3d(imports: PortableExecutable(path: $0)?.imports ?? [])
            })).sorted()
        }
        // a launcher sits beside the game or at the top of its folder
        let neighbours = programs.filter {
            let parent = ($0 as NSString).deletingLastPathComponent
            return parent == folder || parent == mainFolder
        }
        detection.dotnet = executable.isDotNet
            || neighbours.contains { PortableExecutable(path: $0)?.isDotNet == true }
        if isFolder.boolValue {
            detection.redistributables = InstallScript.redistributables(
                in: folder + "/installscript.vdf")
        }
        return detection
    }
}

/// The programs of a game's folder, leaving out what only installs or
/// reports on it.
enum GamePrograms {
    static let maximumDepth = 7
    static let skippedFolders: Set<String> = [
        "_commonredist", "commonredist", "redist", "redists", "redistributable",
        "redistributables", "directx", "vcredist", "dotnetfx", "__installer", "installer", "installers",
    ]
    static let skippedWords = ["crash", "unins", "redist", "setup", "install", "anticheat", "battleye"]
    /// Implementations of Direct3D, such as a renderer placed beside the
    /// game: they name another version than the game draws with.
    static let implementations = ["d3d8", "d3d9", "d3d10", "d3d11", "d3d12", "dxgi", "d3dx", "d3dcompiler"]

    /// fts, not FileManager's enumerator: a large game's folder is walked on
    /// every library read, and fts is some thirty times faster.
    static func find(in folder: String, depth: Int) -> [String] {
        var programs: [String] = []
        let root = strdup(folder)
        defer { free(root) }
        var roots: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let walk = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return [] }
        defer { fts_close(walk) }
        while let entry = fts_read(walk) {
            let level = Int(entry.pointee.fts_level)
            guard level > 0 else { continue }
            let path = String(cString: entry.pointee.fts_path)
            let name = (path as NSString).lastPathComponent.lowercased()
            switch Int32(entry.pointee.fts_info) {
            case FTS_D:
                if level >= depth || skippedFolders.contains(name) { fts_set(walk, entry, FTS_SKIP) }
            case FTS_F:
                if name.hasSuffix(".exe"), !skippedWords.contains(where: name.contains) {
                    programs.append(path)
                }
            default: break
            }
        }
        return programs.sorted()
    }

    /// The main program: the largest, which the game's own usually is.
    static func largest(_ programs: [String]) -> String? {
        let sizes = programs.map { path in
            ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0, path)
        }
        return sizes.max { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 > $1.1 }?.1
    }

    static func libraries(beside program: String) -> [String] {
        let folder = (program as NSString).deletingLastPathComponent
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.filter { name in
            let lower = name.lowercased()
            return lower.hasSuffix(".dll") && !implementations.contains(where: lower.hasPrefix)
        }.sorted().map { folder + "/" + $0 }
    }
}
