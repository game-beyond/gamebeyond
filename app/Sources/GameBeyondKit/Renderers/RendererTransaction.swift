import Darwin
import GameBeyondSystem

/// Applies a RendererChange all or nothing, entirely through the prefix's held
/// folders. Everything checkable is checked first; every new file is copied
/// beside its target under a temporary name, verified against the engine's
/// hash and flushed; then only renames, each never over an existing file, the
/// folders flushed, and last the new receipt over the old one: that rename is
/// the commit point. A failure or a signal before it renames everything back.
/// A run killed outright is repaired by the next run's sweep.
struct RendererTransaction {
    private struct StepFailure: Error { let message: String }
    private struct Move { let folder: Folder; let from: String; let to: String }

    let layout: PrefixLayout
    private let processID = getpid()
    private var undo: [Move] = []
    private var staged: [(folder: Folder, name: String)] = []
    private var holds: [(folder: Folder, name: String)] = []

    static func apply(_ change: RendererChange, layout: PrefixLayout, warn: (String) -> Void) throws {
        var transaction = RendererTransaction(layout: layout)
        try transaction.preflight(change)
        do {
            try transaction.commit(change)
        } catch {
            let undone = transaction.rollback()
            if let cancelled = error as? Cancelled {
                throw RuntimeError(undone ? "interrupted; the prefix is unchanged" : "interrupted; undoing the partial change failed",
                                   code: cancelled.exitCode)
            }
            let message = (error as? StepFailure)?.message ?? "\(error)"
            throw RuntimeError(message + (undone ? "; the prefix is unchanged" : "; undoing the partial change also failed, check the prefix"),
                               code: 2)
        }
        for held in transaction.holds where !held.folder.remove(held.name) {
            warn("could not delete \(held.folder.path)/\(held.name)")
        }
    }

    private init(layout: PrefixLayout) {
        self.layout = layout
    }

    /// the held folder and name of a step's path; plans only name system folders
    private func locate(_ path: String) throws -> (folder: Folder, name: String) {
        guard let located = layout.locate(path) else { throw RuntimeError("refusing: \(path) is outside the prefix's system folders", code: 2) }
        return located
    }

    /// every folder the change writes to, the root last
    private func folders(_ change: RendererChange) throws -> [Folder] {
        var folders: [Folder] = []
        for folder in try change.steps.map({ try locate($0.path).folder }) + [layout.rootFolder]
        where !folders.contains(where: { $0 === folder }) {
            folders.append(folder)
        }
        return folders
    }

    /// folders writable, with room for the copies
    private func preflight(_ change: RendererChange) throws {
        let bytes = change.steps.compactMap(\.payload).reduce(Int64(0)) { $0 + FileStatus($1.source).size }
        for folder in try folders(change) {
            let shown = folder === layout.rootFolder ? layout.root : String(folder.path.dropFirst(layout.root.count + 1))
            guard folder.isWritable else { throw RuntimeError("cannot write to \(shown); nothing was changed", code: 2) }
            guard TestHooks.ignoresSpace || (folder.availableBytes ?? 0) >= UInt64(bytes) + (1 << 20) else {
                throw RuntimeError("not enough free space in \(shown); nothing was changed", code: 2)
            }
        }
    }

    private mutating func commit(_ change: RendererChange) throws {
        var stagedFor: [String: String] = [:]
        for step in change.steps {
            guard let payload = step.payload else { continue }
            try Cancellation.check()
            stagedFor[step.path] = try stage(payload, for: step.path)
        }
        let receipt = RendererReceipt.fileName, stagedReceipt = temporary("stage", receipt)
        do {
            try StagedFile.write(change.receipt.encoded(), to: layout.rootFolder, stagedReceipt, mode: 0o644 & ~currentUmask())
        } catch {
            throw StepFailure(message: "could not write the receipt")
        }
        staged.append((layout.rootFolder, stagedReceipt))

        for step in change.steps {
            let (folder, file) = try locate(step.path)
            let backup = file + RendererPlan.backupSuffix, shown = layout.path(step.path)
            if step.dropBackup { try hold(folder, backup, "could not move \(shown + RendererPlan.backupSuffix) aside") }
            if step.holdCurrent { try hold(folder, file, "could not move \(shown) aside") }
            switch step.backup {
            case .create: try move(folder, file, backup, "could not back up \(shown)")
            case .restore: try move(folder, backup, file, "could not restore \(shown)")
            case .none, .keep: break
            }
            if let copy = stagedFor[step.path] { try move(folder, copy, file, "could not install \(shown)") }
        }
        // the renames reach the disk before the receipt that records them
        let touched = try folders(change)
        touched.forEach { $0.sync() }
        try Cancellation.check()
        do {
            try layout.rootFolder.rename(stagedReceipt, to: layout.rootFolder, receipt, replacing: true)
        } catch {
            throw StepFailure(message: "could not replace the receipt")
        }
        undo = []
        staged = []
        layout.rootFolder.sync()
    }

    /// a verified copy beside the target, with the mode of the file it replaces
    private mutating func stage(_ payload: PayloadFile, for path: String) throws -> String {
        let (folder, file) = try locate(path)
        let target = temporary("stage", file)
        let current = folder.status(file)
        let mode = current.kind == .regular ? current.mode : FileStatus(payload.source).mode & 0o777 & ~currentUmask()
        let read: String
        do {
            read = try StagedFile.copy(from: payload.source, to: folder, target, mode: mode)
        } catch {
            throw StepFailure(message: "could not copy \(path)")
        }
        staged.append((folder, target))
        guard read == payload.sha256 else {
            throw StepFailure(message: "\(payload.source) does not match the engine's SHA256SUMS; this engine copy is damaged")
        }
        guard folder.hash(target) == payload.sha256 else { throw StepFailure(message: "could not copy \(path)") }
        return target
    }

    /// moves a file aside; it is deleted once the change is committed
    private mutating func hold(_ folder: Folder, _ file: String, _ message: String) throws {
        let held = temporary("hold", file)
        holds.append((folder, held))
        try move(folder, file, held, message)
    }

    private mutating func move(_ folder: Folder, _ from: String, _ to: String, _ message: String) throws {
        try Cancellation.check()
        do {
            try folder.rename(from, to: folder, to)
        } catch {
            throw StepFailure(message: message)
        }
        undo.append(Move(folder: folder, from: from, to: to))
    }

    /// renames everything back and deletes the copies; false if a rename failed
    private mutating func rollback() -> Bool {
        var undone = true
        for move in undo.reversed() where move.folder.status(move.to).exists && !move.folder.status(move.from).exists {
            do {
                try move.folder.rename(move.to, to: move.folder, move.from, counted: false)
            } catch {
                undone = false
            }
        }
        undo = []
        for file in staged { file.folder.remove(file.name) }
        staged = []
        return undone
    }

    private func temporary(_ kind: String, _ file: String) -> String {
        ".gbe-\(kind).\(processID).\(file)"
    }

    private func currentUmask() -> mode_t {
        let mask = umask(0)
        umask(mask)
        return mask
    }
}
