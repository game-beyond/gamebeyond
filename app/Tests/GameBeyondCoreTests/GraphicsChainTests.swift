import Foundation
import GameBeyondCore
import TestHarness

func testGraphicsChain(_ t: inout Harness) {
    print("graphics chain")
    let options = GraphicsOptions.parse("""
    {"environment": {"choice": "auto", "effective": "d3dmetal", "available": ["auto", "builtin"]},
     "games": {"780310": {"choice": "dxvk", "layer": "dxvk", "direct3d": [], "available": ["auto", "dxvk"], "choiceFits": true, "d3dmetalMissing": false},
               "42": {"choice": "future", "layer": "future", "direct3d": [], "available": ["auto"], "choiceFits": true, "d3dmetalMissing": false}},
     "gameAvailable": ["auto", "dxvk", "builtin"], "gameLive": ["auto"]}
    """)
    t.expectEqual(GraphicsChain.layer(forGame: "780310", options: options), "dxvk",
                  "a game's own choice is its layer")
    t.expectEqual(GraphicsChain.layer(forGame: "620", options: options), "d3dmetal",
                  "a game on Automatic shows what Automatic resolves to")
    t.expectEqual(GraphicsChain.layer(forGame: "", options: options), "d3dmetal",
                  "a game of your own shows its environment's")
    t.expect(GraphicsChain.layer(forGame: "42", options: options) == nil,
             "an id the app has no name for shows nothing")
    t.expect(GraphicsChain.layer(forGame: "620", options: nil) == nil,
             "no options read yet shows nothing")
    let unresolved = GraphicsOptions.parse("""
    {"environment": {"choice": "auto", "available": ["auto"]}}
    """)
    t.expect(GraphicsChain.layer(forGame: "620", options: unresolved) == nil,
             "Automatic without what it resolves to shows nothing")

    t.expectEqual(GraphicsChain.version(ofEngine: "gamebeyond-engine-1.0.0-beta.1"), "1.0.0-beta.1",
                  "reads the engine version from its release name")
    t.expect(GraphicsChain.version(ofEngine: "GameBeyond Engine (Beta)") == nil,
             "an engine without a release name has no version")
    t.expect(GraphicsChain.version(ofEngine: "gamebeyond-engine-") == nil,
             "an empty version is none")

    let chain = GraphicsChain(engine: "gamebeyond-engine-2.0", layer: "d3dmetal",
                              dlss: true, dlssAvailable: true)
    t.expectEqual(chain.engineVersion, "2.0", "the chain carries the engine version")
    t.expect(chain.upscaling, "DLSS on D3DMetal is upscaling")
    t.expect(!GraphicsChain(engine: nil, layer: "dxvk", dlss: true,
                            dlssAvailable: true).upscaling,
             "DLSS is D3DMetal's alone")
    t.expect(!GraphicsChain(engine: nil, layer: "d3dmetal", dlss: false,
                            dlssAvailable: true).upscaling,
             "DLSS switched off is not shown")
    t.expect(!GraphicsChain(engine: nil, layer: "d3dmetal", dlss: true,
                            dlssAvailable: false).upscaling,
             "DLSS a D3DMetal copy cannot do is not shown")
    t.expect(!GraphicsChain(engine: nil, layer: nil, dlss: true,
                            dlssAvailable: true).upscaling,
             "an unknown layer has no DLSS")
}
