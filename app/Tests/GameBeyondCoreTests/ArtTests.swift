import Foundation
import GameBeyondCore
import TestHarness

/// A launcher title's program, Steam store matching, and what Home says
/// about unplugged disks.
func testArt(_ t: inout Harness) {
    print("rockstar title programs")
    let registry = #"""
    [Software\\Wow6432Node\\Rockstar Games\\Red Dead Redemption 2] 1795624384
    "InstallFolder"="C:\\Program Files\\Rockstar Games\\Red Dead Redemption 2"
    [Software\\Wow6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Rockstar Games Red Dead Redemption 2] 1795624390
    "DisplayName"="Red Dead Redemption 2"
    "DisplayIcon"="\"C:\\Program Files\\Rockstar Games\\Red Dead Redemption 2\\RDR2.exe\",0"
    "InstallLocation"="c:\\program files\\rockstar games\\red dead redemption 2\\"
    [Software\\Wow6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Rockstar Games Launcher] 1795624391
    "DisplayIcon"=str(2):"C:\\Program Files\\Rockstar Games\\Launcher\\Launcher.exe,0"
    "InstallLocation"="C:\\Program Files\\Rockstar Games\\Launcher"
    [Software\\Wow6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Readme] 1795624392
    "DisplayIcon"="C:\\Program Files\\Readme\\readme.ico"
    "InstallLocation"="C:\\Program Files\\Readme"
    [Software\\Wow6432Node\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\No Location] 1795624393
    "DisplayIcon"="C:\\Program Files\\Elsewhere\\game.exe"
    [Software\\Wow6432Node\\Something Else] 1795624394
    "InstallLocation"="C:\\Program Files\\Elsewhere"
    "InstallFolder"="C:\\Program Files\\Something Else"
    """#
    let kept = RockstarLibrary.relevantLines(of: registry)
    t.expect(!kept.contains("DisplayName"), "keeps only what titles and programs are read from")
    t.expectEqual(RockstarLibrary.titles(inRegistry: kept).map(\.name), ["Red Dead Redemption 2"],
                  "an uninstall record's lines are never a title's")
    let programs = RockstarLibrary.programs(inRegistry: kept)
    t.expectEqual(
        programs[RockstarLibrary.folderKey(#"C:\Program Files\Rockstar Games\Red Dead Redemption 2"#)],
        #"C:\Program Files\Rockstar Games\Red Dead Redemption 2\RDR2.exe"#,
        "a quoted DisplayIcon with an index, tied by InstallLocation whatever its case")
    t.expectEqual(programs[RockstarLibrary.folderKey(#"C:\Program Files\Rockstar Games\Launcher"#)],
                  #"C:\Program Files\Rockstar Games\Launcher\Launcher.exe"#,
                  "an unquoted one, written as an expandable string")
    t.expect(programs[RockstarLibrary.folderKey(#"C:\Program Files\Readme"#)] == nil,
             "an icon file is no program")
    t.expect(programs[RockstarLibrary.folderKey(#"C:\Program Files\Elsewhere"#)] == nil,
             "a record with no location ties to nothing, not to the next key's")
    t.expectEqual(programs.count, 2, "nothing else is read as a program")

    let fileManager = FileManager.default
    let wrapper = NSTemporaryDirectory() + "gamebeyond-rockstar-\(UUID().uuidString).app"
    defer { try? fileManager.removeItem(atPath: wrapper) }
    do {
        let folder = wrapper + "/Contents/drive_c/Games/GTA V"
        try fileManager.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data(count: 10).write(to: URL(fileURLWithPath: folder + "/PlayGTAV.exe"))
        try Data(count: 500).write(to: URL(fileURLWithPath: folder + "/GTA5.exe"))
        try Data(count: 900).write(to: URL(fileURLWithPath: folder + "/data.rpf"))
        t.expectEqual(RockstarLibrary.program(forTitle: #"C:\Games\GTA V"#, wrapper: wrapper),
                      #"C:\Games\GTA V\GTA5.exe"#,
                      "with no record, the largest program directly in the title's folder")
        t.expect(RockstarLibrary.program(forTitle: #"C:\Games\Missing"#, wrapper: wrapper) == nil,
                 "a folder with no program has none")
    } catch {
        t.expect(false, "rockstar fixture failed: \(error)")
    }

    print("store art matching")
    let search = Data(#"""
    {"total":3,"items":[{"type":"app","name":"Red Dead Redemption 2","id":1174180},
    {"type":"app","name":"Deadrock Redemption 2","id":2000001},{"type":"sub","name":"Bundle","id":5}]}
    """#.utf8)
    let found = StoreArt.items(inSearch: search)
    t.expectEqual(found.map(\.id), [1174180, 2000001, 5], "reads the store's search")
    t.expect(StoreArt.items(inSearch: Data("<html>".utf8)).isEmpty, "anything else is no items")

    let assets = Data(#"{"response":{"store_items":[{"assets":{"asset_url_format":"steam/apps/3280350/${FILENAME}?t=1","library_capsule":"9b52/library_capsule.jpg","library_hero":"972e/library_hero.jpg","last_modified":1774022345}}]}}"#.utf8)
    t.expectEqual(StoreArt.imageURL(.cover, inAssets: assets)?.absoluteString,
                  "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/3280350/9b52/library_capsule.jpg?t=1",
                  "a newer game's cover is where the store says it is")
    t.expectEqual(StoreArt.imageURL(.banner, inAssets: assets)?.absoluteString,
                  "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/3280350/972e/library_hero.jpg?t=1",
                  "and its banner")
    t.expect(StoreArt.imageURL(.cover, inAssets: Data(#"{"response":{}}"#.utf8)) == nil,
             "an answer naming no image is none")
    t.expect(StoreArt.assetsURL(appID: "3280350")?.absoluteString.contains("3280350") == true
             && StoreArt.assetsURL(appID: "1;2") == nil, "asked for by app id, digits only")

    let item = { (id: Int, name: String) in StoreArt.Item(id: id, name: name) }
    let cases: [(name: String, items: [StoreArt.Item], expected: String?, why: String)] = [
        ("Red Dead Redemption 2", found, "1174180", "the same name, not the fuzzy first hit"),
        ("Red Dead Redemption 2", [item(2, "Deadrock Redemption 2")], nil,
         "no confident match is no cover"),
        ("Deadrock Redemption 2", found, "2000001", "whichever hit is the same game"),
        ("grand theft auto: san andreas™", [item(12120, "Grand Theft Auto: San Andreas")],
         "12120", "ignores case, punctuation and ™"),
        ("Pokemon Puzzle", [item(4, "Pokémon® Puzzle")], "4", "and accents and ®"),
        ("Baldurs Gate 2", [item(257350, "Baldur's Gate II: Enhanced Edition")], "257350",
         "an edition aside, and Roman numerals as digits"),
        ("Mega Man X", [item(9, "Mega Man 10")], nil, "a single letter is not a numeral"),
        ("Portal 2", [item(1, "Portal 2 Demo"), item(620, "Portal 2")], "620",
         "the game before its demo"),
        ("Portal 2", [item(1, "Portal 2 Demo")], "1", "a demo when it is all there is"),
        ("Grand Theft Auto V", [item(3, "Grand Theft Auto V Demo"),
                                item(271590, "Grand Theft Auto V Legacy"),
                                item(3240220, "Grand Theft Auto V Enhanced")], "271590",
         "an edition before a demo"),
        ("Diablo II Definitive Edition", [item(7, "Diablo II")], "7",
         "the game's own edition word goes too"),
        ("Tom & Jerry", [item(8, "Tom and Jerry")], "8", "& is and"),
        ("DEATH STRANDING 2", [item(3280350, "DEATH STRANDING 2: ON THE BEACH"),
                               item(3669170, "DEATH STRANDING 2: ON THE BEACH - Upgrade to Digital Deluxe Edition")],
         "3280350", "a title without its subtitle, and not what is sold beside it"),
        ("Assassin's Creed", [item(21, "Assassin's Creed: Origins"), item(22, "Assassin's Creed: Odyssey")],
         nil, "a series' several subtitles pick none"),
        ("Red Dead Redemption", [item(1174180, "Red Dead Redemption 2")], nil,
         "a sequel is not a subtitle"),
        ("Halo Remastered", [item(10, "Halo"), item(11, "Halo Remastered")], "11",
         "the remaster's own name before the plain game listed first"),
        ("Halo: Remastered™", [item(10, "Halo"), item(11, "HALO REMASTERED")], "11",
         "the same name however written"),
        ("Halo", [item(11, "Halo Remastered"), item(10, "Halo")], "10",
         "and the plain game before its remaster"),
        ("Halo Remastered", [item(10, "Halo"), item(12, "Halo Demo")], "10",
         "with no remaster listed, the plain game still"),
        ("Bundle", found, nil, "only an app is a game"),
        ("", found, nil, "no name, no search"),
    ]
    for test in cases {
        t.expectEqual(StoreArt.match(for: test.name, in: test.items), test.expected, test.why)
    }
    t.expectEqual(StoreArt.searchURL(for: "Tom & Jerry™")?.absoluteString,
                  "https://store.steampowered.com/api/storesearch/?term=Tom%20%26%20Jerry&cc=us&l=en",
                  "the name is encoded, & included")
    t.expectEqual(StoreArt.imageURL(appID: "1174180", .banner)?.absoluteString,
                  "https://cdn.cloudflare.steamstatic.com/steam/apps/1174180/library_hero.jpg",
                  "a banner by app id")
    t.expect(StoreArt.imageURL(appID: "../x", .cover) == nil, "an app id is digits only")
    t.expectEqual(StoreArt.key(forName: "Red Dead Redemption 2"),
                  StoreArt.key(forName: "red dead redemption 2™"), "one key per game, however written")
    t.expect(StoreArt.key(forName: "Diablo") != StoreArt.key(forName: "Diablo 2"),
             "different games, different keys")
    t.expect(StoreArt.key(forName: "ゼルダ")?.hasPrefix("ゼルダ") == false,
             "a key is a plain file name")
    let now = Date()
    t.expect(!StoreArt.shouldRetry(missRecordedAt: now.addingTimeInterval(-86_400), now: now),
             "a miss is believed for a day")
    t.expect(StoreArt.shouldRetry(missRecordedAt: now.addingTimeInterval(-8 * 86_400), now: now),
             "and asked about again after a week")

    print("title icons")
    let outcome = TitleIconRequests.Outcome.init(code:output:)
    t.expectEqual(outcome(0, "Extracting\n/tmp/icon.png"), .icon("/tmp/icon.png"), "a path is an icon")
    t.expectEqual(outcome(0, ""), .none, "nothing printed is no icon")
    t.expectEqual(outcome(9, ""), .failed, "a kill on timeout failed")
    t.expectEqual(outcome(1, "/tmp/icon.png"), .failed, "so does any other exit")
    t.expectEqual(outcome(75, ""), .failed, "a program that could not be read is asked again")

    var icons = TitleIconRequests()
    let first = icons.start("rockstar:GTA", program: "/game.exe")
    t.expect(first != nil, "a title's icon is asked for")
    t.expect(icons.start("rockstar:GTA", program: "/game.exe") == nil, "not twice at once")
    t.expect(!icons.finish("rockstar:GTA", number: first ?? 0, .failed), "a failure shows nothing")
    let second = icons.start("rockstar:GTA", program: "/game.exe")
    t.expect(second != nil, "and is asked again on a later reading")
    _ = icons.finish("rockstar:GTA", number: second ?? 0, .failed)
    let third = icons.start("rockstar:GTA", program: "/game.exe")
    _ = icons.finish("rockstar:GTA", number: third ?? 0, .failed)
    t.expect(icons.start("rockstar:GTA", program: "/game.exe") == nil,
             "but only \(TitleIconRequests.attempts) times")

    let none = icons.start("rockstar:RDR", program: "/rdr.exe") ?? 0
    t.expect(icons.finish("rockstar:RDR", number: none, .none), "no icon is an answer")
    t.expect(icons.start("rockstar:RDR", program: "/rdr.exe") == nil, "and is not asked again")

    let old = icons.start("rockstar:MP", program: "/old.exe") ?? 0
    let new = icons.start("rockstar:MP", program: "/new.exe") ?? 0
    t.expect(new != 0 && new != old, "a changed program is asked about at once")
    t.expect(!icons.finish("rockstar:MP", number: old, .icon("/old.png")),
             "the older request finishing last does not win")
    t.expect(icons.finish("rockstar:MP", number: new, .icon("/new.png")), "the newer one does")

    let beforeChange = icons.start("rockstar:LA", program: "/la.exe") ?? 0
    icons.forget(environment: "rockstar")
    t.expect(!icons.finish("rockstar:LA", number: beforeChange, .icon("/la.png")),
             "an answer from before the registry changed is dropped")
    t.expect(icons.start("rockstar:RDR", program: "/rdr.exe") != nil,
             "and every title is asked about again")
    t.expect(icons.start("steam:RDR", program: "/rdr.exe") != nil, "per environment")

    print("unplugged disks")
    let status = { (state: GameClient.State, installing: Bool, running: Bool,
                    busy: String?) in
        SidebarStatus.resolve(name: "Steam", state: state, installing: installing,
                              running: running, busyLabel: busy, progress: nil, disk: "SSD")
    }
    t.expectEqual(status(.installed, false, true, "Stopping Steam"),
                  .working("Stopping…", progress: nil), "work outranks running, name dropped")
    t.expectEqual(status(.installed, false, false, "Starting Dishonored").text,
                  "Starting Dishonored…", "another name stays")
    t.expectEqual(status(.available, true, false, nil).text, "Installing…", "installing")
    t.expectEqual(status(.installed, false, true, nil), .running, "running")
    t.expectEqual(status(.incomplete, false, true, nil), .running, "running outranks attention")
    t.expectEqual(status(.incomplete, false, false, nil), .needsAttention, "needs attention")
    t.expectEqual(status(.offline, false, false, nil).text, "SSD not connected", "offline")
    t.expect(status(.installed, false, false, nil).text == nil, "idle says nothing")
    t.expectEqual(UnpluggedDisks.names(["SSD", nil, "SSD"]), ["SSD", "A disk"],
                  "each disk once, a nameless one too")
    t.expectEqual(UnpluggedDisks.notConnected(["SSD"]), "SSD is not connected", "one disk")
    t.expectEqual(UnpluggedDisks.notConnected(["SSD", "Backup", "Old"]),
                  "SSD, Backup and Old are not connected", "several")
    t.expect(UnpluggedDisks.notConnected([]) == nil, "none, nothing to say")
    t.expectEqual(UnpluggedDisks.connectToSee(["SSD"]),
                  "Connect it to see the games kept on it.", "says what to do")

    print("reading")
    t.expect(ProgressLine.endsCancellation("Removing the old copy..."),
             "a move removing its old copy is past cancelling")
    t.expect(!ProgressLine.endsCancellation("Copying 40%"), "a copy is not")
    t.expect(ReadingBudget.piece > ReadingBudget.command,
             "a piece is taken as stuck only after its command was killed")
    let connected = EnvironmentFiles(connected: true)
    t.expect(EnvironmentStatus.keepsPreviousDetails(answered: false, files: connected),
             "a status too slow to answer keeps the page of a game that is there")
    t.expect(!EnvironmentStatus.keepsPreviousDetails(answered: true, files: connected),
             "one that answered with nothing clears it")
    t.expect(!EnvironmentStatus.keepsPreviousDetails(
        answered: false, files: EnvironmentFiles(connected: false)), "so does an unplugged disk")
    t.expect(!EnvironmentStatus.keepsPreviousDetails(answered: false, files: nil),
             "and a game not there")
    t.expect(EnvironmentStatus.keepsPreviousDetails(answered: false, files: nil, filesRead: false),
             "files stuck with nothing read before are not a game not there")
    t.expect(!EnvironmentStatus.keepsPreviousDetails(answered: true, files: nil, filesRead: false),
             "a status that answered still decides")

    print("install outcome")
    let judge = InstallOutcome.judge
    t.expectEqual(judge(.installed, true, 0, ""), .installed, "installed by its state")
    t.expectEqual(judge(.available, true, 0, ""), .notInstalled,
                  "a clean exit with nothing installed is not installed")
    t.expectEqual(judge(.incomplete, true, 0, ""), .unfinished, "an interrupted install")
    t.expectEqual(judge(.incomplete, true, 1, "error: disk full"), .stated("disk full"),
                  "a stated reason beats did not finish")
    t.expectEqual(judge(.available, false, 0, ""), .installed,
                  "an unanswered catalogue's old state is not believed; the exit is")
    t.expectEqual(judge(.available, false, 1, "error: disk full"), .stated("disk full"),
                  "and a failed exit says why")
    t.expectEqual(judge(.installed, false, 1, ""), .notInstalled, "or that it was not installed")
}
