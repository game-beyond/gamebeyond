import Darwin
import Foundation
import GameBeyondKit
import GameBeyondSystem
import TestHarness

/// The third review: lost marks cost only Go Back for a finished update,
/// leftover marks go with the record, and a record that cannot be trusted
/// can be dropped by an explicit choice to stay on the engine in place.
func testEngineUpdateMarks(_ t: inout Harness, fresh: () -> UpdateScratch) {
    print("engine update marks")
    func marks(_ path: String) -> [String] {
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: size)
        _ = listxattr(path, &buffer, size, XATTR_NOFOLLOW)
        return buffer.split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
            .filter { $0.hasPrefix("io.gamebeyond.engine-update.") }
    }
    func placesMarked(_ game: UpdateScratch) -> Int {
        ([game.support + "/" + EnvironmentFolders.engine, game.prefix + "/drive_c/windows"]
            + ["system.reg", "user.reg", "userdef.reg", "winetricks.log", RendererReceipt.fileName].map { game.prefix + "/" + $0 })
            .filter { !marks($0).isEmpty }.count
    }
    func copyWithoutAttributes(_ from: String, _ to: String) {
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["--noextattr", from, to]
        try? ditto.run()
        ditto.waitUntilExit()
    }

    // a finished update copied by a tool that drops attributes: it runs and keeps
    var game = fresh()
    try? game.runUpdate()
    let copied = game.scratch.root + "/plain-\(UUID().uuidString).app"
    copyWithoutAttributes(game.environment, copied)
    let plain = try? EngineUpdate(environment: copied)
    t.expectEqual((try? plain?.state())??.phase.rawValue, "ready", "a finished update copied without attributes is still finished")
    t.expect((try? plain?.state())??.goBackProblem?.contains("cannot be confirmed") == true,
             "only going back is lost, saying the copies cannot be confirmed")
    t.expectEqual(code { try plain?.rollback() }, "1", "Go Back is refused")
    let json = plain.map { String(decoding: $0.statusJSON(), as: UTF8.self) } ?? ""
    t.expect(json.contains("fine on its current engine") && json.contains("Keep removes"), "with the plain reason in status")
    t.expectEqual(code { try plain?.keep() }, "ok", "Keep still works")
    t.expect(!FileStatus(copied + "/Contents/SharedSupport/" + EnvironmentFolders.update).exists, "dropping the leftover copies")

    // marks go with the record: after Go Back, Keep, and a delete cut short
    game = fresh()
    try? game.runUpdate()
    try? game.tool().rollback()
    t.expectEqual(placesMarked(game), 0, "no mark is left after Go Back")
    game = fresh()
    try? game.runUpdate()
    try? game.tool().keep()
    t.expectEqual(placesMarked(game), 0, "nor after Keep")
    game = fresh()
    try? game.tool().begin(engine: game.newEngine, label: "Game")
    rename(game.update, game.support + "/" + EnvironmentFolders.removing)
    t.expect(placesMarked(game) > 0, "a delete cut short leaves marks")
    _ = try? game.tool().recover()
    t.expectEqual(placesMarked(game), 0, "which the next command removes")

    // an untrusted record: the way forward is an explicit choice to stay
    game = fresh()
    try? game.tool().begin(engine: game.newEngine, label: "Game")
    try? game.tool().switchEngine()
    for path in [game.update + "/engine", game.update + "/prefix/windows"] { removexattr(path, marks(path).first ?? "", XATTR_NOFOLLOW) }
    t.expectEqual(game.phase(), "unreadable", "an interrupted update whose marks are lost is refused")
    let status = String(decoding: (try? game.tool())?.statusJSON() ?? Data(), as: UTF8.self)
    t.expect(status.contains("cannot be confirmed") && status.contains("ls -laR@") && status.contains("engine-forget --yes")
             && status.contains("\"canForget\":true"), "saying why, what to send, and how to stay on the engine in place")
    t.expectEqual(code { try fresh().tool().forget() }, "1", "forget refuses a record that can be read")
    t.expectEqual(code { try game.tool().forget() }, "ok", "and drops an untrusted one when asked")
    t.expect(!FileStatus(game.update).exists, "leaving no record")
    t.expectEqual(game.phase(), "none", "so the game runs on the engine it has")
}
