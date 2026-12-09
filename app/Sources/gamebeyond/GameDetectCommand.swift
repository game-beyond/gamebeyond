import Foundation
import GameBeyondKit
import GameBeyondSystem

/// `gamebeyond game-detect KEY PATH...`: what each game's files say, as one
/// JSON object keyed by KEY. PATH is a game's folder or its one program.
enum GameDetectCommand {
    static func run(_ arguments: [String]) -> Int32 {
        guard !arguments.isEmpty, arguments.count % 2 == 0 else {
            Console.error("usage: gamebeyond game-detect KEY PATH [KEY PATH...]")
            return 2
        }
        var games: [String: GameDetection] = [:]
        for index in stride(from: 0, to: arguments.count, by: 2) {
            games[arguments[index]] = GameDetection.detect(path: arguments[index + 1])
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(games) else { return 2 }
        Console.raw(data + Data("\n".utf8))
        return 0
    }
}
