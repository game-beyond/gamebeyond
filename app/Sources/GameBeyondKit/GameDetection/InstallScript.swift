import Foundation

/// Steam's installscript.vdf: what runs once before a game's first start,
/// named under "Run Process", such as "DirectX" or ".NET 4.0".
enum InstallScript {
    static func redistributables(in path: String) -> [String] {
        guard let data = FileManager.default.contents(atPath: path),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { return [] }
        return redistributables(text: text)
    }

    static func redistributables(text: String) -> [String] {
        let tokens = tokenize(text)
        var names: Set<String> = []
        var depth = 0
        // the depth inside "Run Process"'s braces, while in them
        var inside: Int?
        for (index, token) in tokens.enumerated() {
            let next = index + 1 < tokens.count ? tokens[index + 1] : nil
            switch token {
            case .open:
                depth += 1
            case .close:
                depth -= 1
                if let level = inside, depth < level { inside = nil }
            case .text(let value):
                guard next == .open else { continue }
                if let level = inside, depth == level {
                    names.insert(value)
                } else if inside == nil, value.lowercased() == "run process" {
                    inside = depth + 1
                }
            }
        }
        return names.sorted()
    }

    private enum Token: Equatable {
        case open, close, text(String)
    }

    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var characters = text[...]
        while let character = characters.first {
            switch character {
            case "{": tokens.append(.open); characters.removeFirst()
            case "}": tokens.append(.close); characters.removeFirst()
            case "\"":
                characters.removeFirst()
                var value = ""
                while let inner = characters.popFirst(), inner != "\"" {
                    if inner == "\\", let escaped = characters.popFirst() { value.append(escaped) } else { value.append(inner) }
                }
                tokens.append(.text(value))
            case "/" where characters.dropFirst().first == "/":
                characters = characters.drop { $0 != "\n" }
            default:
                characters.removeFirst()
            }
        }
        return tokens
    }
}
