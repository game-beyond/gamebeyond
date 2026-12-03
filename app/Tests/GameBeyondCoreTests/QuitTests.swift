import Foundation
import GameBeyondCore
import TestHarness

func testQuit(_ t: inout Harness) {
    print("quit warning")
    t.expect(QuitWarning(playing: [], busy: []) == nil, "nothing running, nothing to say")

    let rockstar = QuitWarning(playing: ["Red Dead Redemption 2"], busy: [])
    t.expectEqual(rockstar?.message, "Red Dead Redemption 2 is still running.",
                  "names a launcher's game")
    t.expectEqual(rockstar?.detail, "Quitting GameBeyond ends it. Anything unsaved is lost.",
                  "says what is lost")

    let engine = QuitWarning.Work(label: "Downloading the Windows engine", command: "engine-fetch")
    let move = QuitWarning.Work(label: "Moving Steam", command: "move-env")
    let removal = QuitWarning.Work(label: "Removing everything", command: "remove-all")
    let rosetta = QuitWarning.Work(label: "Installing Rosetta", command: "rosetta-install")
    t.expectEqual(engine.kind, .resumes, "the engine download resumes")
    t.expectEqual(move.kind, .move, "a move is undone")
    t.expectEqual(removal.kind, .removeAll, "removing everything stops part way")
    t.expectEqual(rosetta.kind, .other, "anything else just stops")

    let download = QuitWarning(playing: [], busy: [engine])
    t.expectEqual(download?.message, "Downloading the Windows engine is still running.",
                  "a busy command alone is still a reason to ask")
    t.expectEqual(download?.detail, "Quitting stops it; it picks up where it left off next time.",
                  "only the engine download promises to resume")
    t.expectEqual(QuitWarning(playing: [], busy: [move])?.detail,
                  "Quitting stops it and undoes it; it has to be started again.", "a move is undone")
    t.expectEqual(QuitWarning(playing: [], busy: [removal])?.detail,
                  "Quitting stops it part way: some things will already be gone, "
                  + "and Remove Everything has to be run again to finish.",
                  "removing everything is named for what it leaves")
    t.expectEqual(QuitWarning(playing: [], busy: [rosetta])?.detail, "Quitting stops it.",
                  "anything else promises nothing")
    let several = QuitWarning(playing: [], busy: [rosetta, move])
    t.expectEqual(several?.message, "Installing Rosetta and Moving Steam are still running.",
                  "several commands")
    t.expectEqual(several?.detail, "Quitting stops installing Rosetta. "
                  + "Quitting stops moving Steam and undoes it; it has to be started again.",
                  "each says what it leaves")

    let both = QuitWarning(playing: ["Portal 2", "Steam"], busy: [engine])
    t.expectEqual(both?.message, "Portal 2 and Steam are still running.", "games come first")
    t.expectEqual(both?.detail,
                  "Quitting GameBeyond ends them. Anything unsaved is lost. Quitting stops "
                  + "downloading the Windows engine; it picks up where it left off next time.",
                  "and the command after them")
    t.expectEqual(QuitWarning.list(["A", "B", "C"]), "A, B and C", "lists three")

    t.expectEqual(both?.updateWaiting(version: "0.2.0"),
                  "GameBeyond 0.2.0 is ready. It installs when you close Portal 2 and Steam.",
                  "an update waits for the games")
    t.expectEqual(download?.updateWaiting(version: "0.2.0"),
                  "GameBeyond 0.2.0 is ready. It installs when downloading the Windows engine finishes.",
                  "or for the command")

    print("what quitting ends")
    let environments = [
        QuitWarning.Environment(name: "Rockstar Games", games: ["Red Dead Redemption 2"]),
        QuitWarning.Environment(name: "Steam", games: []),
        QuitWarning.Environment(name: "My Game", games: []),
    ]
    t.expectEqual(QuitWarning.playing(environments, processGame: nil),
                  ["Red Dead Redemption 2", "Steam", "My Game"],
                  "a running title, a launcher and a game of your own")
    t.expectEqual(QuitWarning.playing(environments, processGame: "Portal 2"),
                  ["Red Dead Redemption 2", "Steam", "My Game", "Portal 2"],
                  "a game the reading has not seen yet")
    t.expectEqual(QuitWarning.playing([QuitWarning.Environment(name: "Steam", games: ["Portal 2"])],
                                      processGame: "Portal 2"),
                  ["Portal 2"], "named once")
    t.expectEqual(QuitWarning.playing([], processGame: nil), [], "nothing running")

    print("update preferences")
    t.expectEqual(UpdatePreferences.channels(from: "beta", version: "1.0.0"), ["beta"], "beta opts in")
    t.expectEqual(UpdatePreferences.channels(from: nil, version: "1.0.0"), [], "default is releases only")
    t.expectEqual(UpdatePreferences.channels(from: "nightly", version: nil), [], "an unknown channel is ignored")
    t.expectEqual(UpdatePreferences.channels(from: nil, version: "0.1.0-beta.1"), ["beta"],
                  "a beta keeps getting betas")
    t.expectEqual(UpdatePreferences.channels(from: nil, version: "1.0.0-rc.2"), ["beta"],
                  "and so does a release candidate")
    t.expectEqual(UpdatePreferences.feed(from: "file:///tmp/appcast.xml"), "file:///tmp/appcast.xml",
                  "a local feed for testing")
    t.expect(UpdatePreferences.feed(from: nil) == nil, "no override keeps Info.plist's feed")
    t.expect(UpdatePreferences.feed(from: "  ") == nil, "blank is no override")
    t.expect(UpdatePreferences.feed(from: "appcast.xml") == nil, "a URL needs a scheme")
    t.expect(!UpdatePreferences.hasFeed(bundled: nil, override: nil),
             "a developer build does not update itself")
    t.expect(UpdatePreferences.hasFeed(bundled: nil, override: "file:///tmp/appcast.xml"),
             "unless given a feed to test against")
    t.expect(UpdatePreferences.hasFeed(bundled: "https://example.org/appcast.xml", override: nil),
             "a release does")
}
