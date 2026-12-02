import Darwin
import Foundation
import GameBeyondSystem

/// Repairs what a run killed outright left behind. Only regular files with
/// this tool's own names, in the prefix's real system folders, are touched.
enum RendererSweep {
    static let systemDirectories = [PrefixLayout.system32, PrefixLayout.syswow64]

    /// temporary files: a file moved aside whose place is empty goes back, any
    /// other is deleted; then a backup whose DLL is missing is the original a
    /// killed run had renamed, so it goes back too
    static func leftovers(_ layout: PrefixLayout) {
        for directory in systemDirectories + [""] {
            let folder = directory.isEmpty ? layout.root : layout.path(directory)
            guard FileStatus(folder).kind == .directory else { continue }
            for name in names(in: folder) {
                guard let (kind, target) = temporaryName(name, inRoot: directory.isEmpty),
                      FileStatus(folder + "/" + name).kind == .regular else { continue }
                let path = folder + "/" + name
                if kind == "hold" && !FileStatus(folder + "/" + target).exists {
                    try? Rename.exclusive(path, folder + "/" + target)
                } else {
                    unlink(path)
                }
            }
            guard !directory.isEmpty else { continue }
            for name in names(in: folder) where name.hasSuffix(".dll" + RendererPlan.backupSuffix) {
                let dll = String(name.dropLast(RendererPlan.backupSuffix.count))
                guard isDLLFile(dll), FileStatus(folder + "/" + name).kind == .regular,
                      !FileStatus(folder + "/" + dll).exists else { continue }
                try? Rename.exclusive(folder + "/" + name, folder + "/" + dll)
            }
        }
    }

    /// a renderer DLL the receipt does not list was left by a run killed
    /// before its commit, or is what reset clears: its backup goes back over
    /// it, or it is deleted if it is one of this engine's payloads
    static func unrecorded(_ layout: PrefixLayout, receipt: RendererReceipt, descriptor: RendererDescriptor,
                           out: (String) -> Void) throws {
        let listed = Set(receipt.entries.flatMap(\.files).map(\.path))
        let known = descriptor.knownHashes()
        for name in descriptor.dllNames() {
            for directory in systemDirectories where layout.hasDirectory(directory) {
                let relative = "\(directory)/\(name).dll"
                guard !listed.contains(relative) else { continue }
                let path = layout.path(relative)
                let current = FileStatus(path), backup = FileStatus(path + RendererPlan.backupSuffix)
                if backup.kind == .regular && backup.size > 0 && (current.kind == .regular || current.kind == .missing) {
                    do {
                        try Rename.replacing(path + RendererPlan.backupSuffix, path)
                    } catch {
                        throw RuntimeError("could not restore \(relative)", code: 2)
                    }
                    out("  restored \(relative)")
                } else if current.kind == .regular, let hash = SHA256File.hash(path), known.contains(hash) {
                    guard unlink(path) == 0 else { throw RuntimeError("could not delete \(relative)", code: 2) }
                    out("  deleted the unrecorded payload \(relative)")
                }
            }
        }
    }

    /// (".gbe-stage" or ".gbe-hold" kind, the name it stands for) for this tool's temporary names
    static func temporaryName(_ name: String, inRoot: Bool) -> (String, String)? {
        let parts = name.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0].isEmpty, parts[1] == "gbe-stage" || parts[1] == "gbe-hold",
              !parts[2].isEmpty, parts[2].allSatisfy(\.isASCII), parts[2].allSatisfy(\.isNumber) else { return nil }
        let target = String(parts[3])
        let valid = inRoot
            ? target == RendererReceipt.fileName
            : isDLLFile(target) || (target.hasSuffix(RendererPlan.backupSuffix)
                && isDLLFile(String(target.dropLast(RendererPlan.backupSuffix.count))))
        return valid ? (parts[1] == "gbe-hold" ? "hold" : "stage", target) : nil
    }

    static func isDLLFile(_ name: String) -> Bool {
        name.hasSuffix(".dll") && RendererDescriptor.isDLLName(String(name.dropLast(4)))
    }

    private static func names(in folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
    }
}
