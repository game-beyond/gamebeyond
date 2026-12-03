import Foundation
import GameBeyondSystem

/// Going back, and dropping the update folder. The record is checked whole
/// before anything moves (EngineRecord.verify); every step then checks first
/// whether it is still needed, so running it again after a crash at any
/// point carries on where it stopped; and the update folder goes only once
/// every part is verified back in place. Only renames and deletes: no space
/// is needed, so a full disk cannot block it.
enum EngineRollback {
    /// From switching: the profile as it was first, while the marker still
    /// says Wine's update may have changed it; then `rolling-back`. From
    /// ready, the profile is the player's own since. Then each part: the
    /// current one into the discard folder, the copy into its place.
    static func run(_ folders: EnvironmentFolders, update: Folder, from phase: EngineUpdatePhase) throws {
        let (identity, parts) = try EngineRecord.verify(folders, update: update)
        if phase == .switching {
            try ProfileLinks.restore(folders, from: update)
            TestHooks.crash(at: "links-restored")
        }
        if phase != .rollingBack {
            do {
                try update.rename(phase.rawValue, to: update, EngineUpdatePhase.rollingBack.rawValue)
            } catch let error as RuntimeError where phase == .ready {
                throw RuntimeError("\(error.message); nothing was changed", code: 1)
            }
            update.flush()
        }
        TestHooks.crash(at: "rolling-back")
        for part in parts {
            try restore(part, update: update)
            TestHooks.crash(at: part.name == EnvironmentFolders.engine ? "engine-restored" : "restored-" + part.name)
        }
        // the renderer tool's temporary receipt, if its removal was cut short:
        // the receipt just put back is the record now
        for name in folders.prefix.names() where folders.prefix.status(name).kind == .regular
            && RendererSweep.temporaryName(name, inRoot: true, dllNames: []) != nil {
            folders.prefix.remove(name)
        }
        try EngineRecord.verifyRestored(parts, identity: identity)
        let marked = parts.filter { !$0.isAbsent }
        try drop(folders)
        for part in marked { part.place.removeTag(part.name, identity.tag) }
        TestHooks.crash(at: "rolled-back")
    }

    /// one part back: its copy into place, or, recorded as absent, the
    /// current one away; a copy already gone was verified to be in place
    private static func restore(_ part: RecordedPart, update: Folder) throws {
        if part.isAbsent {
            try setAside(part.name, in: part.place, update: update)
        } else if part.holder.status(part.copy).exists {
            try setAside(part.name, in: part.place, update: update)
            try part.holder.rename(part.copy, to: part.place, part.name)
            part.place.flush()
        }
    }

    /// the current part into the discard folder, under a name not taken
    private static func setAside(_ name: String, in folder: Folder, update: Folder) throws {
        guard folder.status(name).exists else { return }
        let discard = try EnvironmentFolders.subfolder(UpdateEntry.discard, in: update)
        var target = name, number = 1
        while discard.status(target).exists {
            number += 1
            target = "\(name)-\(number)"
        }
        try folder.rename(name, to: discard, target)
        discard.flush()
        folder.flush()
    }

    /// renames the update folder away, then deletes it; a delete cut short is
    /// finished by the next command
    static func drop(_ folders: EnvironmentFolders) throws {
        sweep(folders)
        guard !folders.support.status(EnvironmentFolders.removing).exists else {
            throw RuntimeError("cannot remove \(folders.support.path)/\(EnvironmentFolders.removing)", code: 2)
        }
        if folders.support.status(EnvironmentFolders.update).exists {
            try folders.support.rename(EnvironmentFolders.update, to: folders.support, EnvironmentFolders.removing)
            folders.support.flush()
        }
        TestHooks.crash(at: "update-folder-renamed")
        sweep(folders)
    }

    /// what a delete cut short left
    static func sweep(_ folders: EnvironmentFolders) {
        if folders.support.status(EnvironmentFolders.removing).exists {
            folders.support.removeTree(EnvironmentFolders.removing)
        }
    }
}
