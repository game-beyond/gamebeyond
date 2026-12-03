import Foundation
import GameBeyondSystem

/// How far an engine update got, read from names on disk and nothing else.
/// The update folder alone means preparing: nothing of the environment has
/// changed yet. Then one empty marker names the step: `switching` once the
/// environment is being changed, `ready` once it is done and the previous
/// engine is kept to go back to, `rolling-back` while it is being put back.
/// Markers are created flushed and moved from one name to the next by a
/// rename, so there is no content to come back empty or half written. Anything
/// else, such as a marker that is a link or two markers at once, is
/// unreadable: nothing is deleted or renamed on its strength.
public enum EngineUpdatePhase: String, Sendable {
    case none, preparing, switching, ready
    case rollingBack = "rolling-back"

    static let markers: [EngineUpdatePhase] = [.switching, .ready, .rollingBack]

    /// an update cut short, which the next command finishes or undoes
    public var isInterrupted: Bool { self == .preparing || self == .switching || self == .rollingBack }
}

/// What the update folder holds, by name.
enum UpdateEntry {
    /// the engine before the update: the way back
    static let previousEngine = "engine"
    static let newEngine = "new-engine"
    static let newEnginePartial = "new-engine.partial"
    /// copies of the prefix's parts the update changes
    static let prefix = "prefix"
    /// which profile folders were not shared, and whether Z: was there
    static let profile = "profile"
    static let rootDrive = "root-drive"
    /// where a part replaced while going back waits to be deleted
    static let discard = "discard"
    /// beside a part's copy: the part was not there before the update
    static let absentSuffix = ".absent"
}

public struct EngineUpdateState {
    public let phase: EngineUpdatePhase
    /// the kept engine's name, once there is a way back
    public let previousEngine: String?
    /// when the update was prepared, from the name of its prepared-<seconds>-<id>
    /// file; nil when that name is missing or malformed
    public var updatedAt: Int? = nil
    /// for a finished update: why going back is not possible, when its copies
    /// cannot be confirmed; the game itself is fine on the engine it has
    public var goBackProblem: String? = nil

    /// reads the phase; throws EngineUpdateUnreadable when the record cannot be trusted
    public static func read(_ folders: EnvironmentFolders) throws -> EngineUpdateState {
        guard let update = try folders.updateFolder() else { return EngineUpdateState(phase: .none, previousEngine: nil) }
        var found: [EngineUpdatePhase] = []
        for phase in EngineUpdatePhase.markers {
            switch update.status(phase.rawValue).kind {
            case .missing: continue
            case .regular: found.append(phase)
            default: throw EngineUpdateUnreadable("\(update.path)/\(phase.rawValue) is not a plain file")
            }
        }
        guard found.count <= 1 else {
            throw EngineUpdateUnreadable("\(update.path) records more than one step: \(found.map(\.rawValue).joined(separator: ", "))")
        }
        let phase = found.first ?? .preparing
        let kept = update.status(UpdateEntry.previousEngine)
        if phase == .preparing, kept.exists {
            throw EngineUpdateUnreadable("\(update.path) keeps an engine but records no step")
        }
        // a finished update always lets the game run and Keep drop it: a record
        // that cannot be confirmed only costs going back
        var goBackProblem: String?
        if phase == .ready {
            do { _ = try EngineRecord.verify(folders, update: update) } catch { goBackProblem = "\(error)" }
        } else if phase != .preparing {
            _ = try EngineRecord.verify(folders, update: update)
        }
        let name = kept.kind == .directory ? update.folder(UpdateEntry.previousEngine).flatMap(Self.engineName) : nil
        return EngineUpdateState(phase: phase, previousEngine: name, updatedAt: EngineRecord.identity(in: update)?.seconds,
                                 goBackProblem: goBackProblem)
    }

    /// the name an engine's MANIFEST.json gives, when it is one plain name
    static func engineName(_ engine: Folder) -> String? {
        guard let data = engine.read("MANIFEST.json", limit: 1 << 20),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = manifest["name"] as? String,
              !name.isEmpty, name.utf8.count <= 128, !name.contains("/"), name.first != "." else { return nil }
        return name
    }

    /// `{"phase", "previousEngine", "problem", "updatedAt", "goBackProblem", "canForget"}` for status --json
    public static func json(_ folders: EnvironmentFolders) -> Data {
        var object: [String: Any] = ["phase": "none", "previousEngine": "", "problem": "", "updatedAt": 0,
                                     "goBackProblem": "", "canForget": false]
        do {
            let state = try read(folders)
            object["phase"] = state.phase.rawValue
            object["previousEngine"] = state.previousEngine ?? ""
            object["updatedAt"] = state.updatedAt ?? 0
            object["goBackProblem"] = state.goBackProblem.map(EngineUpdate.goBackImpossible) ?? ""
        } catch {
            object["phase"] = "unreadable"
            object["problem"] = error is EngineUpdateUnreadable ? EngineUpdate(folders).helpText("\(error)") : "\(error)"
            object["canForget"] = error is EngineUpdateUnreadable && EngineUpdate(folders).activeEngineName != nil
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return data + Data("\n".utf8)
    }
}
