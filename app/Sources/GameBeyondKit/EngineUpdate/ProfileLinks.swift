import Foundation
import GameBeyondSystem

/// Which of the Windows profile's folders are kept inside the prefix, and
/// whether the root drive Z: is there. Wine's prefix update links the profile
/// folders at the Mac's own again, as at creation, and may map Z: again; that
/// must not share the Mac's folders with a game that did not share them. Only
/// what is recorded is acted on: a folder from the fixed list in a profile
/// that exists, and Z: as GameBeyond itself sets it.
enum ProfileLinks {
    /// the Windows folder names GameBeyond's home access links (PROFILE_FOLDERS)
    static let folders = ["Desktop", "Documents", "Downloads", "Music", "Pictures", "Videos", "Templates"]
    static let rootDrive = "z:"
    static let rootTarget = "/"

    /// records, in the update folder, every profile folder that is a real
    /// folder and whether Z: is mapped at /
    static func record(_ folders: EnvironmentFolders, into update: Folder) throws {
        let record = try EnvironmentFolders.subfolder(UpdateEntry.profile, in: update)
        if let users = folders.driveC.folder("users") {
            for user in users.names() where user != "Public" && users.status(user).kind == .directory {
                guard let profile = users.folder(user) else { continue }
                let unshared = Self.folders.filter { profile.status($0).kind == .directory }
                guard !unshared.isEmpty else { continue }
                let marks = try EnvironmentFolders.subfolder(user, in: record)
                for name in unshared where !marks.status(name).exists { try marks.makeMarker(name) }
            }
        }
        if rootDriveMapped(folders), !update.status(UpdateEntry.rootDrive).exists {
            try update.makeMarker(UpdateEntry.rootDrive)
        }
    }

    /// puts back what was recorded: a recorded folder that is now a link
    /// becomes an empty folder again, and Z: is there only if it was
    static func restore(_ folders: EnvironmentFolders, from update: Folder) throws {
        if update.status(UpdateEntry.profile).kind == .directory, let record = update.folder(UpdateEntry.profile),
           let users = folders.driveC.folder("users") {
            for user in record.names() where record.status(user).kind == .directory && users.status(user).kind == .directory {
                guard let marks = record.folder(user), let profile = users.folder(user) else { continue }
                for name in marks.names() where Self.folders.contains(name) {
                    let kind = profile.status(name).kind
                    if kind == .symlink, !profile.remove(name) { throw RuntimeError.system("cannot unlink \(profile.path)/\(name)") }
                    if kind == .symlink || kind == .missing { try profile.makeFolder(name) }
                }
            }
        }
        guard let devices = folders.prefix.folder("dosdevices") else { return }
        let wanted = update.status(UpdateEntry.rootDrive).exists
        let mapped = devices.linkTarget(rootDrive) == rootTarget
        if wanted, !devices.status(rootDrive).exists {
            try devices.makeLink(rootDrive, to: rootTarget)
        } else if !wanted, mapped, !devices.remove(rootDrive) {
            throw RuntimeError.system("cannot unmap \(devices.path)/\(rootDrive)")
        }
    }

    private static func rootDriveMapped(_ folders: EnvironmentFolders) -> Bool {
        folders.prefix.folder("dosdevices")?.linkTarget(rootDrive) == rootTarget
    }
}
