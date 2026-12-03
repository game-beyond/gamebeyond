import Foundation
import GameBeyondSystem

/// A part of the prefix an engine update changes: copied before anything
/// changes, put back whole on the way back.
struct PrefixPart {
    let name: String
    let kind: FileKind
    let inDriveC: Bool

    func folder(_ folders: EnvironmentFolders) -> Folder { inDriveC ? folders.driveC : folders.prefix }

    /// the hives, the renderer receipt, Wine's own record of its last prefix
    /// update, and the Windows folder, whose DLLs the update rewrites
    static let all = [
        PrefixPart(name: "system.reg", kind: .regular, inDriveC: false),
        PrefixPart(name: "user.reg", kind: .regular, inDriveC: false),
        PrefixPart(name: "userdef.reg", kind: .regular, inDriveC: false),
        PrefixPart(name: RendererReceipt.fileName, kind: .regular, inDriveC: false),
        PrefixPart(name: ".update-timestamp", kind: .regular, inDriveC: false),
        // winetricks records the extras it put into the Windows folder here
        PrefixPart(name: "winetricks.log", kind: .regular, inDriveC: false),
        PrefixPart(name: "windows", kind: .directory, inDriveC: true),
    ]
}

/// The preparing step: checks, then copies of everything the update will
/// change and a copy of the new engine, all inside the update folder. The
/// environment itself is not touched, so a crash here is undone by deleting
/// that folder.
enum EngineSnapshot {
    /// kept free beyond what the update is expected to write
    static let marginBytes: Int64 = 200 << 20

    static func prepare(_ folders: EnvironmentFolders, source: String, label: String) throws {
        let (sourceParent, sourceName) = try openSource(source)
        try check(folders, sourceParent: sourceParent, sourceName: sourceName, label: label)
        try checkSpace(folders, sourceParent: sourceParent, sourceName: sourceName)

        do {
            try folders.support.makeFolder(EnvironmentFolders.update, mode: 0o700)
        } catch let error as RuntimeError {
            throw RuntimeError("\(error.message); nothing was changed", code: 1)
        }
        folders.support.flush()
        TestHooks.crash(at: "preparing")
        guard let update = try folders.updateFolder() else { throw RuntimeError("the update folder went away", code: 2) }
        let identity = try EngineRecord.make(in: update)
        let copies = try EnvironmentFolders.subfolder(UpdateEntry.prefix, in: update)
        for part in PrefixPart.all {
            let folder = part.folder(folders)
            if folder.status(part.name).exists {
                try TreeCopy.copy(part.name, in: folder, to: copies, as: part.name)
                guard TreeCensus.of(part.name, in: copies) == TreeCensus.of(part.name, in: folder) else {
                    throw RuntimeError("the copy of \(folder.path)/\(part.name) is incomplete", code: 2)
                }
                try copies.setTag(part.name, identity.tag)
            } else {
                try copies.makeMarker(part.name + UpdateEntry.absentSuffix)
            }
        }
        try ProfileLinks.record(folders, into: update)
        // made now, while there is space: going back then only renames
        _ = try EnvironmentFolders.subfolder(UpdateEntry.discard, in: update)
        // the engine kept to go back to carries the mark from the start
        try folders.support.setTag(EnvironmentFolders.engine, identity.tag)
        copies.flush()
        TestHooks.crash(at: "snapshot")

        try TreeCopy.copy(sourceName, in: sourceParent, to: update, as: UpdateEntry.newEnginePartial)
        guard let copied = update.folder(UpdateEntry.newEnginePartial),
              TreeCensus.of(UpdateEntry.newEnginePartial, in: update) == TreeCensus.of(sourceName, in: sourceParent),
              let sourceEngine = sourceParent.folder(sourceName),
              copied.read("MANIFEST.json") == sourceEngine.read("MANIFEST.json") else {
            throw RuntimeError("the copy of the new engine is incomplete", code: 2)
        }
        try update.rename(UpdateEntry.newEnginePartial, to: update, UpdateEntry.newEngine)
        update.flush()
        TestHooks.crash(at: "new-engine")
    }

    private static func openSource(_ source: String) throws -> (Folder, String) {
        let real = FilePaths.real(source) ?? source
        guard let parent = Folder.open(FilePaths.parent(real)), parent.status(FilePaths.name(real)).kind == .directory else {
            throw RuntimeError("no engine at \(source)", code: 1)
        }
        return (parent, FilePaths.name(real))
    }

    /// refusals, before anything is written
    private static func check(_ folders: EnvironmentFolders, sourceParent: Folder, sourceName: String, label: String) throws {
        guard let active = folders.support.folder(EnvironmentFolders.engine) else {
            throw RuntimeError("\(label) has no Windows engine to update", code: 1)
        }
        guard let incoming = sourceParent.folder(sourceName), let newManifest = incoming.read("MANIFEST.json", limit: 1 << 20),
              EngineUpdateState.engineName(incoming) != nil else {
            throw RuntimeError("\(sourceParent.path)/\(sourceName) is not a Windows engine", code: 1)
        }
        let oldManifest = active.read("MANIFEST.json", limit: 1 << 20)
        guard newManifest != oldManifest else { throw RuntimeError("\(label) already uses this Windows engine", code: 1) }
        guard unixSide(newManifest) == unixSide(oldManifest) else {
            throw RuntimeError("the new Windows engine is of a different kind than \(label)'s, so it cannot be updated in place", code: 1)
        }
        guard folders.driveC.status("windows").kind == .directory else {
            throw RuntimeError("\(folders.driveC.path)/windows is not a folder; \(label) cannot be updated", code: 1)
        }
        for part in PrefixPart.all {
            let kind = part.folder(folders).status(part.name).kind
            guard kind == .missing || kind == part.kind else {
                throw RuntimeError("\(part.folder(folders).path)/\(part.name) is a link or not what Wine made, so no copy of it could be kept; \(label) was not updated", code: 1)
            }
        }
        if folders.prefix.status(RendererReceipt.fileName).exists {
            guard let data = folders.prefix.read(RendererReceipt.fileName), RendererReceipt.decode(data) != nil else {
                throw RuntimeError("\(label)'s graphics choice cannot be read; choose its Graphics setting again, then update", code: 1)
            }
        }
    }

    private static func unixSide(_ manifest: Data?) -> String? {
        guard let manifest, let object = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any] else { return nil }
        return (object["target"] as? [String: Any])?["unix_side"] as? String
    }

    /// the Windows folder is rewritten by Wine's update whether copied or
    /// cloned; the engine costs nothing only as a clone on the same APFS disk
    private static func checkSpace(_ folders: EnvironmentFolders, sourceParent: Folder, sourceName: String) throws {
        var needed = marginBytes
        for part in PrefixPart.all { needed += TreeCensus.of(part.name, in: part.folder(folders)).bytes }
        let clones = folders.support.fileSystem == "apfs" && folders.support.device == sourceParent.device
        if !clones { needed += TreeCensus.of(sourceName, in: sourceParent).bytes }
        let available = Int64(clamping: folders.support.availableBytes ?? 0)
        guard TestHooks.ignoresSpace || available >= needed else {
            throw RuntimeError("not enough space: the update needs \(megabytes(needed)) MB free on that disk, and \(megabytes(available)) MB are", code: 1)
        }
    }

    static func megabytes(_ bytes: Int64) -> Int64 { (bytes + (1 << 20) - 1) >> 20 }
}
