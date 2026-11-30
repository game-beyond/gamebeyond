import Foundation

/// Turns a wrapper's output into one line worth showing.
///
/// Commands print a great deal. Showing all of it contradicts keeping status
/// text understandable; showing none of it leaves "unknown error".
public enum CommandFailure {
    public static func explain(_ output: String, label: String) -> String {
        if let stated = statedReason(output) { return stated }
        let lines = nonEmptyLines(output)
        if let curl = lines.last(where: { $0.lowercased().contains("curl:") }) {
            return "Download failed. " + curl
        }
        return lines.last ?? (label + " failed for an unknown reason")
    }

    /// The reason the runtime gave when it gave up, from its last `error:`
    /// line; nil when it stated none.
    public static func statedReason(_ output: String) -> String? {
        nonEmptyLines(output).last { $0.hasPrefix("error: ") }
            .map { String($0.dropFirst("error: ".count)) }
    }

    private static func nonEmptyLines(_ output: String) -> [String] {
        output.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
