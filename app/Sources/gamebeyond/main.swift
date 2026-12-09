import Darwin
import GameBeyondSystem

// The runtime's Swift half. bin/gamebeyond (Bash) stays the front door and
// reaches what is ported here through libexec/gamebeyond.
Console.ignoreBrokenPipe()
let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "renderer-tool":
    exit(RendererToolCommand.run(Array(arguments.dropFirst())))
case "engine-update":
    exit(EngineUpdateCommand.run(Array(arguments.dropFirst())))
case "game-detect":
    exit(GameDetectCommand.run(Array(arguments.dropFirst())))
default:
    Console.error("usage: gamebeyond renderer-tool|engine-update COMMAND [OPTIONS]  (renderer-tool help, engine-update help), or game-detect KEY PATH...")
    exit(2)
}
