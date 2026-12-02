import Darwin
import Foundation
import GameBeyondKit
import GameBeyondSystem
import TestHarness

/// A fault at every copy, rename and record write of an update, a Go Back
/// and a Keep, then the next command: the game is as it was before, or as
/// the finished update left it, and never anything in between.
func testEngineUpdate(_ t: inout Harness) {
    print("engine update")
    let scratch = Scratch()
    defer { scratch.remove() }
    var number = 0
    func fresh() -> UpdateScratch {
        number += 1
        let made = UpdateScratch(scratch, name: "game\(number)")
        try? RendererTool(engineRoot: made.support + "/" + EnvironmentFolders.engine, out: { _ in }, warn: { _ in })
            .install(api: "d3d9", renderer: "dxvk", prefix: made.prefix)
        return made
    }
    func gone(_ game: UpdateScratch) -> Bool {
        !FileStatus(game.update).exists && !FileStatus(game.support + "/" + EnvironmentFolders.removing).exists
    }

    // a finished update, then Go Back
    let game = fresh()
    let before = game.snapshot()
    t.expect((try? game.runUpdate()) != nil, "an update finishes")
    t.expectEqual(game.phase(), "ready", "and keeps the way back")
    t.expectEqual(try? game.tool().state().previousEngine, "gamebeyond-engine-one", "naming the engine kept")
    t.expectEqual(FileStatus(game.prefix + "/drive_c/users/tester/Desktop").kind, .directory,
                  "a folder that was not shared is not shared after Wine's update")
    t.expectEqual(FileStatus(game.prefix + "/drive_c/users/tester/Documents").kind, .symlink, "one that was stays shared")
    t.expectEqual(FileStatus(game.prefix + "/dosdevices/z:").kind, .missing, "nor is Z: mapped again")
    t.expect(FileStatus(game.prefix + "/drive_c/windows/syswow64/d3d9.dll.gbe-displaced").exists,
             "the graphics choice is installed again from the new engine")
    t.expect((try? game.tool().rollback()) != nil, "Go Back finishes")
    t.expectEqual(changes(game.snapshot(), from: before), "", "and the game is exactly as before the update")
    t.expect(gone(game), "with no update folder left")

    // the update, failing at each step, then the next command
    for kind in ["copy", "rename", "write"] {
        var step = 1
        while step < 120 {
            let game = fresh()
            let before = game.snapshot()
            TestHooks.configure(["GAMEBEYOND_TEST_FAIL_AT": "\(kind):\(step)"])
            let finished = (try? game.runUpdate()) != nil
            TestHooks.configure([:])
            if finished { break }
            // the next command can fail too; the one after it still recovers
            TestHooks.configure(["GAMEBEYOND_TEST_FAIL_AT": "rename:2"])
            _ = try? game.tool().recover()
            TestHooks.configure([:])
            t.expect((try? game.tool().recover()) != nil, "update, \(kind) \(step): the next command recovers")
            t.expectEqual(changes(game.snapshot(), from: before), "", "update, \(kind) \(step): the game is as it was")
            t.expect(gone(game), "update, \(kind) \(step): with no update folder left")
            step += 1
        }
        t.expect(step > 2, "update: faults were injected at \(step - 1) \(kind) steps")
    }

    // Go Back failing at each step, then the next command
    for kind in ["rename", "write"] {
        var step = 1
        while step < 60 {
            let game = fresh()
            let before = game.snapshot()
            try? game.runUpdate()
            TestHooks.configure(["GAMEBEYOND_TEST_FAIL_AT": "\(kind):\(step)"])
            let finished = (try? game.tool().rollback()) != nil
            TestHooks.configure([:])
            if !finished {
                t.expectEqual(game.snapshot() == before, false, "go back, \(kind) \(step): a failure leaves it unfinished")
                if game.phase() == "ready" { try? game.tool().rollback() } else { _ = try? game.tool().recover() }
            }
            t.expectEqual(changes(game.snapshot(), from: before), "", "go back, \(kind) \(step): the game is as before the update")
            t.expect(gone(game), "go back, \(kind) \(step): with no update folder left")
            if finished { break }
            step += 1
        }
        t.expect(kind == "write" || step > 3, "go back: faults were injected at \(step - 1) \(kind) steps")
    }

    // Keep failing, then the next command
    for kind in ["rename", "write"] {
        let game = fresh()
        try? game.runUpdate()
        let updated = game.snapshot().filter { !$0.hasPrefix("Contents/SharedSupport/.engine-update") }
        TestHooks.configure(["GAMEBEYOND_TEST_FAIL_AT": "\(kind):1"])
        let kept = (try? game.tool().keep()) != nil
        TestHooks.configure([:])
        if !kept { try? game.tool().keep() }
        t.expect(gone(game), "keep after a fault at \(kind) 1: the way back is dropped")
        t.expectEqual(changes(game.snapshot(), from: updated), "", "keep: the updated game is untouched")
    }
    testEngineUpdateRecords(&t, fresh: fresh)
}
