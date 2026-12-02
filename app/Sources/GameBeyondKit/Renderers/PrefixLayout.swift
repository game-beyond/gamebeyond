import Foundation
import GameBeyondSystem

/// A Wine prefix held open: its root and its system folders are opened once,
/// each refused if it is a link, and every later file operation is relative
/// to those handles. `root` is the prefix's physical path, for messages.
public final class PrefixLayout {
    public static let system32 = "drive_c/windows/system32"
    public static let syswow64 = "drive_c/windows/syswow64"

    public let root: String
    public let rootFolder: Folder
    public let system32: Folder?
    public let syswow64: Folder?
    /// a win32-only prefix is marked by `#arch=win32` in system.reg; Wine still
    /// creates an empty syswow64 there, so that folder proves nothing
    public let isWin32: Bool

    /// refuses a missing prefix and any folder on the way to a system folder
    /// that is a link
    public static func open(_ given: String) throws -> PrefixLayout {
        guard !given.isEmpty else { throw RuntimeError("--prefix is required", code: 2) }
        let root = FilePaths.real(given) ?? given
        guard let rootFolder = Folder.open(root) else { throw RuntimeError("not a Wine prefix: \(root)", code: 2) }
        var folder = rootFolder
        var relative = ""
        for name in ["drive_c", "windows"] {
            relative += relative.isEmpty ? name : "/" + name
            folder = try step(folder, name, relative, root: root, required: true)!
        }
        return PrefixLayout(root: root, rootFolder: rootFolder,
                            system32: try step(folder, "system32", Self.system32, root: root, required: false),
                            syswow64: try step(folder, "syswow64", Self.syswow64, root: root, required: false))
    }

    private static func step(_ parent: Folder, _ name: String, _ relative: String, root: String,
                             required: Bool) throws -> Folder? {
        switch parent.status(name).kind {
        case .directory:
            if let folder = parent.folder(name) { return folder }
        case .missing where !required:
            return nil
        case .missing, .regular:
            if required { throw RuntimeError("not a Wine prefix: \(root)", code: 2) }
        case .symlink, .other:
            break
        }
        throw RuntimeError("refusing: \(relative) leads outside the prefix", code: 2)
    }

    init(root: String, rootFolder: Folder, system32: Folder?, syswow64: Folder?) {
        self.root = root
        self.rootFolder = rootFolder
        self.system32 = system32
        self.syswow64 = syswow64
        let marker = Array("#arch=win32".utf8)
        isWin32 = rootFolder.read("system.reg", limit: 256 << 20)
            .map { $0.split(separator: UInt8(ascii: "\n")).contains { Array($0) == marker } } ?? false
    }

    /// the held folder for a prefix-relative system folder, the root for ""
    public func folder(_ relative: String) -> Folder? {
        switch relative {
        case "": return rootFolder
        case Self.system32: return system32
        case Self.syswow64: return syswow64
        default: return nil
        }
    }

    /// the held folder and the file name for a path directly in one of them
    public func locate(_ relative: String) -> (folder: Folder, name: String)? {
        let parent = relative.contains("/") ? FilePaths.parent(relative) : ""
        return folder(parent).map { ($0, FilePaths.name(relative)) }
    }

    public func path(_ relative: String) -> String {
        root + "/" + relative
    }

    /// where a bitness's modules live, relative to the prefix: under new-WoW64
    /// a win64 prefix keeps 32-bit modules in syswow64
    public func systemDirectory(bits: Int) -> String {
        bits == 32 && !isWin32 && syswow64 != nil ? Self.syswow64 : Self.system32
    }

    /// a win32-only prefix hosts no 64-bit modules
    public var hostedBits: [Int] {
        guard system32 != nil else { return [] }
        return isWin32 ? [32] : [32, 64]
    }

    /// the system folders held, with their prefix-relative names
    public var systemFolders: [(relative: String, folder: Folder)] {
        [(Self.system32, system32), (Self.syswow64, syswow64)].compactMap { relative, folder in
            folder.map { (relative, $0) }
        }
    }
}
