import Foundation
import GameBeyondKit
import GameBeyondSystem

/// `gamebeyond renderer-tool`: the engine's former engine-renderer.sh, with its
/// stdout, its exit codes (1 refused, 2 failed, 128+signal interrupted) and
/// its `engine-renderer:` prefix on stderr.
enum RendererToolCommand {
    static let usage = """
        Select a Direct3D renderer for a Wine prefix from an engine's renderer data.

          gamebeyond renderer-tool list         --engine DIR [--json]
          gamebeyond renderer-tool capabilities --engine DIR
          gamebeyond renderer-tool env          --engine DIR --api API [--renderer ID]
          gamebeyond renderer-tool install      --engine DIR --api API --renderer ID --prefix DIR
          gamebeyond renderer-tool remove       --engine DIR --prefix DIR [--api API]
          gamebeyond renderer-tool status       --engine DIR --prefix DIR [--json]
          gamebeyond renderer-tool overrides    --engine DIR --prefix DIR
          gamebeyond renderer-tool reset        --engine DIR --prefix DIR

        env and overrides print one WINEDLLOVERRIDES= line and nothing else; its
        fragment must be joined to any existing value. install, remove and reset
        print indented notes, then that line for the api asked for, then
        WINEDLLOVERRIDES_<api>= for every api whose selection changed. reset puts
        back every backup and deletes every payload DLL with none, for when the
        receipt cannot be read.
        """

    static func run(_ arguments: [String]) -> Int32 {
        do {
            try dispatch(arguments)
            return 0
        } catch let error as RuntimeError {
            Console.error("engine-renderer: \(error.message)")
            return error.code
        } catch let cancelled as Cancelled {
            Console.error("engine-renderer: interrupted")
            return cancelled.exitCode
        } catch {
            Console.error("engine-renderer: \(error)")
            return 2
        }
    }

    private static func dispatch(_ arguments: [String]) throws {
        var command: String?
        var options: [String: String] = [:]
        var json = false
        var remaining = arguments[...]
        while let argument = remaining.popFirst() {
            switch argument {
            case "--engine", "--api", "--renderer", "--prefix":
                options[argument] = remaining.popFirst() ?? ""
            case "--json":
                json = true
            case "-h", "--help":
                command = "help"
            default:
                guard command == nil else { throw RuntimeError("unknown option \(argument)", code: 2) }
                command = argument
            }
        }
        let api = options["--api"].flatMap { $0.isEmpty ? nil : $0 }
        let renderer = options["--renderer"].flatMap { $0.isEmpty ? nil : $0 }
        let prefix = options["--prefix"] ?? ""
        if command == nil || command == "help" {
            Console.out(usage)
            return
        }
        guard let engine = options["--engine"], !engine.isEmpty else {
            throw RuntimeError("renderer-tool needs --engine", code: 2)
        }
        let tool = try RendererTool(engineRoot: FilePaths.real(engine) ?? engine,
                                    out: Console.out,
                                    warn: { Console.error("engine-renderer: warning: \($0)") })
        switch command {
        case "list" where json, "capabilities":
            Console.raw(tool.descriptor.raw)
        case "list":
            tool.list()
        case "env":
            guard let api else { throw RuntimeError("env needs --api", code: 2) }
            try tool.env(api: api, renderer: renderer)
        case "install":
            guard let api else { throw RuntimeError("install needs --api", code: 2) }
            guard let renderer else { throw RuntimeError("install needs --renderer", code: 2) }
            try tool.install(api: api, renderer: renderer, prefix: prefix)
        case "remove":
            try tool.remove(prefix: prefix, api: api)
        case "reset":
            try tool.reset(prefix: prefix)
        case "status" where json:
            try tool.statusJSON(prefix: prefix)
        case "status":
            try tool.status(prefix: prefix)
        case "overrides":
            try tool.overrides(prefix: prefix)
        default:
            throw RuntimeError("unknown command: \(command ?? "") (try: help)", code: 2)
        }
    }
}
