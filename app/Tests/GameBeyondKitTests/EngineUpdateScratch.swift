import Darwin
import Foundation
import GameBeyondKit
import GameBeyondSystem

/// An environment with an engine and a prefix, and a second engine to update
/// it to, under a scratch folder.
struct UpdateScratch {
    let scratch: Scratch
    let environment: String
    let newEngine: String

    var support: String { environment + "/Contents/SharedSupport" }
    var prefix: String { support + "/prefix" }
    var update: String { support + "/" + EnvironmentFolders.update }

    init(_ scratch: Scratch, name: String) {
        self.scratch = scratch
        environment = scratch.root + "/\(name).app"
        newEngine = scratch.root + "/\(name)-engines/gamebeyond-engine-two"
        Self.makeEngine(scratch, at: support + "/" + EnvironmentFolders.engine, name: "gamebeyond-engine-one")
        Self.makeEngine(scratch, at: newEngine, name: "gamebeyond-engine-two")
        let built = scratch.prefix("\(name)-prefix")
        try? FileManager.default.moveItem(atPath: built, toPath: prefix)
        scratch.write("user\n", prefix + "/user.reg")
        scratch.write("userdef\n", prefix + "/userdef.reg")
        scratch.write("vcrun2005\n", prefix + "/winetricks.log")
        let profile = prefix + "/drive_c/users/tester"
        try? FileManager.default.createDirectory(atPath: profile + "/Desktop", withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: prefix + "/dosdevices", withIntermediateDirectories: true)
        // a folder shared on purpose stays shared
        symlink(scratch.root, profile + "/Documents")
        symlink("../drive_c", prefix + "/dosdevices/c:")
    }

    static func makeEngine(_ scratch: Scratch, at path: String, name: String) {
        let built = scratch.engine("built-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(atPath: FilePaths.parent(path), withIntermediateDirectories: true)
        try? FileManager.default.moveItem(atPath: built, toPath: path)
        scratch.write("{\"schema\":1,\"name\":\"\(name)\"}\n", path + "/MANIFEST.json")
        scratch.write("#!/bin/sh\n", path + "/bin/wine")
    }

    func tool() throws -> EngineUpdate { try EngineUpdate(environment: environment) }

    /// what Wine's update does here: the new engine's files, the hives
    /// rewritten, the profile linked at the Mac's and Z: mapped
    func wineboot() {
        scratch.write("two\n", prefix + "/drive_c/windows/system32/engine.dll")
        scratch.write("rewritten\n", prefix + "/system.reg")
        scratch.write("two\n", prefix + "/.update-timestamp")
        rmdir(prefix + "/drive_c/users/tester/Desktop")
        symlink(scratch.root, prefix + "/drive_c/users/tester/Desktop")
        symlink("/", prefix + "/dosdevices/z:")
    }

    /// begin, switch, Wine's update, finish
    func runUpdate() throws {
        let update = try tool()
        try update.begin(engine: newEngine, label: "Game")
        try update.switchEngine()
        wineboot()
        _ = try update.finish(label: "Game")
    }

    func phase() -> String {
        (try? tool().state().phase.rawValue) ?? "unreadable"
    }

    /// every path under the environment with its kind and content, locks aside
    func snapshot() -> [String] {
        guard let folder = Folder.open(environment) else { return [] }
        var lines: [String] = []
        Self.walk(folder, "", &lines)
        return lines
    }

    private static func walk(_ folder: Folder, _ prefix: String, _ lines: inout [String]) {
        for name in folder.names() where !name.hasSuffix(".lock") {
            let path = prefix + name, status = folder.status(name)
            switch status.kind {
            case .regular: lines.append("\(path) file \(folder.hash(name) ?? "-")")
            case .symlink: lines.append("\(path) link \(folder.linkTarget(name) ?? "-")")
            case .directory:
                lines.append("\(path) folder")
                if let inner = folder.folder(name) { walk(inner, path + "/", &lines) }
            default: lines.append("\(path) \(status.kind)")
            }
        }
    }
}

/// what differs between two snapshots, as `- line` and `+ line`; empty when alike
func changes(_ now: [String], from then: [String]) -> String {
    let gone = Set(then).subtracting(now).sorted().map { "- " + $0 }
    let added = Set(now).subtracting(then).sorted().map { "+ " + $0 }
    return (gone + added).joined(separator: "\n")
}

/// "ok", a RuntimeError's code, or "unreadable" for a record that cannot be trusted
func code(_ body: () throws -> Void) -> String {
    do { try body(); return "ok" } catch let error as RuntimeError { return "\(error.code)" } catch is EngineUpdateUnreadable {
        return "unreadable"
    } catch { return "other" }
}
