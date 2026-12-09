import Foundation
import GameBeyondKit
import GameBeyondSystem

/// `gamebeyond game-detect CACHE`, with KEY, FLAGS and PATH lines for each
/// game on stdin: what each game's files say, as one JSON object of
/// {direct3d, dotnet} keyed by KEY. PATH is a game's folder or its one
/// program; FLAGS is Steam's state for it, so a change there reads it again.
/// Answers are kept in CACHE as they are found.
enum GameDetectCommand {
    struct Answer: Encodable {
        let direct3d: [Int]
        let dotnet: Bool
    }

    static func run(_ arguments: [String]) -> Int32 {
        guard arguments.count == 1, let cache = arguments.first else {
            Console.error("usage: gamebeyond game-detect CACHE  (KEY, FLAGS and PATH lines on stdin)")
            return 2
        }
        let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        var lines = input.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        guard lines.count % 3 == 0 else {
            Console.error("game-detect: each game takes three lines: KEY, FLAGS and PATH")
            return 2
        }
        let requests = stride(from: 0, to: lines.count, by: 3).map {
            GameDetectionCache.Request(key: lines[$0], flags: lines[$0 + 1], path: lines[$0 + 2])
        }
        let answers = GameDetectionCache(file: cache).answers(requests)
            .mapValues { Answer(direct3d: $0.direct3d, dotnet: $0.dotnet) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(answers) else { return 2 }
        Console.raw(data + Data("\n".utf8))
        return 0
    }
}
