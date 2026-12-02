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
                  .updated(previous: "old"), "after one, Go Back and Keep")
    t.expectEqual(offer(", \"engineUpdateInterrupted\": true, \"engineUpdateProblem\": \"\", \"previousEngine\": \"\""),
                  .interrupted, "one cut short is offered to finish")
    t.expectEqual(offer(", \"engineUpdateInterrupted\": true, \"engineUpdateProblem\": \"the record is a link\""),
                  .unreadable("the record is a link"), "an unreadable record is shown, with nothing to press")
    t.expectEqual(EngineUpdateOffer.available.detail(game: "Doom", running: true), "Close Doom to update it.",
                  "a running game is closed first")
    t.expect(EngineUpdateOffer.available.explanation(game: "Steam", launcher: true).contains("every game in Steam"),
             "a launcher's update applies to every game in it")
    t.expect(EngineUpdateOffer.goBackQuestion(game: "Doom").text.contains("may need installing again"),
             "Go Back says games installed since may need installing again")
}
