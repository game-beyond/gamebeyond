import Darwin
import Foundation

/// What a game's own files say about it, read rather than looked up. Advice,
/// never a lock: an empty `direct3d` is unknown, which is also the answer
/// whenever the files disagree.
public struct GameDetection: Codable, Equatable, Sendable {
    /// Direct3D versions its main program imports, such as [9] or [10, 11];
    /// empty when unknown, when it also imports Vulkan, or when it names
    /// versions no one graphics layer serves together (9 and 11, 11 and 12).
    public var direct3d: [Int] = []
    /// The main program, or the launcher beside it, is .NET.
    public var dotnet = false
    /// The main program's path, what a cached answer is checked against.
    public var program: String?

    public init(direct3d: [Int] = [], dotnet: Bool = false, program: String? = nil) {
        self.direct3d = direct3d
        self.dotnet = dotnet
        self.program = program
    }

    /// The Direct3D versions a set of imports says, when it says one thing.
    public static func direct3d(imports: Set<String>) -> [Int] {
        let versions: [String: Int] = [
            "d3d8.dll": 8, "d3d9.dll": 9, "d3d10.dll": 10, "d3d10_1.dll": 10,
            "d3d10core.dll": 10, "d3d11.dll": 11, "d3d12.dll": 12,
        ]
        guard !imports.contains("vulkan-1.dll") else { return [] }
        let found = Array(Set(imports.compactMap { versions[$0] })).sorted()
        // 9 and older, 10 and 11, and 12 are each served by other layers
        let families = Set(found.map { $0 <= 9 ? 0 : $0 <= 11 ? 1 : 2 })
        return families.count == 1 ? found : []
    }

    /// `path` is a game's folder, or the one program a game of your own starts.
    public static func detect(path: String) -> GameDetection {
        let path = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else { return GameDetection() }
        let folder = isFolder.boolValue ? path : (path as NSString).deletingLastPathComponent
        let programs = GamePrograms.find(in: folder, depth: isFolder.boolValue ? GamePrograms.maximumDepth : 1)
        guard let main = isFolder.boolValue ? GamePrograms.largest(programs) : path else { return GameDetection() }
        var detection = GameDetection(program: main)
        guard let executable = PortableExecutable(path: main) else { return detection }
        var imports = Set(executable.imports)
        if direct3d(imports: imports).isEmpty, !imports.contains("vulkan-1.dll") {
            imports = Set(GamePrograms.libraries(beside: main).flatMap {
                PortableExecutable(path: $0)?.imports ?? []
            })
        }
        detection.direct3d = direct3d(imports: imports)
        // what Steam starts may be a launcher beside the game or at its top
        let mainFolder = (main as NSString).deletingLastPathComponent
        let launchers = programs.filter {
            let parent = ($0 as NSString).deletingLastPathComponent
            return (parent == folder || parent == mainFolder)
                && ($0 as NSString).lastPathComponent.lowercased().contains("launcher")
        }
        detection.dotnet = executable.isDotNet
            || launchers.contains { PortableExecutable(path: $0)?.isDotNet == true }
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
    static let skippedWords = ["unins", "redist", "setup", "install", "anticheat", "battleye", "crashsender"]
    static let skippedPrefixes = ["crashreport", "crashhandler", "unitycrashhandler"]
    /// Implementations of Direct3D, such as a renderer placed beside the
    /// game: they name another version than the game draws with.
    static let implementations = ["d3d8", "d3d9", "d3d10", "d3d11", "d3d12", "dxgi", "d3dx", "d3dcompiler"]

    static func skipped(_ name: String) -> Bool {
        skippedWords.contains(where: name.contains) || skippedPrefixes.contains(where: name.hasPrefix)
    }

    /// fts, not FileManager's enumerator: a large game's folder is walked on
    /// a library read, and fts is some thirty times faster.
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
                if name.hasSuffix(".exe"), !skipped(name) { programs.append(path) }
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
