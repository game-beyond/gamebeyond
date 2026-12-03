import Foundation
import GameBeyondKit
import GameBeyondSystem

/// `gamebeyond engine-update`: the steps of one environment's engine update,
/// which bin/gamebeyond runs in order with Wine's own prefix update between
/// switch and finish. Errors go to stderr as `error: …`; exit 1 is a refusal
/// with nothing changed, 2 a failure that `recover` finishes or undoes.
enum EngineUpdateCommand {
    static let usage = """
        One environment's Windows engine update, with a way back.

          gamebeyond engine-update status   --environment DIR
          gamebeyond engine-update begin    --environment DIR --engine DIR [--name NAME]
          gamebeyond engine-update switch   --environment DIR
          gamebeyond engine-update finish   --environment DIR [--name NAME]
          gamebeyond engine-update rollback --environment DIR
          gamebeyond engine-update keep     --environment DIR
          gamebeyond engine-update recover  --environment DIR
          gamebeyond engine-update forget   --environment DIR

        status prints {"phase", "previousEngine", "problem"}; phase is none,
        preparing, switching, ready, rolling-back or unreadable. recover
        finishes or undoes an update cut short and prints the phase it found.
        forget drops a record that cannot be trusted, keeping the engine in place.
        """

    static func run(_ arguments: [String]) -> Int32 {
        do {
            try dispatch(arguments)
            return 0
        } catch let error as RuntimeError {
            Console.error("error: \(error.message)")
            return error.code
        } catch {
            Console.error("error: \(error)")
            return 2
        }
    }

    private static func dispatch(_ arguments: [String]) throws {
        var command: String?
        var options: [String: String] = [:]
        var remaining = arguments[...]
        while let argument = remaining.popFirst() {
            switch argument {
            case "--environment", "--engine", "--name":
                options[argument] = remaining.popFirst() ?? ""
            case "-h", "--help", "help":
                command = "help"
            default:
                guard command == nil else { throw RuntimeError("unknown option \(argument)", code: 2) }
                command = argument
            }
        }
        if command == nil || command == "help" {
            Console.out(usage)
            return
        }
        let update = try EngineUpdate(environment: options["--environment"] ?? "")
        do {
            try run(command, update: update, options: options)
        } catch let unreadable as EngineUpdateUnreadable {
            throw RuntimeError(update.helpText(unreadable.message), code: 3)
        }
    }

    private static func run(_ command: String?, update: EngineUpdate, options: [String: String]) throws {
        let label = options["--name"].flatMap { $0.isEmpty ? nil : $0 } ?? "this game"
        switch command {
        case "status":
            Console.raw(update.statusJSON())
        case "begin":
            guard let engine = options["--engine"], !engine.isEmpty else { throw RuntimeError("begin needs --engine", code: 2) }
            try update.begin(engine: engine, label: label)
        case "switch":
            try update.switchEngine()
        case "finish":
            try update.finish(label: label).forEach(Console.out)
        case "rollback":
            try update.rollback()
        case "keep":
            try update.keep()
        case "forget":
            try update.forget()
        case "recover":
            Console.out(try update.recover().rawValue)
        default:
            throw RuntimeError("unknown command: \(command ?? "") (try: help)", code: 2)
        }
    }
}
