import Foundation

/// What only an environment's own files can tell: where it is kept, what a
/// game of your own starts from, its disc and its logs.
///
/// Read off the main actor with the rest of a reading: a moved environment
/// sits on another disk, and one that has spun down takes seconds to answer,
/// which froze the window when views asked on every render.
public struct EnvironmentFiles: Equatable, Sendable {
    /// Where a moved environment's files are; nil when it is in the default
    /// folder. Readable from the link even with the disk unplugged.
    public let movedTo: String?
    /// The external disk it is on, by name; nil on this Mac.
    public let diskName: String?
    /// False once the disk holding a moved environment is unplugged.
    public let connected: Bool
    public let freeBytes: Int64?
    public let totalBytes: Int64?
    /// What a game of your own starts from, as the runtime recorded it.
    public let launchExecutable: String?
    public let discImage: String?
    public let discMounted: Bool
    public let hasLogs: Bool

    public var isMoved: Bool { movedTo != nil }

    public init(movedTo: String? = nil, diskName: String? = nil, connected: Bool = true,
                freeBytes: Int64? = nil, totalBytes: Int64? = nil, launchExecutable: String? = nil,
                discImage: String? = nil, discMounted: Bool = false, hasLogs: Bool = false) {
        self.movedTo = movedTo
        self.diskName = diskName
        self.connected = connected
        self.freeBytes = freeBytes
        self.totalBytes = totalBytes
        self.launchExecutable = launchExecutable
        self.discImage = discImage
        self.discMounted = discMounted
        self.hasLogs = hasLogs
    }

    public static func read(wrapper: String, fileManager: FileManager = .default) -> EnvironmentFiles {
        let movedTo = (try? fileManager.destinationOfSymbolicLink(atPath: wrapper)).map {
            $0.hasPrefix("/") ? $0 : URL(fileURLWithPath: wrapper)
                .deletingLastPathComponent().appendingPathComponent($0).standardized.path
        }
        let connected = fileManager.fileExists(atPath: wrapper)
        guard connected else {
            return EnvironmentFiles(movedTo: movedTo, diskName: movedTo.flatMap(diskName(ofPath:)),
                                    connected: false)
        }
        let values = (fileManager.contents(atPath: wrapper + "/Contents/Info.plist"))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) }
            as? [String: Any] ?? [:]
        let nonEmpty = { (key: String) -> String? in
            (values[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        return EnvironmentFiles(
            movedTo: movedTo,
            diskName: movedTo.flatMap(diskName(ofPath:)),
            connected: true,
            freeBytes: freeBytes(at: wrapper),
            totalBytes: DiskSpace.totalBytes(at: wrapper),
            launchExecutable: nonEmpty("GameBeyond Launch Executable"),
            discImage: nonEmpty("GameBeyond Disc Image"),
            discMounted: fileManager.fileExists(
                atPath: wrapper + "/Contents/SharedSupport/prefix/dosdevices/d:"),
            hasLogs: !logFiles(wrapper: wrapper, fileManager: fileManager).isEmpty)
    }

    /// The disk a path is on, by name, from the path alone, so it can be
    /// named while that disk is unplugged; nil for this Mac's own disk.
    public static func diskName(ofPath path: String) -> String? {
        let components = URL(fileURLWithPath: path).standardized.pathComponents
        guard components.count >= 3, components[1] == "Volumes" else { return nil }
        return components[2]
    }

    /// Room left on the disk holding a path; a link is measured where it points.
    public static func freeBytes(at path: String) -> Int64? {
        guard !path.isEmpty,
              let values = try? URL(fileURLWithPath: path).resolvingSymlinksInPath()
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                          .volumeAvailableCapacityKey])
        else { return nil }
        // External disks report nothing for "important usage".
        let important = values.volumeAvailableCapacityForImportantUsage ?? 0
        let bytes = important > 0 ? important : Int64(values.volumeAvailableCapacity ?? 0)
        return bytes > 0 ? bytes : nil
    }

    public static func logFolders(wrapper: String) -> [String] {
        [wrapper + "/Contents/SharedSupport/Logs",
         wrapper + "/Contents/drive_c/Program Files (x86)/Steam/logs"]
    }

    /// Logs with something in them, most recently written first.
    public static func logFiles(wrapper: String, fileManager: FileManager = .default) -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        return logFolders(wrapper: wrapper).flatMap { folder in
            (try? fileManager.contentsOfDirectory(
                at: URL(fileURLWithPath: folder), includingPropertiesForKeys: keys)) ?? []
        }
        .filter { ["log", "txt"].contains($0.pathExtension.lowercased()) }
        .compactMap { file -> (URL, Date)? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)),
                  (values.fileSize ?? 0) > 0 else { return nil }
            return (file, values.contentModificationDate ?? .distantPast)
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)
    }
}
