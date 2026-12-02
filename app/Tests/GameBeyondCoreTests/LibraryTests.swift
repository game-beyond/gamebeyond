import Foundation
import GameBeyondCore
import TestHarness

/// Naming a new game, telling what runs, and what an environment's files say.
func testLibrary(_ t: inout Harness) {
    print("suggested names")
    let names: [(path: String, expected: String, why: String)] = [
        ("/d/openttd-15.3-windows-win64.exe", "Openttd", "drops the version and platform"),
        ("/d/Diablo II/Setup.exe", "Diablo II", "a file called setup takes its folder's name"),
        ("/d/2048Portable_2.2_English.paf.exe", "2048Portable", "a name may start with a number"),
        ("/Users/a/Downloads/setup_baldurs_gate_2_2.6.5.exe", "Baldurs Gate 2",
         "GOG's setup_ prefix goes, the sequel number stays, the version goes"),
        ("/Users/a/Downloads/setup_the_witcher_3_wild_hunt_4.04_(66118).exe",
         "The Witcher 3 Wild Hunt", "a number inside the name stays"),
        ("/Users/a/Downloads/Startopia.exe", "Startopia", "a word only starting with start is a name"),
        ("/Users/a/Downloads/Installshield_Fallout.exe", "Fallout", "an installer word leading the name goes"),
        ("/Users/a/Downloads/install_foo.exe", "Foo", "install_ goes like setup_"),
        ("/Users/a/Downloads/Half-Life 2.exe", "Half-Life 2", "keeps a hyphenated name and its number"),
        ("/Users/a/Downloads/Fallout 3 setup.exe", "Fallout 3", "a trailing setup ends the name"),
        ("/Users/a/Downloads/quake_1_0_6.exe", "Quake", "numbers in a row are a version"),
        ("/Users/a/Downloads/game_v2.exe", "Game", "v2 is a version"),
        ("/Users/a/Downloads/setup.exe", "", "never suggests Downloads"),
        ("/Users/a/Desktop/Install.exe", "", "never suggests Desktop"),
        ("/Users/a/Downloads/FTL.Setup.1.6.14.exe", "FTL", "dots separate words"),
        ("/Users/a/Downloads/Rayman.2.The.Great.Escape.exe", "Rayman 2 The Great Escape",
         "a dotted name keeps every word"),
        ("/Users/a/Downloads/GOG_Galaxy_2.0.exe", "GOG Galaxy", "a tag leading the name is its own"),
        ("/Users/a/Downloads/Windows 95 Games.exe", "Windows 95 Games",
         "windows is a tag only after the name"),
        ("/Users/a/Downloads/ゼルダ.exe", "", "no name the runtime could use is suggested"),
        ("/Users/a/Zelda/ゼルダ.exe", "Zelda", "then the folder's, when it can be used"),
        ("/Users/a/Downloads/SteamSetup.exe", "Steam", "a setup run onto the name goes"),
        ("/Users/a/Downloads/EpicInstaller-15.17.1.msi", "Epic", "so does an installer"),
    ]
    for name in names {
        t.expectEqual(EnvironmentIdentity.suggestedName(
            forInstaller: URL(fileURLWithPath: name.path)), name.expected, name.why)
    }

    print("new game names")
    let launchers = [GameClient(id: "epic", name: "Epic Games", state: .available),
                     GameClient(id: "steam", name: "Steam", state: .installed)]
    let problem = { (name: String, existing: Set<String>) in
        EnvironmentIdentity.problem(withName: name, launchers: launchers, existing: existing)
    }
    t.expect(problem("", []) == nil, "nothing typed is not yet a problem")
    t.expect(problem("Diablo II", []) == nil, "a new name is fine")
    t.expectEqual(problem("ゼルダ", []), .noLetters, "a name with no A-Z or 0-9 cannot name a folder")
    t.expectEqual(problem("/", []), .noLetters, "nor can punctuation alone")
    t.expectEqual(problem("Epic", []), .launcher("Epic Games"),
                  "a launcher's id is taken even before it is installed")
    t.expectEqual(problem("Steam", []), .taken, "an installed launcher is taken")
    t.expectEqual(problem("Diablo II", ["diablo-ii"]), .taken, "a game in the library is taken")
    t.expectEqual(EnvironmentIdentity.problem(withName: "Diablo II", launchers: launchers,
                                              existing: ["diablo-ii"], unfinished: ["diablo-ii"]),
                  .unfinished, "one that cannot be played says it can be removed")

    print("environment ids")
    let ids: [(name: String, expected: String, why: String)] = [
        (String(repeating: "a", count: 39) + " b", String(repeating: "a", count: 39),
         "a cut just after a separator leaves no trailing dash"),
        ("--Half--Life--", "half-life", "no dash leads or trails, runs become one"),
        ("ゼルダ", "", "nothing usable is nothing"),
        (String(repeating: "ab ", count: 20), String(repeating: "ab-", count: 13) + "a",
         "at most forty characters"),
    ]
    for id in ids {
        t.expectEqual(EnvironmentIdentity.identifier(for: id.name), id.expected, id.why)
    }

    print("stated failure reasons")
    t.expectEqual(CommandFailure.statedReason("Downloading...\nerror: No space left on device\n"),
                  "No space left on device", "reads the runtime's error line")
    t.expect(CommandFailure.statedReason("Running the installer...") == nil,
             "no error line, no stated reason")

    print("moved environment sessions")
    let root = "/Users/a/Library/Application Support/GameBeyond/Environments"
    t.expectEqual(
        EnvironmentSessions.runningIDs(
            inCommands: ["/Volumes/SSD/Games/steam.app/Contents/SharedSupport/gamebeyond-engine/bin/wineserver",
                         root + "/epic.app/Contents/SharedSupport/gamebeyond-engine/bin/wineserver"],
            environmentsRoot: root, moved: ["/Volumes/SSD/Games/steam.app": "steam"]),
        ["steam", "epic"], "a moved environment's server runs from its real folder")
    t.expect(
        EnvironmentSessions.runningIDs(
            inCommands: ["/Volumes/SSD/Games/other.app/Contents/SharedSupport/gamebeyond-engine/bin/wineserver"],
            environmentsRoot: root).isEmpty,
        "a server outside every known folder is no environment's")

    print("running titles")
    let rdr = #"C:\Program Files\Rockstar Games\Red Dead Redemption 2"#
    t.expect(RunningGame.isRunning(titleFolder: rdr, inCommands: [
        #"C:\Program Files\Rockstar Games\Red Dead Redemption 2\RDR2.exe -fullscreen"#]),
             "a process inside the title's folder is the title")
    t.expect(RunningGame.isRunning(titleFolder: rdr, inCommands: [
        #"c:\program files\rockstar games\red dead redemption 2\RDR2.EXE"#]),
             "Windows paths ignore case")
    t.expect(!RunningGame.isRunning(titleFolder: rdr, inCommands: [
        #"C:\Program Files\Rockstar Games\Launcher\Launcher.exe"#,
        #"C:\Program Files\Rockstar Games\Social Club\SocialClubHelper.exe"#]),
             "the launcher running is not its titles running")
    t.expect(!RunningGame.isRunning(titleFolder: rdr, inCommands: [
        #"C:\Program Files\Rockstar Games\Red Dead Redemption 2 Online\x.exe"#]),
             "a folder whose name only starts the same is another")
    t.expect(!RunningGame.isRunning(titleFolder: rdr, inCommands: [
        "/bin/zsh -c ls '" + rdr + #"\RDR2.exe'"#]),
             "a shell mentioning the path is not the game")

    t.expect(RunningGame.isRunning(titleFolder: rdr, inCommands: [
        #"C:\Program Files\Rockstar Games\Launcher\Launcher.exe -launchTitleInFolder "# + rdr + " VK_ICD=x"]),
             "the launcher starting the title counts, before the game's own process exists")
    t.expect(!RunningGame.isRunning(titleFolder: rdr, inCommands: [
        #"C:\Program Files\Rockstar Games\Launcher\Launcher.exe -launchTitleInFolder "# + rdr + "0"]),
             "but not the launcher starting a title whose folder only starts the same")

    print("rockstar registry")
    let registry = """
    [Software\\\\Wow6432Node\\\\Rockstar Games\\\\Grand Theft Auto V] 1795624384
    "Language"="en-US"
    [Software\\\\Wow6432Node\\\\Something Else] 1795624385
    "InstallFolder"="C:\\\\Program Files\\\\Something Else"
    [Software\\\\Wow6432Node\\\\Another] 1795624386
    """
    let kept = RockstarLibrary.relevantLines(of: registry)
    t.expect(RockstarLibrary.titles(inRegistry: kept).isEmpty,
             "another key's install folder is never a Rockstar title's")
    t.expect(!kept.contains("Language"), "keeps only what the titles are read from")
    t.expectEqual(
        RockstarLibrary.unixPath(forWindows: #"C:\Program Files\GTA V"#, wrapper: "/w.app"),
        "/w.app/Contents/drive_c/Program Files/GTA V", "C: is the environment's own drive")
    t.expectEqual(
        RockstarLibrary.unixPath(forWindows: #"D:\Games\GTA V"#, wrapper: "/w.app"),
        "/w.app/Contents/SharedSupport/prefix/dosdevices/d:/Games/GTA V",
        "another drive is what the prefix maps it to")
    t.expect(RockstarLibrary.unixPath(forWindows: "Games", wrapper: "/w.app") == nil,
             "a path with no drive is not guessed at")

    print("environment files")
    let fileManager = FileManager.default
    let temporary = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("gamebeyond-files-\(UUID().uuidString)").path
    defer { try? fileManager.removeItem(atPath: temporary) }
    do {
        let home = temporary + "/Environments"
        let elsewhere = temporary + "/Elsewhere/moved.app"
        try fileManager.createDirectory(atPath: home + "/local.app/Contents/SharedSupport/Logs",
                                        withIntermediateDirectories: true)
        try fileManager.createDirectory(atPath: elsewhere + "/Contents",
                                        withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["GameBeyond Launch Executable": "Games/game.exe",
                               "GameBeyond Disc Image": ""], format: .xml, options: 0)
        try plist.write(to: URL(fileURLWithPath: home + "/local.app/Contents/Info.plist"))
        try "boot\n".write(toFile: home + "/local.app/Contents/SharedSupport/Logs/Launch.log",
                           atomically: true, encoding: .utf8)
        try fileManager.createSymbolicLink(atPath: home + "/moved.app",
                                           withDestinationPath: elsewhere)
        try fileManager.createSymbolicLink(atPath: home + "/offline.app",
                                           withDestinationPath: "/Volumes/GameBeyondNoSuchDisk/offline.app")

        let local = EnvironmentFiles.read(wrapper: home + "/local.app")
        t.expect(!local.isMoved && local.connected, "an environment in place is not moved")
        t.expectEqual(local.launchExecutable, "Games/game.exe", "reads what a game starts from")
        t.expect(local.discImage == nil, "an empty disc image is none")
        t.expect(local.hasLogs, "sees a log with something in it")
        t.expect(local.freeBytes != nil, "measures the room left")

        let moved = EnvironmentFiles.read(wrapper: home + "/moved.app")
        t.expectEqual(moved.movedTo, elsewhere, "follows the link to its files")
        t.expect(moved.connected && moved.diskName == nil, "a folder on this Mac names no disk")
        t.expect(moved.launchExecutable == nil, "no record, nothing chosen")

        let offline = EnvironmentFiles.read(wrapper: home + "/offline.app")
        t.expect(!offline.connected, "an unplugged disk is not connected")
        t.expectEqual(offline.diskName, "GameBeyondNoSuchDisk", "still names the unplugged disk")
    } catch {
        t.expect(false, "environment files fixture failed: \(error)")
    }
    t.expectEqual(EnvironmentFiles.diskName(ofPath: "/Volumes/SSD/Games/steam.app"), "SSD",
                  "names an external disk from its path")
    t.expect(EnvironmentFiles.diskName(ofPath: "/Users/a/Games") == nil, "this Mac's disk has no name here")
}

/// The disks the status bar lists.
func testDisks(_ t: inout Harness) {
    print("disk space")
    let mac = DiskSpace(name: DiskSpace.thisMac, freeBytes: 100, totalBytes: 400)
    t.expectEqual(mac.usedFraction, 0.75, "used fraction")
    t.expectEqual(DiskSpace(name: "SSD").usedFraction, nil, "no sizes, no fraction")

    let unplugged = DiskSpace(name: "SSD", connected: false)
    let plugged = DiskSpace(name: "SSD", freeBytes: 5, totalBytes: 10)
    let list = DiskSpace.list(thisMac: mac, others: [unplugged, plugged,
                                                     DiskSpace(name: "Archive", connected: false)])
    t.expectEqual(list.map(\.name), [DiskSpace.thisMac, "Archive", "SSD"],
                  "this Mac first, then each disk once by name")
    t.expectEqual(list.last, plugged, "a connected reading wins")
    t.expectEqual(DiskSpace.list(thisMac: mac, others: [plugged, DiskSpace(name: "SSD")]).last,
                  plugged, "a reading with sizes wins")
    t.expectEqual(DiskSpace.list(thisMac: mac, others: []).count, 1, "this Mac alone")
}
