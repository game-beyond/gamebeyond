import Foundation
import GameBeyondCore
import TestHarness

/// What the game's page offers about its engine, read from status --json.
func testEngineUpdateOffer(_ t: inout Harness) {
    print("engine update offer")
    func offer(_ fields: String) -> EngineUpdateOffer? {
        let json = """
            {"wrapper": "/w", "dataRoot": "/d", "environments": "/e", "engine": "x", "desktop": "off",
             "msync": true, "windows": "win10", "steamInstalled": false, "steamUIFix": false,
             "running": false, "steamRunning": false\(fields)}
            """
        return EnvironmentStatus.parse(json).map(EngineUpdateOffer.init)
    }
    t.expectEqual(offer(""), EngineUpdateOffer.none, "a runtime without the fields offers nothing")
    t.expectEqual(offer(", \"engineUpdateAvailable\": true"), .available, "an update is offered")
    t.expectEqual(offer(", \"engineUpdateAvailable\": false, \"previousEngine\": \"old\""),
                  .updated(previous: "old", on: nil, goBackProblem: nil), "after one, Go Back and Keep")
    if case .updated(_, let on, _)? = offer(", \"previousEngine\": \"old\", \"engineUpdatedAt\": 1800000000") {
        t.expectEqual(on, Date(timeIntervalSince1970: 1_800_000_000), "with the date it was made")
    } else {
        t.expect(false, "an update with a date reads as updated")
    }
    t.expectEqual(offer(", \"engineUpdateInterrupted\": true, \"engineUpdateProblem\": \"\", \"previousEngine\": \"\""),
                  .interrupted, "one cut short is offered to finish")
    t.expectEqual(offer(", \"engineUpdateInterrupted\": true, \"engineUpdateProblem\": \"the record is a link\""),
                  .unreadable("the record is a link", canStay: false), "an unreadable record is shown, with nothing to press")
    t.expectEqual(offer(", \"engineUpdateInterrupted\": true, \"engineUpdateProblem\": \"x\", \"engineUpdateCanForget\": true"),
                  .unreadable("x", canStay: true), "with an engine in place, staying on it is offered")
    let kept = offer(", \"previousEngine\": \"old\", \"engineGoBackProblem\": \"Going back is not possible\"")
    t.expectEqual(kept, .updated(previous: "old", on: nil, goBackProblem: "Going back is not possible"),
                  "a finished update whose copies cannot be confirmed offers Keep only")
    t.expect(kept?.detail(game: "Doom", running: false).contains("fine on its current engine") == true,
             "saying the game is fine on its engine")
    t.expectEqual(EngineUpdateOffer.available.detail(game: "Doom", running: true), "Close Doom to update it.",
                  "a running game is closed first")
    t.expect(EngineUpdateOffer.available.explanation(game: "Steam", launcher: true).contains("every game in Steam"),
             "a launcher's update applies to every game in it")
    let question = EngineUpdateOffer.goBackQuestion(game: "Doom", updated: Date(timeIntervalSince1970: 1_800_000_000)).text
    t.expect(question.contains("sign-ins") && question.contains("user folders are kept") && question.contains("saves from after"),
             "Go Back says what it undoes, what it keeps and which saves go")
    t.expect(!question.contains("Saved games are kept"), "and never that saved games are kept")
    t.expect(question.contains(" on "), "naming the day of the update")
}
