import Foundation

/// What to say when games are kept on disks that are not connected: they
/// are there, so the library is not empty, only out of reach.
public enum UnpluggedDisks {
    /// The disks of the offline environments, each once, in order; a link
    /// to a folder that names no disk counts as "A disk".
    public static func names(_ diskNames: [String?]) -> [String] {
        var seen: Set<String> = []
        return diskNames.map { $0 ?? "A disk" }.filter { seen.insert($0).inserted }
    }

    /// "SSD is not connected", "SSD and Backup are not connected".
    public static func notConnected(_ disks: [String]) -> String? {
        guard let last = disks.last else { return nil }
        let list = disks.count == 1 ? last
            : disks.dropLast().joined(separator: ", ") + " and " + last
        return list + (disks.count == 1 ? " is" : " are") + " not connected"
    }

    public static func connectToSee(_ disks: [String]) -> String {
        disks.count > 1 ? "Connect them to see the games kept on them."
            : "Connect it to see the games kept on it."
    }
}
