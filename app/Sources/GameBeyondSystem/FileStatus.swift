import Darwin

public enum FileKind: Equatable, Sendable {
    case missing, regular, directory, symlink, other
}

/// What `lstat` says about a path: a link is reported as itself, never followed.
public struct FileStatus: Equatable, Sendable {
    public let kind: FileKind
    public let size: Int64
    public let mode: mode_t

    public init(_ path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            self.init(kind: .missing, size: 0, mode: 0)
            return
        }
        self.init(info)
    }

    public init(_ info: stat) {
        let kind: FileKind
        switch info.st_mode & S_IFMT {
        case S_IFREG: kind = .regular
        case S_IFDIR: kind = .directory
        case S_IFLNK: kind = .symlink
        default: kind = .other
        }
        self.init(kind: kind, size: Int64(info.st_size), mode: info.st_mode & 0o7777)
    }

    public init(kind: FileKind, size: Int64 = 0, mode: mode_t = 0o644) {
        self.kind = kind
        self.size = size
        self.mode = mode
    }

    public var exists: Bool { kind != .missing }
}

public enum FilePaths {
    /// the physical path, every link resolved; nil when it does not exist
    public static func real(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    public static func parent(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "." }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }

    public static func name(_ path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }
}
