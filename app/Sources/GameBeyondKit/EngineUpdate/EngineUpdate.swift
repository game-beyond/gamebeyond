import Foundation
import GameBeyondSystem

/// One environment's engine update, in steps the runtime calls in order with
/// Wine's own prefix update between `switchEngine` and `finish`. Each step
/// holds the environment's update lock and holds signals: none stops halfway.
/// A step that fails leaves the record as it is; `recover` then finishes or
/// undoes it, as it does after a crash.
public struct EngineUpdate {
    let folders: EnvironmentFolders

    public init(environment: String) throws {
        folders = try EnvironmentFolders.open(environment)
    }

    init(_ folders: EnvironmentFolders) {
        self.folders = folders
    }

    /// what to do about a record that cannot be trusted, and what to send
    public func helpText(_ problem: String) -> String {
        "the record of the last engine update cannot be trusted (\(problem)), so nothing was changed. "
            + "Leave the game's files as they are and ask for help, sending what this lists: "
            + "ls -laR \"\(folders.support.path)/\(EnvironmentFolders.update)\""
    }

    public func state() throws -> EngineUpdateState { try EngineUpdateState.read(folders) }

    public func statusJSON() -> Data { EngineUpdateState.json(folders) }

    /// copies everything the update changes, and the new engine, into the
    /// update folder; refused (code 1) with nothing written when it cannot go ahead
    public func begin(engine source: String, label: String) throws {
        try locked(refusing: true) {
            EngineRollback.sweep(folders)
            switch try state().phase {
            case .none: break
            case .ready:
                throw RuntimeError("\(label) still keeps its previous Windows engine; choose Keep or Go Back first", code: 1)
            default:
                throw RuntimeError("\(label)'s last engine update did not finish; that has to be finished first", code: 1)
            }
            try EngineSnapshot.prepare(folders, source: source, label: label)
        }
    }

    public func switchEngine() throws {
        try locked {
            guard try state().phase == .preparing, let update = try folders.updateFolder() else {
                throw RuntimeError("no prepared engine update to switch to", code: 2)
            }
            try EngineSwitch.start(folders, update: update)
        }
    }

    /// returns a line for each graphics choice the new engine cannot serve
    public func finish(label: String) throws -> [String] {
        try locked {
            guard try state().phase == .switching, let update = try folders.updateFolder() else {
                throw RuntimeError("no engine update to finish", code: 2)
            }
            return try EngineSwitch.finish(folders, update: update, label: label)
        }
    }

    /// Go Back: from a finished update, or one cut short
    public func rollback() throws {
        try locked(refusing: true) {
            let phase = try state().phase
            guard phase != .none, phase != .preparing, let update = try folders.updateFolder() else {
                throw RuntimeError("there is no earlier Windows engine to go back to", code: 1)
            }
            try EngineRollback.run(folders, update: update, from: phase)
        }
    }

    /// drops the way back once the player is happy
    public func keep() throws {
        try locked {
            guard try state().phase == .ready else {
                throw RuntimeError("there is no earlier Windows engine kept to drop", code: 1)
            }
            try EngineRollback.drop(folders)
        }
    }

    /// what the next command does after a crash or a failure: an update still
    /// preparing changed nothing and is dropped; one switching or going back
    /// is put back; a finished one is left as it is. Returns the phase found.
    @discardableResult
    public func recover() throws -> EngineUpdatePhase {
        try locked {
            EngineRollback.sweep(folders)
            let phase = try state().phase
            switch phase {
            case .none, .ready: break
            case .preparing: try EngineRollback.drop(folders)
            case .switching, .rollingBack:
                guard let update = try folders.updateFolder() else { break }
                try EngineRollback.run(folders, update: update, from: phase)
            }
            return phase
        }
    }

    /// `refusing`: a failure to take the lock is a refusal with nothing changed.
    /// The lock file goes with the update folder, while still held.
    private func locked<Result>(refusing: Bool = false, _ body: () throws -> Result) throws -> Result {
        Cancellation.holdSignals()
        let lock: FileLock
        do {
            lock = try FileLock.acquire(EnvironmentFolders.lock, in: folders.support, timeout: 1,
                                        busy: "another engine update holds \(folders.root)")
        } catch let error as RuntimeError where refusing {
            throw RuntimeError("\(error.message); nothing was changed", code: 1)
        }
        defer {
            if !folders.support.status(EnvironmentFolders.update).exists,
               !folders.support.status(EnvironmentFolders.removing).exists {
                folders.support.remove(EnvironmentFolders.lock)
            }
            lock.release()
        }
        return try body()
    }
}
