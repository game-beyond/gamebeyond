import GameBeyondKit
import GameBeyondSystem
import TestHarness

/// The decision table, one row per backup branch.
func testPlan(_ t: inout Harness) {
    print("renderer plan")
    let path = "drive_c/windows/system32/d3d9.dll"
    let payload = PayloadFile(source: "/engine/d3d9.dll", sha256: String(repeating: "a", count: 64))
    let ours = String(repeating: "b", count: 64)
    func addition(_ api: String = "d3d9") -> NewEntry {
        NewEntry(entry: ReceiptEntry(renderer: "dxvk", api: api, bits: [64], kind: "payload", files: [
            ReceiptFile(bits: 64, path: path, dll: "d3d9.dll", sha256: payload.sha256, displaced: false)
        ]), payloads: [path: payload])
    }
    func recorded(displaced: Bool) -> RendererReceipt {
        RendererReceipt(entries: [ReceiptEntry(renderer: "dxvk", api: "d3d9", bits: [64], kind: "payload", files: [
            ReceiptFile(bits: 64, path: path, dll: "d3d9.dll", sha256: ours, displaced: displaced)
        ])])
    }
    func step(_ receipt: RendererReceipt, drop: Set<String> = [], additions: [NewEntry], _ state: PathState,
              known: Set<String> = [ours]) -> PathStep? {
        let change = try? RendererPlan.make(receipt: receipt, drop: drop, additions: additions,
                                            states: [path: state], knownHashes: known, dllNames: ["d3d9"])
        return change?.steps.first
    }
    let originalThere = PathState(current: .regular, currentHash: "c" + String(repeating: "0", count: 63))
    let backupThere = PathState(current: .regular, currentHash: ours, backup: .regular, backupSize: 10)

    var install = step(RendererReceipt(), additions: [addition()], originalThere)
    t.expect(install?.backup == .create && install?.holdCurrent == false, "a file not ours is the original: backed up")
    install = step(RendererReceipt(), additions: [addition()], PathState(current: .missing))
    t.expect(install?.backup == BackupStep.none && install?.holdCurrent == false, "nothing there: no backup")
    install = step(RendererReceipt(), additions: [addition()],
                   PathState(current: .regular, currentHash: ours, backup: .regular, backupSize: 0))
    t.expect(install?.backup == BackupStep.none && install?.dropBackup == true && install?.holdCurrent == true,
             "an empty backup is never an original: dropped, our file held")
    install = step(recorded(displaced: true), additions: [addition()], backupThere)
    t.expect(install?.backup == .keep && install?.holdCurrent == true, "a trusted usable backup is kept")
    install = step(RendererReceipt(), additions: [addition()], backupThere)
    t.expect(install?.backup == .keep, "our file over a usable backup keeps it")
    install = step(recorded(displaced: false),
                   additions: [addition()], PathState(current: .regular, currentHash: ours), known: [])
    t.expect(install?.backup == BackupStep.none && install?.holdCurrent == true, "a hash the receipt recorded counts as ours")

    var removal = step(recorded(displaced: true), drop: ["d3d9"], additions: [], backupThere)
    t.expect(removal?.backup == .restore && removal?.holdCurrent == true, "remove restores a usable backup")
    removal = step(recorded(displaced: false), drop: ["d3d9"], additions: [], PathState(current: .regular, currentHash: ours))
    t.expect(removal?.backup == BackupStep.none && removal?.holdCurrent == true, "remove deletes a payload with no original")
    removal = step(recorded(displaced: true), drop: ["d3d9"], additions: [], PathState(current: .regular, currentHash: ours))
    t.expect(removal?.holdCurrent == false, "a displaced original whose backup is gone keeps the file there")

    for kind in [FileKind.other, .directory, .symlink] {
        let refused = try? RendererPlan.make(receipt: RendererReceipt(), drop: [], additions: [addition()],
                                             states: [path: PathState(current: kind)], knownHashes: [], dllNames: ["d3d9"])
        t.expect(refused == nil, "a \(kind) at a DLL path is refused, not backed up")
        let backupRefused = try? RendererPlan.make(receipt: RendererReceipt(), drop: [], additions: [addition()],
                                                   states: [path: PathState(current: .missing, backup: kind)], knownHashes: [], dllNames: ["d3d9"])
        t.expect(backupRefused == nil, "a \(kind) at a backup path is refused")
    }

    let change = try? RendererPlan.make(
        receipt: RendererReceipt(entries: [ReceiptEntry(renderer: "dxvk", api: "d3d9", bits: [64], kind: "payload", files: [])]),
        drop: [], additions: [addition("d3d11"), addition("d3d10")], states: [path: originalThere], knownHashes: [], dllNames: ["d3d9"])
    t.expectEqual(change?.receipt.entries.map(\.api) ?? [], ["d3d10", "d3d11", "d3d9"], "entries sorted by api")
    t.expectEqual(change?.receipt.entries.first?.files.first?.displaced, true, "a backed-up path is recorded displaced")
    t.expectEqual(change?.steps.count, 1, "a path shared by two entries is touched once")
}
