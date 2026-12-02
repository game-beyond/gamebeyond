import Darwin
import GameBeyondSystem

/// Applies a RendererChange all or nothing. Everything checkable is checked
/// first; every new file is copied beside its target under a temporary name,
/// verified against the engine's hash and flushed; then only renames, each
/// never over an existing file, and last the new receipt over the old one:
/// that rename is the commit point. A failure or a signal before it renames
/// everything back. A run killed outright is repaired by the next run's sweep.
struct RendererTransaction {
    private struct StepFailure: Error { let message: String }

    let layout: PrefixLayout
    private let processID = getpid()
    private var undo: [(from: String, to: String)] = []
    private var staged: [String] = []
    private var holds: [String] = []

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
        for held in transaction.holds where unlink(held) != 0 {
            warn("could not delete \(held)")
        }
    }

    private init(layout: PrefixLayout) {
        self.layout = layout
    }

    /// folders writable, really inside the prefix, with room for the copies
    private func preflight(_ change: RendererChange) throws {
        let bytes = change.steps.compactMap(\.payload).reduce(Int64(0)) { $0 + FileStatus($1.source).size }
        var folders: [String] = []
        for folder in change.steps.map({ FilePaths.parent(layout.path($0.path)) }) + [layout.root]
        where !folders.contains(folder) {
            folders.append(folder)
        }
        for folder in folders {
            let shown = layout.relative(folder)
            guard FileStatus(folder).kind == .directory, FilePaths.canWrite(folder) else {
                throw RuntimeError("cannot write to \(shown); nothing was changed", code: 2)
            }
            guard let real = FilePaths.real(folder), real == layout.root || real.hasPrefix(layout.root + "/") else {
                throw RuntimeError("refusing: \(shown) leads outside the prefix", code: 2)
            }
            guard TestHooks.ignoresSpace || (FilePaths.availableBytes(folder) ?? 0) >= UInt64(bytes) + (1 << 20) else {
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
        let receipt = layout.path(RendererReceipt.fileName)
        let stagedReceipt = temporary("stage", receipt)
        do {
            try StagedFile.write(change.receipt.encoded(), to: stagedReceipt, mode: 0o644 & ~currentUmask())
        } catch {
            throw StepFailure(message: "could not write the receipt")
        }
        staged.append(stagedReceipt)

        for step in change.steps {
            let file = layout.path(step.path), backup = file + RendererPlan.backupSuffix
            if step.dropBackup { try hold(backup, "could not move \(backup) aside") }
            if step.holdCurrent { try hold(file, "could not move \(file) aside") }
            switch step.backup {
            case .create: try move(file, backup, "could not back up \(file)")
            case .restore: try move(backup, file, "could not restore \(file)")
            case .none, .keep: break
            }
            if let copy = stagedFor[step.path] { try move(copy, file, "could not install \(file)") }
        }
        try Cancellation.check()
        do {
            try Rename.replacing(stagedReceipt, receipt)
        } catch {
            throw StepFailure(message: "could not replace the receipt")
        }
        undo = []
        staged = []
        for folder in Set(change.steps.map { FilePaths.parent(layout.path($0.path)) } + [layout.root]) {
            Rename.syncDirectory(folder)
        }
    }

    /// a verified copy beside the target, with the mode of the file it replaces
    private mutating func stage(_ payload: PayloadFile, for relative: String) throws -> String {
        let file = layout.path(relative)
        let target = temporary("stage", file)
        let current = FileStatus(file)
        let mode = current.kind == .regular ? current.mode : FileStatus(payload.source).mode & 0o777 & ~currentUmask()
        let read: String
        do {
            read = try StagedFile.copy(from: payload.source, to: target, mode: mode)
        } catch {
            throw StepFailure(message: "could not copy \(relative)")
        }
        staged.append(target)
        guard read == payload.sha256 else {
            throw StepFailure(message: "\(payload.source) does not match the engine's SHA256SUMS; this engine copy is damaged")
        }
        guard SHA256File.hash(target) == payload.sha256 else {
            throw StepFailure(message: "could not copy \(relative)")
        }
        return target
    }

    /// moves a file aside; it is deleted once the change is committed
    private mutating func hold(_ file: String, _ message: String) throws {
        let held = temporary("hold", file)
        holds.append(held)
        try move(file, held, message)
    }

    private mutating func move(_ from: String, _ to: String, _ message: String) throws {
        try Cancellation.check()
        do {
            try Rename.exclusive(from, to)
        } catch {
            throw StepFailure(message: message)
        }
        undo.append((from, to))
    }

    /// renames everything back and deletes the copies; false if a rename failed
    private mutating func rollback() -> Bool {
        var undone = true
        for (from, to) in undo.reversed() where FileStatus(to).exists && !FileStatus(from).exists {
            do {
                try Rename.exclusive(to, from, counted: false)
            } catch {
                undone = false
            }
        }
        undo = []
        for path in staged { unlink(path) }
        staged = []
        return undone
    }

    private func temporary(_ kind: String, _ file: String) -> String {
        "\(FilePaths.parent(file))/.gbe-\(kind).\(processID).\(FilePaths.name(file))"
    }

    private func currentUmask() -> mode_t {
        let mask = umask(0)
        umask(mask)
        return mask
    }
}
