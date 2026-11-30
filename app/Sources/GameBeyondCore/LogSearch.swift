import Foundation

public enum LogSearch {
    /// Lines holding every word of the query, ignoring case, so "d3d11 err"
    /// finds errors from one API; an empty query keeps every line.
    public static func matching(_ text: String, query: String) -> [Substring] {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let words = query.split(separator: " ")
        guard !words.isEmpty else { return lines }
        return lines.filter { line in
            words.allSatisfy { line.localizedCaseInsensitiveContains($0) }
        }
    }
}
