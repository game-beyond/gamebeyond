import Foundation
import GameBeyondCore

func testEngineUpdate(_ t: inout Harness) {
    print("engine update row")
    func row(outdated: Bool? = true, previous: String = "", running: Bool = false,
             offline: Bool = false, failed: Bool = false) -> EngineUpdateRow? {
        EngineUpdateRow.make(game: "Portal", outdated: outdated, previousEngine: previous,
                             running: running, offline: offline, failed: failed)
    }
    t.expect(row(outdated: false) == nil, "a current engine offers nothing")
    t.expect(row(outdated: nil) == nil, "nor one never read")
    let offer = row()
    t.expectEqual(offer?.title, "This game uses an older Windows engine.", "names an older engine")
    t.expectEqual(offer?.detail,
                  "Updating may fix problems or make it run better. You can go back if it doesn't.",
                  "says what updating does")
    t.expectEqual(offer?.actions, [.update], "offers Update")
    t.expect(offer?.actionable == true, "which can be pressed")
    let running = row(running: true)
    t.expectEqual(running?.detail, "Close Portal to update it.", "a running game is closed first")
    t.expect(running?.actionable == false, "so Update waits")
    let away = row(offline: true)
    t.expectEqual(away?.detail, "On a disk that isn't connected. Connect it to update.",
                  "an unplugged disk is connected first")
    t.expect(away?.actionable == false, "so Update waits for it too")
    t.expect(row(outdated: false, offline: true) == nil, "an unplugged current game says nothing")
    let updated = row(outdated: false, previous: "gamebeyond-engine-1")
    t.expectEqual(updated?.title, "Updated.", "after an update")
    t.expectEqual(updated?.detail, "If Portal runs worse, you can go back.", "the way back")
    t.expectEqual(updated?.actions, [.goBack, .keep], "with Go Back and Keep")
    t.expect(row(previous: "gamebeyond-engine-1", running: true)?.actionable == false,
             "neither while it runs")
    let failed = row(failed: true)
    t.expectEqual(failed?.detail, "Portal was put back the way it was. Nothing was lost.",
                  "a failure says nothing was lost")
    t.expectEqual(failed?.actions, [.showDetails, .update], "with its details and another try")
    t.expectEqual(EngineUpdateRow.failure(game: "Portal"),
                  "The update didn't finish, so Portal was put back the way it was. Nothing was lost.",
                  "the failure in full")
    let confirm = EngineUpdateRow.updateConfirmation(game: "Portal")
    t.expectEqual(confirm.message, "Update Portal's Windows engine?", "asks before updating")
    t.expectEqual(confirm.detail, "It takes about a minute. Your games, saves and settings are kept.",
                  "and says what is kept")
    t.expectEqual(EngineUpdateRow.goBackConfirmation.detail,
                  "Windows settings and extras added since the update are undone. Saved games are kept.",
                  "going back says what is undone")
    t.expectEqual(EngineUpdateRow.success(output: "Updating...\nThe graphics choice DXVK isn't in the new engine, so Portal uses the default again.\nUpdated."),
                  "The graphics choice DXVK isn't in the new engine, so Portal uses the default again.",
                  "a choice that fell back is what the player hears")
    t.expectEqual(EngineUpdateRow.success(output: "Updated."), "Updated the Windows engine",
                  "otherwise that it is done")
    t.expectEqual(QuitWarning.Work(label: "Updating", command: "engine-update").kind, .move,
                  "quitting mid-update puts it back, like a move")
}
