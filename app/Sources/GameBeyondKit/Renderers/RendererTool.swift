import Darwin
import GameBeyondSystem

/// Installs and removes renderers in a Wine prefix from an engine's data.
/// install, remove and reset print indented notes, then a
/// `WINEDLLOVERRIDES=` line for the api asked for, then
/// `WINEDLLOVERRIDES_<api>=` for every api whose selection changed.
public struct RendererTool {
    public static let lockName = ".gamebeyond-renderer.lock"

    public let descriptor: RendererDescriptor
    let out: (String) -> Void
    let warn: (String) -> Void

    public init(engineRoot: String, out: @escaping (String) -> Void, warn: @escaping (String) -> Void) throws {
        descriptor = try RendererDescriptor.load(engineRoot: engineRoot)
        self.out = out
        self.warn = warn
    }

    public func install(api: String, renderer id: String, prefix: String) throws {
        guard rendererAPIs.contains(api) else { throw RuntimeError("unknown api: \(api)", code: 2) }
        guard let renderer = descriptor.renderer(id) else { throw RuntimeError("unknown renderer: \(id)", code: 2) }
        let layout = try PrefixLayout.open(prefix)
        let lock = try self.lock(layout)
        defer { lock.release() }
        let receipt = try prepare(layout)
        let hosted = layout.hostedBits
        guard !hosted.isEmpty else { throw RuntimeError("prefix has no system directory: \(layout.root)", code: 2) }
        let plan = try descriptor.planInstall(api: api, renderer: renderer, receipt: receipt, layout: layout)
        try apply(layout, receipt: receipt, drop: [], additions: plan.additions)
        for note in plan.notes { out("  " + note) }
        // a launcher does not know a title's bitness in advance, and the other
        // side's load fails outright rather than falling back
        for bits in hosted where !plan.installedBits.contains(bits) {
            let reason = descriptor.cell(id, api: api, bits: bits)?.reason ?? ""
            warn("\(id) is not available on \(bits)-bit here (\(reason)); a \(bits)-bit title in this prefix will fail to load \(api)")
        }
        try printOverrides(api: api, renderer: id, changed: plan.apis)
    }

    public func remove(prefix: String, api: String?) throws {
        let layout = try PrefixLayout.open(prefix)
        if let api, !rendererAPIs.contains(api) { throw RuntimeError("unknown api: \(api)", code: 2) }
        let lock = try self.lock(layout)
        defer { lock.release() }
        let receipt = try prepare(layout)
        let drop = descriptor.removalAPIs(api: api, receipt: receipt)
        if !drop.isEmpty {
            try apply(layout, receipt: receipt, drop: Set(drop), additions: [])
            for entry in receipt.entries where drop.contains(entry.api) {
                out("  \(entry.api): removed \(entry.renderer), restored builtin")
            }
        }
        try printOverrides(api: api ?? "d3d11", renderer: nil, changed: drop)
    }

    /// for a receipt that cannot be read: every renderer DLL gets its backup
    /// back or, if it is one of this engine's payloads, is deleted; then the
    /// receipt goes
    public func reset(prefix: String) throws {
        let layout = try PrefixLayout.open(prefix)
        let lock = try self.lock(layout)
        defer { lock.release() }
        RendererSweep.leftovers(layout)
        try RendererSweep.unrecorded(layout, receipt: RendererReceipt(), descriptor: descriptor, out: out)
        let receipt = layout.path(RendererReceipt.fileName)
        if FileStatus(receipt).exists {
            guard unlink(receipt) == 0 else { throw RuntimeError("could not remove the receipt", code: 2) }
            out("  removed the receipt")
        }
        try printOverrides(api: "d3d11", renderer: nil, changed: rendererAPIs)
    }

    /// one WINEDLLOVERRIDES= line and nothing else
    public func env(api: String, renderer: String?) throws {
        out("WINEDLLOVERRIDES=" + (try descriptor.fragment(api: api, renderer: renderer)))
    }

    /// one change at a time per prefix; signals are held from here on
    private func lock(_ layout: PrefixLayout) throws -> FileLock {
        Cancellation.holdSignals()
        return try FileLock.acquire(layout.path(Self.lockName), timeout: 60,
                                    busy: "another renderer change has held this prefix for a minute; try again")
    }

    /// the sweeps every change starts with, and the receipt they leave
    private func prepare(_ layout: PrefixLayout) throws -> RendererReceipt {
        RendererSweep.leftovers(layout)
        let receipt = try RendererReceipt.read(prefix: layout.root, engine: descriptor.engineRoot)
        if receipt.ignoredPaths > 0 {
            warn("ignoring \(receipt.ignoredPaths) receipt path(s) outside the prefix's system directories; those files are left as they are")
        }
        try RendererSweep.unrecorded(layout, receipt: receipt, descriptor: descriptor, out: out)
        try Cancellation.check()
        return receipt
    }

    private func apply(_ layout: PrefixLayout, receipt: RendererReceipt, drop: Set<String>, additions: [NewEntry]) throws {
        var states: [String: PathState] = [:]
        for path in RendererPlan.touchedPaths(receipt: receipt, drop: drop, additions: additions) {
            let file = layout.path(path)
            let current = FileStatus(file), backup = FileStatus(file + RendererPlan.backupSuffix)
            states[path] = PathState(current: current.kind,
                                     currentHash: current.kind == .regular ? SHA256File.hash(file) : nil,
                                     backup: backup.kind, backupSize: backup.size)
        }
        let change = try RendererPlan.make(receipt: receipt, drop: drop, additions: additions,
                                           states: states, knownHashes: descriptor.knownHashes())
        try RendererTransaction.apply(change, layout: layout, warn: warn)
    }

    private func printOverrides(api: String, renderer: String?, changed: [String]) throws {
        out("WINEDLLOVERRIDES=" + (try descriptor.fragment(api: api, renderer: renderer)))
        for other in changed {
            out("WINEDLLOVERRIDES_\(other)=" + (try descriptor.fragment(api: other, renderer: renderer)))
        }
    }
}
