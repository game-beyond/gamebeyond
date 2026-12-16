import Darwin
import Foundation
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
case "programs" where arguments.count == 1:
    // what `lsof -d txt -Fpn` told the runtime, for a small part of the cost
    Console.raw(Data(ProcessPrograms.lsofFields(ProcessPrograms.all())))
    exit(0)
default:
    Console.error("usage: gamebeyond renderer-tool|engine-update COMMAND [OPTIONS]  (renderer-tool help, engine-update help), game-detect CACHE, or programs")
    exit(2)
}
