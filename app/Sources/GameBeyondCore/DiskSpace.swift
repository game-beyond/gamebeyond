import Foundation

/// One disk games are or will be kept on, and how full it is: what the
/// window's status bar shows.
public struct DiskSpace: Equatable, Sendable, Identifiable {
    public static let thisMac = "This Mac"

    public let name: String
    public let freeBytes: Int64?
    public let totalBytes: Int64?
    public let connected: Bool

    public var id: String { name }

    public init(name: String, freeBytes: Int64? = nil, totalBytes: Int64? = nil,
                connected: Bool = true) {
        self.name = name
        self.freeBytes = freeBytes
        self.totalBytes = totalBytes
        self.connected = connected
    }

    /// How full it is, from 0 to 1; nil until both sizes are known.
    public var usedFraction: Double? {
        guard let freeBytes, let totalBytes, totalBytes > 0 else { return nil }
        return min(1, max(0, Double(totalBytes - freeBytes) / Double(totalBytes)))
    }

    /// This Mac first, then every other disk once, by name. A disk read as
    /// connected wins over the same disk read as not, and a reading with
    /// sizes over one without.
    public static func list(thisMac: DiskSpace, others: [DiskSpace]) -> [DiskSpace] {
        var byName: [String: DiskSpace] = [:]
        for disk in others where disk.name != thisMac.name {
            guard let kept = byName[disk.name] else { byName[disk.name] = disk; continue }
            if (disk.connected && !kept.connected)
                || (disk.connected == kept.connected && kept.totalBytes == nil) {
                byName[disk.name] = disk
            }
        }
        return [thisMac] + byName.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// The size of the disk holding a path; a link is measured where it points.
    public static func totalBytes(at path: String) -> Int64? {
        guard !path.isEmpty,
              let total = try? URL(fileURLWithPath: path).resolvingSymlinksInPath()
                .resourceValues(forKeys: [.volumeTotalCapacityKey]).volumeTotalCapacity,
              total > 0
        else { return nil }
        return Int64(total)
    }
}
