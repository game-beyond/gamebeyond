import Darwin
import Foundation

/// What each game's files said, kept in one file per environment so the
/// library's read every few seconds walks no game's folder: one line per
/// answer, the last for a game winning, each written as it is found. A game
/// is read again only when its main program changes, or Steam's state for it
/// (`flags`) or its folder does, never merely while Steam downloads it. One
/// whose reading never finished, killed or hung, is taken as unknown rather
/// than read again on every poll.
public struct GameDetectionCache {
    public struct Request: Equatable, Sendable {
        public let key: String
        public let flags: String
        public let path: String

        public init(key: String, flags: String, path: String) {
            self.key = key
            self.flags = flags
            self.path = path
        }
    }

    struct Entry: Codable {
        let key: String
        let flags: String
        let path: String
        /// The main program's "mtime size" when it was read.
        var stamp: String?
        /// Written before a game is read, so one that never finishes is not
        /// read again.
        var pending: Bool?
        var detection: GameDetection?
    }

    let file: String
    let detect: (String) -> GameDetection

    public init(file: String, detect: @escaping (String) -> GameDetection = GameDetection.detect) {
        self.file = file
        self.detect = detect
    }

    /// Each requested game's answer, read afresh only where the cache's is stale.
    public func answers(_ requests: [Request]) -> [String: GameDetection] {
        var cached: [String: Entry] = [:]
        for entry in load() { cached[entry.key] = entry }
        var answers: [String: GameDetection] = [:]
        var changed = false
        for request in requests {
            if let entry = cached[request.key], entry.flags == request.flags, entry.path == request.path,
               entry.pending == true || entry.detection?.program.flatMap(Self.stamp) == entry.stamp {
                answers[request.key] = entry.detection ?? GameDetection()
                continue
            }
            changed = true
            append(Entry(key: request.key, flags: request.flags, path: request.path, pending: true))
            let detection = detect(request.path)
            let entry = Entry(key: request.key, flags: request.flags, path: request.path,
                              stamp: detection.program.flatMap(Self.stamp), detection: detection)
            append(entry)
            cached[request.key] = entry
            answers[request.key] = detection
        }
        let keys = Set(requests.map(\.key))
        if changed || cached.keys.contains(where: { !keys.contains($0) }) {
            rewrite(requests.compactMap { cached[$0.key] })
        }
        return answers
    }

    /// "mtime size" of a file, nil when it is gone.
    static func stamp(_ path: String) -> String? {
        var status = stat()
        guard stat(path, &status) == 0 else { return nil }
        return "\(status.st_mtimespec.tv_sec) \(status.st_size)"
    }

    private func load() -> [Entry] {
        guard let data = FileManager.default.contents(atPath: file),
              let text = String(data: data, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        return text.split(separator: "\n").compactMap { try? decoder.decode(Entry.self, from: Data($0.utf8)) }
    }

    private func line(_ entry: Entry) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(entry)).map { $0 + Data("\n".utf8) }
    }

    private func append(_ entry: Entry) {
        guard let data = line(entry) else { return }
        let descriptor = open(file, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        _ = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    }

    /// One line per game, in place of the history.
    private func rewrite(_ entries: [Entry]) {
        let staged = file + ".\(getpid())"
        let data = entries.compactMap(line).reduce(Data(), +)
        guard FileManager.default.createFile(atPath: staged, contents: data),
              rename(staged, file) == 0 else {
            unlink(staged)
            return
        }
    }
}
