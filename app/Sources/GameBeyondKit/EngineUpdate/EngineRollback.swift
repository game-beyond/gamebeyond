import Foundation
import GameBeyondSystem

/// Going back, and dropping the update folder. Every step checks first
/// whether it is still needed, so running it again after a crash at any
/// point carries on where it stopped. Only renames and deletes: no space is
/// needed, so a full disk cannot block it.
enum EngineRollback {
    /// From switching: the profile as it was first, while the marker still
    /// says Wine's update may have changed it; then `rolling-back`. From
    /// ready, the profile is the player's own since. Then each part: the
    /// current one into the discard folder, the copy into its place.
    static func run(_ folders: EnvironmentFolders, update: Folder, from phase: EngineUpdatePhase) throws {
        try checkCopies(update, phase: phase)
        if phase == .switching {
            try ProfileLinks.restore(folders, from: update)
            TestHooks.crash(at: "links-restored")
        }
        if phase != .rollingBack {
            try update.rename(phase.rawValue, to: update, EngineUpdatePhase.rollingBack.rawValue)
            update.flush()
        }
        TestHooks.crash(at: "rolling-back")
        try restore(EnvironmentFolders.engine, kind: .directory, in: folders.support,
                    from: update, UpdateEntry.previousEngine, update: update)
        TestHooks.crash(at: "engine-restored")
        guard let copies = update.folder(UpdateEntry.prefix) else {
            throw RuntimeError("cannot open \(update.path)/\(UpdateEntry.prefix); nothing more was changed", code: 2)
        }
        for part in PrefixPart.all {
            try restore(part.name, kind: part.kind, in: part.folder(folders), from: copies, part.name, update: update)
            TestHooks.crash(at: "restored-" + part.name)
        }
        // the renderer tool's temporary receipt, if its removal was cut short:
        // the receipt just put back is the record now
        for name in folders.prefix.names() where folders.prefix.status(name).kind == .regular
            && RendererSweep.temporaryName(name, inRoot: true, dllNames: []) != nil {
            folders.prefix.remove(name)
        }
        try drop(folders)
        TestHooks.crash(at: "rolled-back")
    }

    /// every copy is what was made, before anything is moved on its strength:
    /// past preparing the copies' folder and the discard folder are always
    /// there, and until going back has begun every part has its copy or its
    /// absent marker
    private static func checkCopies(_ update: Folder, phase: EngineUpdatePhase) throws {
        for name in [UpdateEntry.prefix, UpdateEntry.discard] where update.status(name).kind != .directory {
            throw EngineUpdateUnreadable("\(update.path)/\(name) is missing or not a folder")
        }
        guard let folder = update.folder(UpdateEntry.prefix) else {
            throw RuntimeError("cannot open \(update.path)/\(UpdateEntry.prefix); nothing was changed", code: 2)
        }
        let copies = [(update, UpdateEntry.previousEngine, FileKind.directory)] + PrefixPart.all.map { (folder, $0.name, $0.kind) }
        for (holder, name, kind) in copies {
            let found = holder.status(name).kind, absent = holder.status(name + UpdateEntry.absentSuffix).kind
            guard found == .missing || found == kind else { throw EngineUpdateUnreadable("\(holder.path)/\(name) is not what was copied there") }
            guard absent == .missing || absent == .regular else {
                throw EngineUpdateUnreadable("\(holder.path)/\(name)\(UpdateEntry.absentSuffix) is not a plain file")
            }
            if phase != .rollingBack, holder === folder, found == .missing, absent == .missing {
                throw EngineUpdateUnreadable("\(holder.path) has no copy of \(name)")
            }
        }
    }

    /// one part back from its copy; a copy recorded as absent means the part
    /// was not there before, so the current one goes
    private static func restore(_ name: String, kind: FileKind, in folder: Folder,
                                from copies: Folder, _ copy: String, update: Folder) throws {
        let absent = copy + UpdateEntry.absentSuffix
        switch copies.status(copy).kind {
        case kind:
            try setAside(name, in: folder, update: update)
            try copies.rename(copy, to: folder, name)
            folder.flush()
        case .missing:
            switch copies.status(absent).kind {
            case .missing: return
            case .regular:
                try setAside(name, in: folder, update: update)
                guard copies.remove(absent) else { throw RuntimeError.system("cannot remove \(copies.path)/\(absent)") }
                copies.flush()
            default: throw EngineUpdateUnreadable("\(copies.path)/\(absent) is not a plain file")
            }
        default:
            throw EngineUpdateUnreadable("\(copies.path)/\(copy) is not what was copied there")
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
