import Foundation
import GameBeyondSystem

/// One thing going back puts in place: the engine or a part of the prefix,
/// with where its copy is kept in the update folder.
struct RecordedPart {
    let place: Folder
    let name: String
    let holder: Folder
    let copy: String
    let kind: FileKind

    /// the engine first, then the prefix's parts
    static func all(_ folders: EnvironmentFolders, update: Folder, copies: Folder) -> [RecordedPart] {
        [RecordedPart(place: folders.support, name: EnvironmentFolders.engine, holder: update,
                      copy: UpdateEntry.previousEngine, kind: .directory)]
            + PrefixPart.all.map {
                RecordedPart(place: $0.folder(folders), name: $0.name, holder: copies, copy: $0.name, kind: $0.kind)
            }
    }

    /// only a part of the prefix can have been missing before; never the engine
    var isAbsent: Bool { copy != UpdateEntry.previousEngine && holder.status(copy + UpdateEntry.absentSuffix).kind == .regular }
}

/// The update's name and the marks that tell its copies apart. While
/// preparing, the update folder gets an empty file `prepared-<seconds>-<pid>`,
/// and every copy, and the engine to be kept, an extended attribute named
/// after it. Both travel with a move to another disk. A copy missing from the
/// update folder is then accepted only when the thing in its place carries
/// that mark, that is, when it was already put back; anything else is a
/// damaged record and changes nothing.
enum EngineRecord {
    static let prefix = "prepared-"

    struct Identity {
        let name: String
        let seconds: Int
        var tag: String { EngineRecord.markPrefix + name.dropFirst(EngineRecord.prefix.count) }
    }

    static func make(in update: Folder) throws -> Identity {
        let seconds = Int(Date().timeIntervalSince1970)
        let identity = Identity(name: "\(prefix)\(seconds)-\(getpid())", seconds: seconds)
        try update.makeMarker(identity.name)
        return identity
    }

    /// the one prepared-<seconds>-<pid> file, its digits checked; nil otherwise
    static func identity(in update: Folder) -> Identity? {
        let found = update.names().filter { $0.hasPrefix(prefix) }
        guard found.count == 1, let name = found.first, update.status(name).kind == .regular else { return nil }
        let fields = name.dropFirst(prefix.count).split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 2, fields.allSatisfy({ (1...12).contains($0.count) && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let seconds = Int(fields[0]), seconds > 0 else { return nil }
        return Identity(name: name, seconds: seconds)
    }

    /// past preparing: the update's name, the copies' and the discard folder,
    /// and every part either copied as made, recorded as absent, or back in place
    static func verify(_ folders: EnvironmentFolders, update: Folder) throws -> (Identity, [RecordedPart]) {
        for name in [UpdateEntry.prefix, UpdateEntry.discard] where update.status(name).kind != .directory {
            throw EngineUpdateUnreadable("\(update.path)/\(name) is missing or not a folder")
        }
        guard let identity = identity(in: update) else {
            throw EngineUpdateUnreadable("\(update.path) has no prepared-<time>-<id> file of its own")
        }
        guard let copies = update.folder(UpdateEntry.prefix) else {
            throw RuntimeError("cannot open \(update.path)/\(UpdateEntry.prefix); nothing was changed", code: 2)
        }
        let parts = RecordedPart.all(folders, update: update, copies: copies)
        for part in parts {
            let absent = part.holder.status(part.copy + UpdateEntry.absentSuffix).kind
            guard absent == .missing || absent == .regular else {
                throw EngineUpdateUnreadable("\(part.holder.path)/\(part.copy)\(UpdateEntry.absentSuffix) is not a plain file")
            }
            if absent == .regular {
                guard part.copy != UpdateEntry.previousEngine, !part.holder.status(part.copy).exists else {
                    throw EngineUpdateUnreadable("\(part.holder.path)/\(part.copy) is recorded both as copied and as absent")
                }
                continue
            }
            let copy = part.holder.status(part.copy).kind
            if copy != .missing {
                guard copy == part.kind else {
                    throw EngineUpdateUnreadable("\(part.holder.path)/\(part.copy) is not what was copied there")
                }
                guard part.holder.hasTag(part.copy, identity.tag) else {
                    throw EngineUpdateUnreadable("the copy \(part.holder.path)/\(part.copy) cannot be confirmed: its mark is missing")
                }
            } else if !(part.place.status(part.name).kind == part.kind && part.place.hasTag(part.name, identity.tag)) {
                throw EngineUpdateUnreadable("the copy of \(part.place.path)/\(part.name) is gone and it cannot be confirmed as put back")
            }
        }
        return (identity, parts)
    }

    /// after going back: every part is the copy that was made, or gone when
    /// it was not there before
    static func verifyRestored(_ parts: [RecordedPart], identity: Identity) throws {
        for part in parts {
            let back = part.isAbsent
                ? !part.place.status(part.name).exists
                : part.place.status(part.name).kind == part.kind && part.place.hasTag(part.name, identity.tag)
            guard back else { throw EngineUpdateUnreadable("\(part.place.path)/\(part.name) is not as it was before the update") }
        }
    }
}

extension EngineRecord {
    static let markPrefix = "io.gamebeyond.engine-update."

    /// with no record left: every mark an update put on the engine and the
    /// prefix's parts goes, whichever update made it
    static func clearMarks(_ folders: EnvironmentFolders) {
        folders.support.removeTags(EnvironmentFolders.engine, prefix: markPrefix)
        for part in PrefixPart.all { part.folder(folders).removeTags(part.name, prefix: markPrefix) }
    }
}
