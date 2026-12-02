import GameBeyondSystem

/// Repairs what a run killed outright left behind. Only regular files named
/// after one of the descriptor's DLLs, or this tool's temporary names for
/// them, in the prefix's held system folders, are touched.
enum RendererSweep {
    /// temporary files: a file moved aside whose place is empty goes back, any
    /// other is deleted; then a backup whose DLL is missing is the original a
    /// killed run had renamed, so it goes back too
    static func leftovers(_ layout: PrefixLayout, dllNames: Set<String>) {
        for folder in layout.systemFolders.map(\.folder) + [layout.rootFolder] {
            let inRoot = folder === layout.rootFolder
            for name in folder.names() {
                guard let (kind, target) = temporaryName(name, inRoot: inRoot, dllNames: dllNames),
                      folder.status(name).kind == .regular else { continue }
                if kind == "hold" && !folder.status(target).exists {
                    try? folder.rename(name, to: folder, target)
                } else {
                    folder.remove(name)
                }
            }
            guard !inRoot else { continue }
            for name in folder.names() where name.hasSuffix(RendererPlan.backupSuffix) {
                let dll = String(name.dropLast(RendererPlan.backupSuffix.count))
                guard isDLLFile(dll, dllNames), folder.status(name).kind == .regular,
                      !folder.status(dll).exists else { continue }
                try? folder.rename(name, to: folder, dll)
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
            for (directory, folder) in layout.systemFolders {
                let relative = "\(directory)/\(name).dll", file = "\(name).dll"
                guard !listed.contains(relative) else { continue }
                let backupName = file + RendererPlan.backupSuffix
                let current = folder.status(file), backup = folder.status(backupName)
                if backup.kind == .regular && backup.size > 0 && (current.kind == .regular || current.kind == .missing) {
                    do {
                        try folder.rename(backupName, to: folder, file, replacing: true)
                    } catch {
                        throw RuntimeError("could not restore \(relative)", code: 2)
                    }
                    out("  restored \(relative)")
                } else if current.kind == .regular, let hash = folder.hash(file), known.contains(hash) {
                    guard folder.remove(file) else { throw RuntimeError("could not delete \(relative)", code: 2) }
                    out("  deleted the unrecorded payload \(relative)")
                }
            }
        }
    }

    /// ("stage" or "hold", the name it stands for) for this tool's temporary names
    static func temporaryName(_ name: String, inRoot: Bool, dllNames: Set<String>) -> (String, String)? {
        let parts = name.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0].isEmpty, parts[1] == "gbe-stage" || parts[1] == "gbe-hold",
              !parts[2].isEmpty, parts[2].allSatisfy(\.isASCII), parts[2].allSatisfy(\.isNumber) else { return nil }
        let target = String(parts[3])
        let backup = target.hasSuffix(RendererPlan.backupSuffix)
        let valid = inRoot
            ? target == RendererReceipt.fileName
            : isDLLFile(backup ? String(target.dropLast(RendererPlan.backupSuffix.count)) : target, dllNames)
        return valid ? (parts[1] == "gbe-hold" ? "hold" : "stage", target) : nil
    }

    static func isDLLFile(_ name: String, _ dllNames: Set<String>) -> Bool {
        name.hasSuffix(".dll") && dllNames.contains(String(name.dropLast(4)))
    }
}
