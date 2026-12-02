import Foundation
import GameBeyondSystem

/// The folders of one environment an engine update works in, each opened
/// once and refused if it is a link; every later operation is relative to
/// them. A moved environment is reached through its real path.
public final class EnvironmentFolders {
    public static let engine = "gamebeyond-engine"
    public static let update = ".engine-update"
    /// the update folder renamed here before it is deleted, so a delete cut
    /// short never leaves a part of it under the name that is looked for
    public static let removing = ".engine-update.removing"
    public static let lock = ".engine-update.lock"

    public let root: String
    /// Contents/SharedSupport: the engine, the prefix and the update folder
    public let support: Folder
    public let prefix: Folder
    public let driveC: Folder

    public static func open(_ environment: String) throws -> EnvironmentFolders {
        guard !environment.isEmpty else { throw RuntimeError("--environment is required", code: 2) }
        let root = FilePaths.real(environment) ?? environment
        guard let top = Folder.open(root) else { throw RuntimeError("no environment at \(environment)", code: 2) }
        var folder = top
        for name in ["Contents", "SharedSupport"] {
            guard let next = folder.folder(name) else {
                throw RuntimeError("\(folder.path)/\(name) is not a folder of this environment", code: 2)
            }
            folder = next
        }
        guard let prefix = folder.folder("prefix"), let driveC = prefix.folder("drive_c") else {
            throw RuntimeError("\(root) has no Windows prefix", code: 2)
        }
        return EnvironmentFolders(root: root, support: folder, prefix: prefix, driveC: driveC)
    }

    private init(root: String, support: Folder, prefix: Folder, driveC: Folder) {
        self.root = root
        self.support = support
        self.prefix = prefix
        self.driveC = driveC
    }

    public var enginePath: String { support.path + "/" + Self.engine }
    public var prefixPath: String { prefix.path }

    /// the update folder, which must be a real folder when it is there
    public func updateFolder() throws -> Folder? {
        switch support.status(Self.update).kind {
        case .missing: return nil
        case .directory:
            if let folder = support.folder(Self.update) { return folder }
            throw RuntimeError("cannot open \(support.path)/\(Self.update)", code: 2)
        default:
            throw EngineUpdateUnreadable("\(support.path)/\(Self.update) is not a folder")
        }
    }

    /// a folder inside the update folder, made when missing
    static func subfolder(_ name: String, in update: Folder) throws -> Folder {
        if !update.status(name).exists { try update.makeFolder(name) }
        guard update.status(name).kind == .directory, let folder = update.folder(name) else {
            throw EngineUpdateUnreadable("\(update.path)/\(name) is not a folder")
        }
        return folder
    }
}

/// The update's own record cannot be trusted: nothing is changed on its strength.
public struct EngineUpdateUnreadable: Error, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}
