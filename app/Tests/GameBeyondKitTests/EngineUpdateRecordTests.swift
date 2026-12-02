import Darwin
import Foundation
import GameBeyondKit
import GameBeyondSystem
import TestHarness

/// The record read back as untrusted: anything it does not plainly say
/// changes nothing. The two losses found in review, as regression tests.
func testEngineUpdateRecords(_ t: inout Harness, fresh: () -> UpdateScratch) {
    print("engine update records")
    func code(_ body: () throws -> Void) -> String {
        do { try body(); return "ok" } catch let error as RuntimeError { return "\(error.code)" } catch is EngineUpdateUnreadable {
            return "unreadable"
        } catch { return "other" }
    }

    // review (a): cut short between the two engine renames, no engine is in place
    var game = fresh()
    var before = game.snapshot()
    try? game.tool().begin(engine: game.newEngine, label: "Game")
    try? game.tool().switchEngine()
    rename(game.support + "/" + EnvironmentFolders.engine, game.update + "/new-engine")
    t.expectEqual(FileStatus(game.support + "/" + EnvironmentFolders.engine).kind, .missing, "(a) no engine in place")
    t.expectEqual(game.phase(), "switching", "(a) the record says the environment is being changed")
    t.expectEqual(code { try game.tool().recover() }, "ok", "(a) the next command recovers")
    t.expectEqual(changes(game.snapshot(), from: before), "", "(a) and the game has its own engine and prefix back")

    // review (b): a record that cannot be trusted never deletes the way back
    let damages: [(String, (UpdateScratch) -> Void)] = [
        ("marker lost", { unlink($0.update + "/ready") }),
        ("marker a folder", { unlink($0.update + "/ready"); mkdir($0.update + "/ready", 0o755) }),
        ("marker a link", { unlink($0.update + "/ready"); symlink("/etc/hosts", $0.update + "/ready") }),
        ("two markers", { close(open($0.update + "/switching", O_CREAT | O_WRONLY, 0o600)) }),
        ("kept engine a link", {
            rename($0.update + "/engine", $0.scratch.root + "/moved-\(UUID().uuidString)")
            symlink($0.newEngine, $0.update + "/engine")
        }),
        ("copy of the Windows folder a link", {
            rename($0.update + "/prefix/windows", $0.scratch.root + "/moved-\(UUID().uuidString)")
            symlink("/", $0.update + "/prefix/windows")
        }),
        ("absent marker a folder", { unlink($0.update + "/prefix/.update-timestamp.absent"); mkdir($0.update + "/prefix/.update-timestamp.absent", 0o755) }),
    ]
    for (label, damage) in damages {
        game = fresh()
        try? game.runUpdate()
        damage(game)
        let damaged = game.snapshot()
        _ = try? game.tool().recover()
        t.expect(code { try game.tool().rollback() } != "ok", "(b) \(label): go back refuses")
        if label.hasPrefix("marker") || label == "two markers" {
            t.expectEqual(code { try game.tool().keep() }, "unreadable", "(b) \(label): so does keep")
        }
        t.expectEqual(changes(game.snapshot(), from: damaged), "", "(b) \(label): and nothing was changed")
    }
    game = fresh()
    try? game.runUpdate()
    rename(game.support + "/" + EnvironmentFolders.update, game.scratch.root + "/elsewhere-\(UUID().uuidString)")
    symlink(game.scratch.root, game.update)
    t.expectEqual(code { try game.tool().recover() }, "unreadable", "an update folder that is a link is refused")
    t.expectEqual(game.phase(), "unreadable", "and reported as unreadable")

    // refusals write nothing
    game = fresh()
    before = game.snapshot()
    t.expectEqual(code { try game.tool().begin(engine: game.support + "/" + EnvironmentFolders.engine, label: "Game") }, "1",
                  "an update to the engine it has is refused")
    let other = game.scratch.root + "/other-kind"
    UpdateScratch.makeEngine(game.scratch, at: other, name: "gamebeyond-engine-arm")
    game.scratch.write("{\"schema\":1,\"name\":\"gamebeyond-engine-arm\",\"target\":{\"unix_side\":\"arm64-unix\"}}\n", other + "/MANIFEST.json")
    t.expectEqual(code { try game.tool().begin(engine: other, label: "Game") }, "1", "an engine of another kind is refused")
    rename(game.prefix + "/user.reg", game.prefix + "/user.reg.real")
    symlink("user.reg.real", game.prefix + "/user.reg")
    t.expectEqual(code { try game.tool().begin(engine: game.newEngine, label: "Game") }, "1", "a hive that is a link is refused")
    unlink(game.prefix + "/user.reg")
    rename(game.prefix + "/user.reg.real", game.prefix + "/user.reg")
    t.expectEqual(changes(game.snapshot(), from: before), "", "and no refusal wrote anything")
    try? game.runUpdate()
    t.expectEqual(code { try game.tool().begin(engine: game.newEngine, label: "Game") }, "1",
                  "a second update while the way back is kept is refused")
    t.expectEqual(code { try game.tool().keep() }, "ok", "keep drops it")
    t.expectEqual(code { try game.tool().rollback() }, "1", "after which there is nothing to go back to")

    // a choice the new engine cannot serve falls back to the default
    game = fresh()
    game.scratch.write(Scratch.descriptor.replacingOccurrences(of: "\"id\": \"dxvk\"", with: "\"id\": \"gone\""),
                       game.newEngine + "/share/gamebeyond/renderers/renderers.json")
    let update = try? game.tool()
    try? update?.begin(engine: game.newEngine, label: "Game")
    try? update?.switchEngine()
    game.wineboot()
    t.expectEqual((try? update?.finish(label: "Game")) ?? [],
                  ["The graphics choice dxvk isn't in the new engine, so Game uses the default again."],
                  "a choice the new engine lacks is named")
    t.expectEqual(game.phase(), "ready", "and the update still finishes")
    testEngineUpdateReview(&t, fresh: fresh)
}

/// What the second review found: extras recorded beside the Windows folder,
/// records missing their copies or discard folder, leftovers of the renderer
/// tool and of the lock.
func testEngineUpdateReview(_ t: inout Harness, fresh: () -> UpdateScratch) {
    print("engine update review")
    func code(_ body: () throws -> Void) -> String {
        do { try body(); return "ok" } catch let error as RuntimeError { return "\(error.code)" } catch is EngineUpdateUnreadable {
            return "unreadable"
        } catch { return "other" }
    }
    // winetricks' record goes back with the Windows folder, or goes when there was none
    for had in [true, false] {
        let game = fresh()
        if !had { unlink(game.prefix + "/winetricks.log") }
        let before = game.snapshot()
        try? game.runUpdate()
        game.scratch.write("vcrun2005\ncorefonts\n", game.prefix + "/winetricks.log")
        t.expectEqual(code { try game.tool().rollback() }, "ok", "go back with winetricks.log \(had ? "there" : "absent") before")
        t.expectEqual(changes(game.snapshot(), from: before), "", "winetricks.log as before (\(had ? "kept" : "none"))")
    }

    // a record missing its copies, or with a discard that is a link, changes nothing
    let damages: [(String, (UpdateScratch) -> Void)] = [
        ("copies moved away", { rename($0.update + "/prefix", $0.scratch.root + "/away-\(UUID().uuidString)") }),
        ("discard a link", { rmdir($0.update + "/discard"); symlink("/", $0.update + "/discard") }),
        ("a part's copy missing", { unlink($0.update + "/prefix/user.reg") }),
    ]
    for (label, damage) in damages {
        for switching in [true, false] {
            let game = fresh()
            if switching {
                try? game.tool().begin(engine: game.newEngine, label: "Game")
                try? game.tool().switchEngine()
            } else {
                try? game.runUpdate()
            }
            damage(game)
            let damaged = game.snapshot()
            let outcome = code { _ = try game.tool().recover(); try game.tool().rollback() }
            t.expectEqual(outcome, "unreadable", "\(label) (\(switching ? "switching" : "ready")): refused as untrusted")
            t.expectEqual(changes(game.snapshot(), from: damaged), "", "\(label) (\(switching ? "switching" : "ready")): nothing changed")
            t.expectEqual(game.phase(), switching ? "switching" : "ready", "\(label): the record still says where it was")
        }
    }

    // the renderer tool's temporary receipt from a removal cut short goes
    let game = fresh()
    let before = game.snapshot()
    try? game.tool().begin(engine: game.newEngine, label: "Game")
    try? game.tool().switchEngine()
    game.scratch.write("{}", game.prefix + "/.gbe-stage.4242..gamebeyond-renderer.json")
    t.expectEqual(code { _ = try game.tool().recover() }, "ok", "recovery after a cut-short renderer removal")
    t.expectEqual(changes(game.snapshot(), from: before), "", "leaves no temporary receipt behind")
    t.expect(!FileStatus(game.support + "/" + EnvironmentFolders.lock).exists, "and no update lock once the record is gone")
    try? game.runUpdate()
    t.expect(FileStatus(game.support + "/" + EnvironmentFolders.lock).exists, "the lock stays while there is a way back")
    try? game.tool().keep()
    t.expect(!FileStatus(game.support + "/" + EnvironmentFolders.lock).exists, "and goes with it")
}
