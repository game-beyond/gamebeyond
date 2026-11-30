import Foundation

/// Reads progress out of a command's output.
///
/// curl draws a row of hashes and a percentage, which is meaningless in a
/// status line. Taking the number lets the app draw a real bar and say what is
/// happening in words.
public enum ProgressLine {
    /// The percentage in a curl progress line, 0...1, or nil if the line is
    /// not one.
    public static func fraction(in line: String) -> Double? {
        // Only trust a percentage that belongs to a progress bar: plain prose
        // mentioning a percentage should not move the bar.
        guard line.contains("#") || line.contains("%") else { return nil }
        guard let percentIndex = line.lastIndex(of: "%") else { return nil }
        let head = line[..<percentIndex]
        let digits = head.reversed().prefix { $0.isNumber || $0 == "." }
        let text = String(digits.reversed())
        guard !text.isEmpty, let value = Double(text), value >= 0, value <= 100 else {
            return nil
        }
        return value / 100
    }

    /// A line with its progress bar removed, or nil when nothing readable is
    /// left.
    ///
    /// Rather than stripping one bar character, keep the line only when it
    /// still says something: different curl builds draw the bar with `#`, `=`
    /// or `-`, and one of those reached the window as "==".
    public static func message(in line: String) -> String? {
        let cleaned = line.trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }
        guard cleaned.contains(where: \.isLetter) else { return nil }
        // Wine, MoltenVK and msync narrate on stderr; none of it is progress.
        guard !line.hasPrefix("\t"), !cleaned.hasPrefix("["),
              !cleaned.hasPrefix("VK_"), !cleaned.hasPrefix("msync:"),
              !cleaned.hasPrefix("wine:"), !cleaned.contains(":fixme:"),
              !cleaned.contains(":err:") else { return nil }
        return cleaned
    }

    /// A move printing this has put the game in its new place; only the old
    /// files are left to delete, so there is nothing worth cancelling.
    public static func endsCancellation(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("Removing the old copy")
    }
}
