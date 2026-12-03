import Darwin
import Foundation
import GameBeyondKit
import GameBeyondSystem
import TestHarness

/// What the second review found: a way back lost after a copy went missing,
/// a damaged record shown as something to finish, Go Back refusals worded as
/// failures, the update's date after a move, a lock left behind.
func testEngineUpdateTrust(_ t: inout Harness, fresh: () -> UpdateScratch) {
    print("engine update trust")

    // the kept engine deleted after the swap: never "put back" on the new engine
    var game = fresh()
    try? game.tool().begin(engine: game.newEngine, label: "Game")
    try? game.tool().switchEngine()
    _ = Folder.open(game.update)?.removeTree("engine")
    var damaged = game.snapshot()
    t.expectEqual(game.phase(), "unreadable", "a switched record without the kept engine reads as untrusted")
    t.expectEqual(code { _ = try game.tool().recover() }, "unreadable", "and recovery refuses it")
    t.expectEqual(changes(game.snapshot(), from: damaged), "", "changing nothing")

    // a copy deleted while going back: told apart from one already put back
    game = fresh()
    try? game.runUpdate()
    rename(game.update + "/ready", game.update + "/rolling-back")
    unlink(game.update + "/prefix/user.reg")
    damaged = game.snapshot()
    t.expectEqual(game.phase(), "unreadable", "going back with a copy gone and not in place reads as untrusted")
    t.expectEqual(code { _ = try game.tool().recover() }, "unreadable", "recovery refuses it")
    t.expectEqual(code { try game.tool().keep() }, "unreadable", "so does Keep, rather than dropping it")
    t.expectEqual(changes(game.snapshot(), from: damaged), "", "changing nothing")

    // damage the status shows, so nothing offers to finish it
    for (label, damage) in [
        ("discard a file", { (game: UpdateScratch) in rmdir(game.update + "/discard"); game.scratch.write("x", game.update + "/discard") }),
        ("discard a FIFO", { rmdir($0.update + "/discard"); mkfifo($0.update + "/discard", 0o644) }),
        ("copies gone", { rename($0.update + "/prefix", $0.scratch.root + "/gone-\(UUID().uuidString)") }),
        ("its name gone", { game in
            for name in (try? FileManager.default.contentsOfDirectory(atPath: game.update)) ?? [] where name.hasPrefix("prepared-") {
                unlink(game.update + "/" + name)
            }
        }),
    ] as [(String, (UpdateScratch) -> Void)] {
        game = fresh()
        try? game.tool().begin(engine: game.newEngine, label: "Game")
        try? game.tool().switchEngine()
        damage(game)
        t.expectEqual(game.phase(), "unreadable", "\(label): the status says the record cannot be trusted")
        t.expect(statusText(game).contains("ls -laR"), "\(label): and what to send for help")
    }

    // Go Back refused, with nothing changed: the lock held, a read-only record
    game = fresh()
    try? game.runUpdate()
    let updated = game.snapshot()
    if let support = Folder.open(game.support),
       let held = try? FileLock.acquire(EnvironmentFolders.lock, in: support, timeout: 1, busy: "busy") {
        t.expectEqual(code { try game.tool().rollback() }, "1", "Go Back while the update lock is held is a refusal")
        held.release()
    }
    chmod(game.update, 0o555)
    t.expectEqual(code { try game.tool().rollback() }, "1", "Go Back where the record cannot be written is a refusal")
    chmod(game.update, 0o700)
    t.expectEqual(changes(game.snapshot(), from: updated), "", "and neither changed anything")
    t.expectEqual(game.phase(), "ready", "the way back is still there")

    // the date comes from the record's name, so a copy to another place keeps it
    let made = try? game.tool().state().updatedAt
    let moved = game.scratch.root + "/moved-\(UUID().uuidString).app"
    let ditto = Process()
    ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    ditto.arguments = [game.environment, moved]
    try? ditto.run()
    ditto.waitUntilExit()
    t.expect(made != nil, "an update has a date")
    t.expectEqual(try? EngineUpdate(environment: moved).state().updatedAt, made, "a copied game keeps its update's date")
    t.expectEqual(code { try EngineUpdate(environment: moved).rollback() }, "ok", "and can go back there")
    for name in (try? FileManager.default.contentsOfDirectory(atPath: game.update)) ?? [] where name.hasPrefix("prepared-") {
        rename(game.update + "/" + name, game.update + "/prepared-soon")
    }
    t.expectEqual(code { try game.tool().rollback() }, "1", "with a malformed name, going back is refused")
    t.expect(statusText(game).contains("\"updatedAt\":0"),
             "and shows no date rather than a wrong one")

    // a lock left by a crash once the record went is removed by the next command
    game = fresh()
    close(open(game.support + "/" + EnvironmentFolders.lock, O_CREAT | O_WRONLY, 0o644))
    t.expectEqual(code { _ = try game.tool().recover() }, "ok", "recovery with only a lock left")
    t.expect(!FileStatus(game.support + "/" + EnvironmentFolders.lock).exists, "removes it")
}

private func statusText(_ game: UpdateScratch) -> String {
    (try? game.tool()).map { String(decoding: $0.statusJSON(), as: UTF8.self) } ?? ""
}
