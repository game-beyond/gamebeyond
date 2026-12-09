import Foundation
import GameBeyondCore
import TestHarness

func testGraphics(_ t: inout Harness) {
    print("graphics options")
    let launcherJSON = """
    Reading graphics
    {
      "environment": {"choice": "auto", "effective": "d3dmetal", "available": ["auto", "d3dmetal", "builtin"]},
      "games": {"780310": {"choice": "dxvk"}},
      "gameAvailable": ["auto", "d3dmetal", "dxvk", "dxmt", "builtin", "future"]
    }
    done
    """
    if let options = GraphicsOptions.parse(launcherJSON) {
        t.expectEqual(options.environment.choice, "auto", "reads the environment choice")
        t.expectEqual(options.environment.effective, "d3dmetal", "reads what auto resolves to")
        t.expectEqual(options.environmentChoices, ["auto", "d3dmetal", "builtin"],
                      "offers only what the environment has")
        t.expectEqual(options.gameChoices, ["auto", "d3dmetal", "dxvk", "dxmt", "builtin"],
                      "offers per-game choices in menu order, without unknown ids")
        t.expectEqual(options.choice(forGame: "780310"), "dxvk", "reads a game's own choice")
        t.expectEqual(options.choice(forGame: "620"), "auto", "a game not listed is on auto")
        t.expectEqual(options.inUse(forGame: "780310"), "dxvk", "a game's own choice is in use")
        t.expectEqual(options.inUse(forGame: "620"), "d3dmetal",
                      "a game on auto uses what auto resolves to")
        t.expectEqual(options.choices(forGame: "620"), options.gameChoices,
                      "a launcher game is offered the per-game list")
    } else {
        t.expect(false, "failed to parse launcher graphics")
    }

    let customJSON = """
    {"environment": {"choice": "dxmt", "effective": "d3dmetal",
     "available": ["auto", "d3dmetal", "dxvk", "dxmt", "builtin"]}, "games": {}, "gameAvailable": []}
    """
    if let options = GraphicsOptions.parse(customJSON) {
        t.expect(options.gameChoices.isEmpty, "a game of your own has no per-game list")
        t.expectEqual(options.inUse(forGame: ""), "dxmt", "an explicit environment choice is in use")
        t.expectEqual(options.choices(forGame: ""), GraphicsOptions.ids,
                      "a game of your own is offered the environment's list")
    } else {
        t.expect(false, "failed to parse custom graphics")
    }

    let liveJSON = """
    {"environment": {"choice": "auto", "available": ["auto", "builtin"]},
     "games": {"620": {"choice": "dxvk"}, "70": {"choice": "builtin"}},
     "gameAvailable": ["auto", "dxvk", "dxmt", "builtin"], "gameLive": ["auto", "dxmt"]}
    """
    if let options = GraphicsOptions.parse(liveJSON) {
        t.expectEqual(options.liveChoices(forGame: "620"), ["auto", "dxvk", "dxmt"],
                      "while the launcher runs, a game keeps its own choice beside the live ones")
        t.expectEqual(options.liveChoices(forGame: "440"), ["auto", "dxmt"],
                      "and is offered only what applies on its next Play")
        t.expect(options.liveChoices(forGame: "70").isEmpty,
                 "a game on Built-in changes only with the launcher stopped")
    } else {
        t.expect(false, "failed to parse live graphics")
    }
    t.expectEqual(GraphicsOptions.parse(launcherJSON)?.liveChoices(forGame: "780310"), ["dxvk"],
                  "an older runtime without gameLive offers only the game's own choice")

    let bare = GraphicsOptions.parse("""
    {"environment": {"choice": "auto", "available": ["auto", "builtin"]}}
    """)
    t.expect(bare != nil, "games and gameAvailable may be absent")
    t.expect(bare?.inUse(forGame: "") == nil, "auto with no effective is unknown, not guessed")
    t.expect(GraphicsOptions.parse("error: unknown command 'graphics'") == nil,
             "an older runtime's error is not graphics")
    t.expect(GraphicsOptions.parse("") == nil, "empty output is not graphics")
    t.expect(GraphicsOptions.parse("{\"games\": {}}") == nil,
             "an object without the environment is rejected")

    print("performance report")
    let report = PerformanceReport.parse("""
    {"seconds": 412, "fps": 17.3, "gpuMs": 26.1, "frameMs": 57.8, "limit": "gpu"}
    """)
    t.expectEqual(report, PerformanceReport(seconds: 412, fps: 17.3, gpuMs: 26.1,
                                            frameMs: 57.8, limit: "gpu"),
                  "reads every field")
    t.expectEqual(PerformanceReport.parse("note\n{\"seconds\": 0}\n"),
                  PerformanceReport(seconds: 0), "nothing measured reads as zero seconds")
    t.expect(PerformanceReport.parse("error: unknown command 'performance'") == nil,
             "an older runtime's error is not a report")
    t.expect(PerformanceReport.parse("") == nil, "empty output is not a report")

    print("graphics advice")
    let all = GraphicsOptions.ids
    func slow(_ fps: Double = 17, limit: String = "gpu", seconds: Double = 412) -> PerformanceReport {
        PerformanceReport(seconds: seconds, fps: fps, limit: limit)
    }
    func advise(_ report: PerformanceReport, used: String = "d3dmetal",
                available: [String] = all, history: GraphicsHistory = GraphicsHistory())
        -> (advice: GraphicsAdvice?, history: GraphicsHistory) {
        GraphicsAdvisor.review(report, used: used, available: available, history: history)
    }

    let short = advise(slow(seconds: 119))
    t.expect(short.advice == nil, "a session under two minutes is ignored")
    t.expectEqual(short.history, GraphicsHistory(), "and is not recorded")
    t.expect(advise(PerformanceReport(seconds: 0)).advice == nil, "nothing measured, no advice")

    let first = advise(slow())
    t.expectEqual(first.advice, .tryOther("dxvk", fps: 17, knownFPS: nil),
                  "slow and GPU-limited suggests DXVK first")
    t.expectEqual(first.history.fps, ["d3dmetal": 17], "records the session's fps")
    t.expect(advise(slow(45)).advice == nil, "40 fps or more is not slow")
    t.expect(advise(slow(limit: "cpu")).advice == nil, "slow but CPU-limited suggests nothing")
    t.expect(advise(slow(limit: "none")).advice == nil, "slow with no limit suggests nothing")
    t.expectEqual(advise(slow(), used: "dxvk").advice, .tryOther("dxmt", fps: 17, knownFPS: nil),
                  "skips the choice just used")
    t.expectEqual(advise(slow(), available: ["auto", "d3dmetal", "builtin"]).advice,
                  .tryOther("builtin", fps: 17, knownFPS: nil),
                  "skips choices this game does not offer")
    t.expectEqual(advise(slow(), history: GraphicsHistory(fps: ["dxvk": 12])).advice,
                  .tryOther("dxmt", fps: 17, knownFPS: nil), "skips choices already tried")
    t.expect(advise(slow(), available: ["auto", "d3dmetal"]).advice == nil,
             "never suggests auto")

    let bestKnown = advise(slow(), history: GraphicsHistory(
        fps: ["dxmt": 12, "dxvk": 30, "builtin": 9]))
    t.expectEqual(bestKnown.advice, .tryOther("dxvk", fps: 17, knownFPS: 30),
                  "with everything tried, suggests the fastest one measured")
    t.expect(advise(slow(), history: GraphicsHistory(
        fps: ["dxmt": 12, "dxvk": 10, "builtin": 9])).advice == nil,
        "with everything tried and the current one fastest, nothing")

    let switched = GraphicsHistory(fps: ["d3dmetal": 17], switchedFrom: "d3dmetal")
    let slower = advise(slow(12), used: "dxmt", history: switched)
    t.expectEqual(slower.advice, .goBack("d3dmetal", fps: 12, previousFPS: 17),
                  "the suggestion ran slower: offer to go back")
    t.expect(slower.history.switchedFrom == nil, "a measured session ends the comparison")
    t.expectEqual(slower.history.fps, ["d3dmetal": 17, "dxmt": 12], "keeps both measurements")
    t.expect(advise(slow(25), used: "dxmt", history: switched).advice == nil,
             "the suggestion ran faster: no notice, even though still slow")
    t.expectEqual(advise(slow(seconds: 30), used: "dxmt", history: switched).history,
                  switched, "a short session keeps the comparison pending")
    let early = advise(PerformanceReport(seconds: 0), used: "dxmt", history: switched)
    t.expectEqual(early.advice, .stoppedEarly("d3dmetal"),
                  "the suggestion drew nothing: offer to go back")
    t.expectEqual(early.history.fps, ["d3dmetal": 17, "dxmt": 0],
                  "and is not suggested again")
    t.expectEqual(advise(slow(), history: early.history).advice,
                  .tryOther("dxvk", fps: 17, knownFPS: nil), "the next suggestion skips it")

    let launcher = GraphicsOptions.parse(
        #"{"environment":{"choice":"auto","effective":"d3dmetal","available":["auto","builtin"]},"#
        + #""games":{},"gameAvailable":["auto","dxvk","builtin"]}"#)
    t.expectEqual(launcher?.choiceToSet("d3dmetal", forGame: "620"), "auto",
                  "going back to what Automatic means sets Automatic")
    t.expectEqual(launcher?.choiceToSet("dxvk", forGame: "620"), "dxvk",
                  "anything else is set by name")
}
