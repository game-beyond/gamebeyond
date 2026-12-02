import Darwin
import GameBeyondSystem

// The runtime's Swift half. bin/gamebeyond (Bash) stays the front door and
// reaches what is ported here through libexec/gamebeyond.
Console.ignoreBrokenPipe()
let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "renderer-tool":
    exit(RendererToolCommand.run(Array(arguments.dropFirst())))
default:
    Console.error("usage: gamebeyond renderer-tool COMMAND --engine DIR [OPTIONS]  (renderer-tool help)")
    exit(2)
}
