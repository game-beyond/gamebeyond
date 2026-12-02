import Darwin
import Foundation
import GameBeyondKit
import GameBeyondSystem
import TestHarness

/// A failure injected at every copy and every rename leaves the prefix as it was.
func testTransaction(_ t: inout Harness) {
    print("renderer transaction")
    let scratch = Scratch()
    defer { scratch.remove() }
    let engine = scratch.engine()
    var lines: [String] = []
    func tool() -> RendererTool {
        lines = []
        return try! RendererTool(engineRoot: engine, out: { lines.append($0) }, warn: { _ in })
    }
    typealias Step = (RendererTool, String) throws -> Void
    let flows: [(label: String, kinds: [String], setup: Step, action: Step)] = [
        ("fresh install", ["copy", "rename"], { _, _ in },
         { try $0.install(api: "d3d10", renderer: "dxvk", prefix: $1) }),
        ("switch renderer", ["copy", "rename"], { try $0.install(api: "d3d11", renderer: "dxvk", prefix: $1) },
         { try $0.install(api: "d3d10", renderer: "dxmt", prefix: $1) }),
        ("remove all", ["rename"], {
            try $0.install(api: "d3d9", renderer: "dxvk", prefix: $1)
            try $0.install(api: "d3d11", renderer: "dxvk", prefix: $1)
        }, { try $0.remove(prefix: $1, api: nil) }),
    ]
    for flow in flows {
        for kind in flow.kinds {
            var step = 1
            while step < 80 {
                let prefix = scratch.prefix("\(flow.label)-\(kind)-\(step)")
                try? flow.setup(tool(), prefix)
                let before = Scratch.snapshot(prefix)
                TestHooks.configure(["GAMEBEYOND_TEST_FAIL_AT": "\(kind):\(step)"])
                let succeeded = (try? flow.action(tool(), prefix)) != nil
                TestHooks.configure([:])
                if succeeded { break }
                t.expectEqual(Scratch.snapshot(prefix), before,
                              "\(flow.label): a failure at \(kind) \(step) leaves the prefix as it was")
                step += 1
            }
            t.expect(step > 2, "\(flow.label): failures were injected at \(step - 1) \(kind) steps")
        }
    }

    let prefix = scratch.prefix("overrides")
    try? tool().install(api: "d3d9", renderer: "dxvk", prefix: prefix)
    try? tool().install(api: "d3d11", renderer: "dxmt", prefix: prefix)
    let overridesTool = tool()
    try? overridesTool.overrides(prefix: prefix)
    t.expectEqual(lines, ["WINEDLLOVERRIDES=d3d11,dxgi=n;d3d9=n"], "overrides joins every receipt entry's fragment once")

    let corrupt = scratch.engine("corrupt")
    scratch.write("tampered\n", corrupt + "/share/gamebeyond/renderers/dxvk/x86_64-windows/d3d9.dll")
    let corrupted = scratch.prefix("corrupted")
    var before = Scratch.snapshot(corrupted)
    t.expectEqual(refusal { try RendererTool(engineRoot: corrupt, out: { _ in }, warn: { _ in })
        .install(api: "d3d9", renderer: "dxvk", prefix: corrupted) }, 2, "a payload not matching SHA256SUMS is refused")
    t.expectEqual(Scratch.snapshot(corrupted), before, "and nothing changes")

    let piped = scratch.prefix("fifo")
    unlink(piped + "/drive_c/windows/system32/d3d9.dll")
    mkfifo(piped + "/drive_c/windows/system32/d3d9.dll", 0o644)
    before = Scratch.snapshot(piped)
    t.expectEqual(refusal { try tool().install(api: "d3d9", renderer: "dxvk", prefix: piped) }, 2,
                  "a FIFO at a payload DLL path is refused")
    t.expectEqual(Scratch.snapshot(piped), before, "before any change: it is not backed up as an original")
}

/// the exit code a refusal carries, 0 if there was none
private func refusal(_ body: () throws -> Void) -> Int32 {
    do {
        try body()
        return 0
    } catch let error as RuntimeError {
        return error.code
    } catch {
        return -1
    }
}
