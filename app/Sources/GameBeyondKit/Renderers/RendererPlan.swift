import GameBeyondSystem

/// What happens to the original a payload DLL displaces.
public enum BackupStep: Equatable, Sendable {
    case none     // there is no original to keep
    case create   // the file there now is the original: rename it to the backup
    case keep     // the backup already holds the original
    case restore  // rename the backup back over the DLL
}

/// One touched DLL path as it is on disk before the change.
public struct PathState: Equatable, Sendable {
    public var current: FileKind
    public var currentHash: String?
    public var backup: FileKind
    public var backupSize: Int64

    public init(current: FileKind, currentHash: String? = nil, backup: FileKind = .missing, backupSize: Int64 = 0) {
        self.current = current
        self.currentHash = currentHash
        self.backup = backup
        self.backupSize = backupSize
    }

    /// an empty backup is never an original
    var usableBackup: Bool { backup == .regular && backupSize > 0 }
}

/// The renames for one path, in commit order: the backup aside, the current
/// file aside, the backup step, then the payload in.
public struct PathStep: Equatable, Sendable {
    public let path: String
    public let backup: BackupStep
    public let holdCurrent: Bool
    public let dropBackup: Bool
    public let payload: PayloadFile?
}

/// A receipt entry about to be recorded, with the payload for each of its paths.
public struct NewEntry: Equatable, Sendable {
    public let entry: ReceiptEntry
    public let payloads: [String: PayloadFile]

    public init(entry: ReceiptEntry, payloads: [String: PayloadFile]) {
        self.entry = entry
        self.payloads = payloads
    }
}

public struct RendererChange: Equatable, Sendable {
    public let steps: [PathStep]
    public let receipt: RendererReceipt
}

/// The decision table of a change, a pure function of the receipt, the
/// request and the state of each path it touches. Writes nothing.
public enum RendererPlan {
    public static let backupSuffix = ".gbe-displaced"

    /// every path the change touches: the dropped entries' valid ones and the new ones
    public static func touchedPaths(receipt: RendererReceipt, drop: Set<String>, additions: [NewEntry],
                                    dllNames: Set<String>) -> [String] {
        let removed = removedEntries(receipt: receipt, drop: drop, additions: additions)
        let paths = removed.flatMap { $0.validFiles(dllNames) }.map(\.path) + additions.flatMap(\.entry.files).map(\.path)
        return Array(Set(paths)).sorted()
    }

    public static func make(
        receipt: RendererReceipt, drop: Set<String>, additions: [NewEntry],
        states: [String: PathState], knownHashes: Set<String>, dllNames: Set<String>
    ) throws -> RendererChange {
        let removed = removedEntries(receipt: receipt, drop: drop, additions: additions)
        let known = knownHashes.union(receipt.entries.flatMap(\.files).compactMap(\.sha256))
        let trusted = displacedPaths(receipt.entries, dllNames)
        let removedDisplaced = displacedPaths(removed, dllNames)
        var payloads: [String: PayloadFile] = [:]
        for addition in additions {
            payloads.merge(addition.payloads) { first, _ in first }
        }
        var steps: [PathStep] = []
        var displaced: [String: Bool] = [:]
        for path in touchedPaths(receipt: receipt, drop: drop, additions: additions, dllNames: dllNames) {
            let state = states[path] ?? PathState(current: .missing)
            for (kind, name) in [(state.current, path), (state.backup, path + backupSuffix)]
            where kind != .missing && kind != .regular {
                throw RuntimeError("refusing: \(name) is not a regular file; nothing was changed", code: 1)
            }
            let present = state.current != .missing
            var backup = BackupStep.none
            var holdCurrent = false
            var dropBackup = false
            if let payload = payloads[path] {
                let ours = state.currentHash.map(known.contains) ?? false
                if trusted.contains(path) && state.usableBackup {
                    backup = .keep
                } else if present && !ours {
                    backup = .create
                    dropBackup = state.backup != .missing
                } else if state.usableBackup {
                    backup = .keep
                } else {
                    dropBackup = state.backup != .missing
                }
                holdCurrent = backup != .create && present
                displaced[path] = backup != .none
                steps.append(PathStep(path: path, backup: backup, holdCurrent: holdCurrent,
                                      dropBackup: dropBackup, payload: payload))
            } else {
                if state.usableBackup {
                    backup = .restore
                    holdCurrent = present
                } else {
                    dropBackup = state.backup != .missing
                    holdCurrent = !removedDisplaced.contains(path) && present
                }
                steps.append(PathStep(path: path, backup: backup, holdCurrent: holdCurrent,
                                      dropBackup: dropBackup, payload: nil))
            }
        }
        let gone = drop.union(additions.map(\.entry.api))
        var entries = receipt.entries.filter { !gone.contains($0.api) }
        for addition in additions {
            var entry = addition.entry
            entry.files = entry.files.map { file in
                var file = file
                file.displaced = displaced[file.path] ?? false
                return file
            }
            entries.append(entry)
        }
        return RendererChange(steps: steps, receipt: RendererReceipt(entries: sortedEntries(entries)))
    }

    static func removedEntries(receipt: RendererReceipt, drop: Set<String>, additions: [NewEntry]) -> [ReceiptEntry] {
        let gone = drop.union(additions.map(\.entry.api))
        return receipt.entries.filter { gone.contains($0.api) }
    }

    static func displacedPaths(_ entries: [ReceiptEntry], _ dllNames: Set<String>) -> Set<String> {
        Set(entries.flatMap { $0.validFiles(dllNames) }.filter { $0.displaced == true }.map(\.path))
    }

    /// by api, then bits, keeping the order of equal ones
    static func sortedEntries(_ entries: [ReceiptEntry]) -> [ReceiptEntry] {
        entries.enumerated().sorted { left, right in
            if left.element.api != right.element.api { return left.element.api < right.element.api }
            let leftBits = left.element.bits ?? [], rightBits = right.element.bits ?? []
            if leftBits != rightBits { return leftBits.lexicographicallyPrecedes(rightBits) }
            return left.offset < right.offset
        }.map(\.element)
    }
}
