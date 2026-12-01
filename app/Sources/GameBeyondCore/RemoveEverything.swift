import Foundation

/// What `remove-all` reports, for the row that started it.
public enum RemoveEverything {
    /// The runtime's lines on what it left, with where it is.
    public static func left(in output: String) -> [String] {
        output.components(separatedBy: .newlines).filter {
            $0.contains(" is on a disk that is not connected: ") || $0.hasPrefix("Left as it is: ")
        }
    }

    public static func outcome(_ output: String) -> String {
        let left = left(in: output)
        guard !left.isEmpty else { return "Everything was removed." }
        return (["Everything else was removed."] + left).joined(separator: "\n")
    }
}
