import Foundation
import GameBeyondSystem

/// A Wine prefix by its one physical path, with its system folders checked
/// to be real folders inside it.
public struct PrefixLayout: Sendable {
    public static let system32 = "drive_c/windows/system32"
    public static let syswow64 = "drive_c/windows/syswow64"

    public let root: String

    /// refuses a missing prefix and a system folder reached through a link
    public static func open(_ given: String) throws -> PrefixLayout {
        guard !given.isEmpty else { throw RuntimeError("--prefix is required", code: 2) }
        var isDirectory: ObjCBool = false
        let root = FileManager.default.fileExists(atPath: given, isDirectory: &isDirectory) && isDirectory.boolValue
            ? FilePaths.real(given) ?? given : given
        guard FileManager.default.fileExists(atPath: root + "/drive_c/windows", isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw RuntimeError("not a Wine prefix: \(root)", code: 2)
        }
        for relative in ["drive_c/windows", system32, syswow64] {
            let path = root + "/" + relative
            guard FileStatus(path).exists else { continue }
            guard FilePaths.real(path) == path else {
                throw RuntimeError("refusing: \(relative) leads outside the prefix", code: 2)
            }
        }
        return PrefixLayout(root: root)
    }

    /// a win32-only prefix is marked by `#arch=win32` in system.reg; Wine still
    /// creates an empty syswow64 there, so that folder proves nothing
    public let isWin32: Bool

    public init(root: String) {
        self.root = root
        let marker = Array("#arch=win32".utf8)
        isWin32 = RegularFile.read(root + "/system.reg", limit: 256 << 20)
            .map { $0.split(separator: UInt8(ascii: "\n")).contains { Array($0) == marker } } ?? false
    }

    public func path(_ relative: String) -> String {
        root + "/" + relative
    }

    /// where a bitness's modules live, relative to the prefix: under new-WoW64
    /// a win64 prefix keeps 32-bit modules in syswow64
    public func systemDirectory(bits: Int) -> String {
        bits == 32 && !isWin32 && FileStatus(path(Self.syswow64)).kind == .directory ? Self.syswow64 : Self.system32
    }

    /// a win32-only prefix hosts no 64-bit modules
    public var hostedBits: [Int] {
        guard FileStatus(path(Self.system32)).kind == .directory else { return [] }
        return isWin32 ? [32] : [32, 64]
    }

    /// a real folder, never one reached through a link
    public func hasDirectory(_ relative: String) -> Bool {
        FileStatus(path(relative)).kind == .directory
    }

    /// the prefix-relative form of a path inside it, the prefix itself as is
    public func relative(_ path: String) -> String {
        path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
    }
}
