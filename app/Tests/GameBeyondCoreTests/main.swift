import Foundation
import GameBeyondCore

var t = Harness()

// MARK: - Installation root discovery

print("installation root discovery")

/// Builds `<root>/bin/gamebeyond` and `<root>/app/build/GameBeyond.app`.
func makeInstallation() throws -> (temporary: URL, root: URL, bundle: URL) {
    let fm = FileManager.default
    let temporary = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("gamebeyond-tests-\(UUID().uuidString)")
    let root = temporary.appendingPathComponent("GameBeyond")
    let bin = root.appendingPathComponent("bin")
    let bundle = root.appendingPathComponent("app/build/GameBeyond.app")
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
    let manager = bin.appendingPathComponent("gamebeyond")
    try "#!/bin/bash\n".write(to: manager, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: manager.path)
    return (temporary, root.resolvingSymlinksInPath(), bundle)
}

do {
    let (temporary, root, bundle) = try makeInstallation()
    defer { try? FileManager.default.removeItem(at: temporary) }

    t.expectEqual(GameBeyondPaths.resolveRoot(from: bundle), root.path,
                  "finds the root by walking up from the bundle")

    // /Applications/GameBeyond.app is a symbolic link, which a search that did
    // not resolve links first would get wrong.
    let link = temporary.appendingPathComponent("GameBeyond.app")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: bundle)
    t.expectEqual(GameBeyondPaths.resolveRoot(from: link), root.path,
                  "finds the root through a symbolic link")

    t.expectEqual(
        GameBeyondPaths.resolveRoot(from: bundle,
                                    environment: ["GAMEBEYOND_ROOT": "/somewhere/else"]),
        "/somewhere/else", "GAMEBEYOND_ROOT overrides the search")
    t.expectEqual(
        GameBeyondPaths.resolveRoot(from: bundle, environment: ["GAMEBEYOND_ROOT": ""]),
        root.path, "an empty override is ignored")

    // app/bin holds the build scripts but no runtime command, so the search
    // must not stop one level early.
    let appBin = root.appendingPathComponent("app/bin")
    try FileManager.default.createDirectory(at: appBin, withIntermediateDirectories: true)
    try "x".write(to: appBin.appendingPathComponent("build-app"),
                  atomically: true, encoding: .utf8)
    t.expectEqual(GameBeyondPaths.resolveRoot(from: bundle), root.path,
                  "does not stop at the app's own bin directory")
} catch {
    t.expect(false, "installation fixture failed: \(error)")
}

do {
    let temporary = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("gamebeyond-stray-\(UUID().uuidString)")
    let stray = temporary.appendingPathComponent("elsewhere/Some.app")
    try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    t.expect(GameBeyondPaths.isRuntimeRoot(GameBeyondPaths.resolveRoot(from: stray)) == false,
             "a bundle outside any installation reports no runtime")
} catch {
    t.expect(false, "stray fixture failed: \(error)")
}

// deletingLastPathComponent() is a no-op at "/", so the walk needs a
// fixed-point guard or it spins.
t.expect(
    GameBeyondPaths.isRuntimeRoot(
        GameBeyondPaths.resolveRoot(from: URL(fileURLWithPath: "/"))) == false,
    "a bundle at the filesystem root terminates")

// A built bundle carries its own runtime, which must win over any checkout the
// bundle happens to be sitting inside, and must make a copied app self-contained.
do {
    let (temporary, root, bundle) = try makeInstallation()
    defer { try? FileManager.default.removeItem(at: temporary) }
    let bundled = bundle.appendingPathComponent("Contents/Resources/runtime")
    let bundledBin = bundled.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bundledBin, withIntermediateDirectories: true)
    let manager = bundledBin.appendingPathComponent("gamebeyond")
    try "#!/bin/bash\n".write(to: manager, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: manager.path)

    t.expectEqual(GameBeyondPaths.resolveRoot(from: bundle, bundledRuntime: bundled),
                  bundled.path, "a bundled runtime wins over the surrounding checkout")
    t.expectEqual(
        GameBeyondPaths.resolveRoot(
            from: bundle, bundledRuntime: bundled,
            environment: ["GAMEBEYOND_ROOT": "/elsewhere"]),
        "/elsewhere", "GAMEBEYOND_ROOT still overrides a bundled runtime")
    t.expectEqual(
        GameBeyondPaths.resolveRoot(
            from: bundle,
            bundledRuntime: bundle.appendingPathComponent("Contents/Resources/absent")),
        root.path, "an incomplete bundle falls back to the checkout")
} catch {
    t.expect(false, "bundled runtime fixture failed: \(error)")
}

// The wrapper is generated state, not part of the installation. An installed
// bundle carries the runtime inside itself, so deriving the wrapper from the
// installation root put it inside the .app and reported "Steam is not
// installed" against a working environment.
print("wrapper location")
do {
    let fm = FileManager.default
    let temporary = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("gamebeyond-wrapper-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: temporary) }
    let home = temporary.appendingPathComponent("home")
    let data = home.appendingPathComponent("Library/Application Support/GameBeyond/Environments")
    let checkout = temporary.appendingPathComponent("checkout")
    try fm.createDirectory(at: temporary, withIntermediateDirectories: true)

    func wrapperPath() -> String {
        WrapperLocation.wrapper(environment: [:], home: home.path)
    }

    // The data directory is where `create` puts it, and the only place looked
    // at: locations earlier versions used are no longer consulted, because
    // nothing there can be run.
    t.expectEqual(wrapperPath(), data.path + "/steam.app",
                  "resolves to the data directory")

    // A wrapper left in a checkout by an earlier version is not adopted.
    let legacy = checkout.appendingPathComponent("build/GameBeyond.app")
    try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
    t.expectEqual(wrapperPath(), data.path + "/steam.app",
                  "ignores a wrapper left in a checkout")

    let created = data.appendingPathComponent("steam.app")
    try fm.createDirectory(at: created, withIntermediateDirectories: true)
    t.expectEqual(wrapperPath(), created.path, "still the data directory once populated")

    let elsewhere = temporary.appendingPathComponent("external")
    try fm.createDirectory(at: elsewhere.appendingPathComponent("Environments/steam.app"),
                           withIntermediateDirectories: true)
    t.expectEqual(
        WrapperLocation.wrapper(environment: ["GAMEBEYOND_DATA": elsewhere.path],
                                home: home.path),
        elsewhere.path + "/Environments/steam.app", "GAMEBEYOND_DATA overrides the default")
} catch {
    t.expect(false, "wrapper fixture failed: \(error)")
}

// Quitting stops the environment, so the app must recognise a running game
// before closing it. These are real command lines Wine reports.
print("environment session detection")
let environmentRoot = "/Users/test/Library/Application Support/GameBeyond/Environments"
let sessionCommands = [
    environmentRoot + "/steam.app/Contents/SharedSupport/wine/bin/wineserver",
    environmentRoot + "/nfu2.app/Contents/SharedSupport/wine/bin/wineserver -p0",
    environmentRoot + "/nfsmw.app/Contents/SharedSupport/gamebeyond-engine/bin/wineserver",
    "C:\\Program Files (x86)\\EA GAMES\\SPEED2.EXE",
    "/bin/zsh -c pgrep " + environmentRoot + "/fake.app/Contents/SharedSupport/wine/wineserver"
]
t.expectEqual(
    EnvironmentSessions.runningIDs(
        inCommands: sessionCommands, environmentsRoot: environmentRoot),
    Set(["steam", "nfu2", "nfsmw"]),
    "groups legacy and GameBeyondEngine servers without matching shell text")

print("running game detection")
t.expectEqual(
    RunningGame.name(
        fromCommand: #"C:\Program Files (x86)\Steam\steamapps\common\Portal 2\portal2.exe -game portal2 -steam"#),
    "Portal 2", "reads a game name from a Windows path")
t.expectEqual(
    RunningGame.name(
        fromCommand: #"D:\Games\Steam\steamapps\common\Half-Life 2\hl2.exe"#),
    "Half-Life 2", "works on any drive letter")
// Wine renders Windows paths, so a unix path is some other process.
t.expect(
    RunningGame.name(
        fromCommand: "/Program Files (x86)/Steam/steamapps/common/Half-Life 2/hl2.exe") == nil,
    "a unix path is not a Wine game process")
t.expect(
    RunningGame.name(fromCommand: #"C:\Program Files (x86)\Steam\Steam.exe"#) == nil,
    "Steam itself is not a game")
t.expect(
    RunningGame.name(fromCommand: #"C:\windows\explorer.exe /desktop=GameBeyond,1920x1200"#) == nil,
    "the Wine desktop is not a game")
t.expect(
    RunningGame.name(fromCommand: "/usr/bin/something --unrelated") == nil,
    "unrelated processes are ignored")
t.expectEqual(
    RunningGame.first(inCommands: [
        #"C:\Program Files (x86)\Steam\Steam.exe"#,
        #"C:\windows\system32\winedevice.exe"#,
        #"C:\Program Files (x86)\Steam\steamapps\common\Portal 2\portal2.exe"#,
    ]),
    "Portal 2", "finds the game among the environment's other processes")
// The detector ran against real `ps` output and matched the shell command that
// had just created the fixture, because that line mentioned the path.
// Both of these appeared in this project's own process list while testing and
// would have been reported as a running game.
t.expect(
    RunningGame.name(
        fromCommand: #"/bin/zsh -c mkdir -p "fake/Steam/steamapps/common/Portal 2" && cp /bin/sleep ."#)
        == nil,
    "a shell merely mentioning the path is not a running game")
t.expect(
    RunningGame.name(
        fromCommand: #"/bin/zsh -c nohup "/tmp/s/steamapps/common/Half-Life 2/hl2.exe" 40"#)
        == nil,
    "a shell launching a game executable is not itself the game")
t.expect(
    RunningGame.name(fromCommand: "/steamapps/common/Portal 2/") == nil,
    "a bare directory with no executable is not a running game")
t.expect(
    RunningGame.first(inCommands: [#"C:\Program Files (x86)\Steam\Steam.exe"#]) == nil,
    "reports nothing when only Steam is running")

print("steam library")
let manifest = """
"AppState"
{
\t"appid"\t\t"620"
\t"Universe"\t\t"1"
\t"LauncherPath"\t\t"C:\\\\Program Files (x86)\\\\Steam\\\\steam.exe"
\t"name"\t\t"Portal 2"
\t"StateFlags"\t\t"4"
\t"installdir"\t\t"Portal 2"
\t"SizeOnDisk"\t\t"12755935432"
}
"""
if let game = SteamLibrary.game(fromManifest: manifest) {
    t.expectEqual(game.appID, "620", "reads the app id")
    t.expectEqual(game.name, "Portal 2", "reads the name")
    t.expectEqual(game.installDirectory, "Portal 2", "reads the install directory")
    t.expectEqual(game.sizeOnDisk, 12_755_935_432, "reads the size on disk")
} else {
    t.expect(false, "failed to parse a well-formed manifest")
}

// Steam rewrites manifests in place, so a truncated one must yield nothing
// rather than a half-populated entry.
t.expect(SteamLibrary.game(fromManifest: "\"AppState\"\n{\n\t\"appid\"\t\t\"620\"\n") == nil,
         "a manifest missing a name is rejected")
t.expect(SteamLibrary.game(fromManifest: "") == nil, "an empty manifest is rejected")
t.expect(SteamLibrary.game(fromManifest: "not keyvalues at all") == nil,
         "unrecognised content is rejected")

// A name containing the key of another field must not confuse the scan.
if let tricky = SteamLibrary.game(fromManifest:
    "\t\"appid\"\t\t\"7\"\n\t\"name\"\t\t\"installdir\"\n\t\"installdir\"\t\t\"Odd\"\n") {
    t.expectEqual(tricky.name, "installdir", "a value equal to another key is read correctly")
    t.expectEqual(tricky.installDirectory, "Odd", "the later key still resolves")
} else {
    t.expect(false, "failed to parse a manifest with an awkward value")
}

// The list doubles as a quick-launch shelf, so what was played last comes
// first and anything never played sinks to the bottom.
func made(_ name: String, played: TimeInterval?) -> SteamGame {
    SteamGame(appID: name, name: name, installDirectory: name, sizeOnDisk: 0,
              lastPlayed: played.map { Date(timeIntervalSince1970: $0) })
}
let ordered = [
    made("Never Played", played: nil),
    made("Played Long Ago", played: 1_000),
    made("Played Recently", played: 9_000),
    made("Also Never Played", played: nil),
].sorted(by: SteamLibrary.recentlyPlayedFirst)
t.expectEqual(ordered.map(\.name),
              ["Played Recently", "Played Long Ago", "Also Never Played", "Never Played"],
              "most recently played first, then unplayed by name")

// Steam writes 0 rather than omitting the field for a game never launched.
if let neverPlayed = SteamLibrary.game(fromManifest:
    "\t\"appid\"\t\t\"1\"\n\t\"name\"\t\t\"X\"\n\t\"installdir\"\t\t\"X\"\n\t\"LastPlayed\"\t\t\"0\"\n") {
    t.expect(neverPlayed.lastPlayed == nil, "a zero LastPlayed means never played")
} else {
    t.expect(false, "failed to parse a never-played manifest")
}

t.expectEqual(
    SteamLibrary.steamRoot(wrapper: "/tmp/W.app"),
    "/tmp/W.app/Contents/drive_c/Program Files (x86)/Steam",
    "locates Steam inside the wrapper")
t.expect(SteamLibrary.games(wrapper: "/nonexistent").isEmpty,
         "no wrapper means no games, not a crash")
do {
    let wrapper = NSTemporaryDirectory() + "gb-nongames-\(UUID().uuidString).app"
    let steamapps = SteamLibrary.steamRoot(wrapper: wrapper) + "/steamapps"
    try? FileManager.default.createDirectory(atPath: steamapps, withIntermediateDirectories: true)
    for (id, name) in [("228980", "Steamworks Common Redistributables"), ("620", "Portal 2")] {
        try? "\"appid\" \"\(id)\"\n\"name\" \"\(name)\"\n\"installdir\" \"\(name)\"\n"
            .write(toFile: steamapps + "/appmanifest_\(id).acf", atomically: true, encoding: .utf8)
    }
    t.expectEqual(SteamLibrary.games(wrapper: wrapper).map(\.appID), ["620"],
                  "Steam's shared redistributables are not a game")
    try? FileManager.default.removeItem(atPath: wrapper)
}

// Home lists every environment's library at once, so a game has to say which
// environment it came from: `play` used the selected one instead, which is
// usually a prefix with no Steam in it at all.
if let attributed = SteamLibrary.game(fromManifest: manifest, environment: "epic") {
    t.expectEqual(attributed.environment, "epic", "a game carries its environment")
    t.expectEqual(attributed.id, "epic:620", "its identity includes that environment")
} else {
    t.expect(false, "failed to parse a manifest with an environment")
}
t.expectEqual(SteamLibrary.game(fromManifest: manifest)?.environment, "",
              "an unattributed game has no environment rather than a wrong one")
// The same game in two environments is two rows, not one that shadows the other.
let sameGame = [
    SteamLibrary.game(fromManifest: manifest, environment: "steam"),
    SteamLibrary.game(fromManifest: manifest, environment: "epic"),
].compactMap { $0 }
t.expectEqual(Set(sameGame.map(\.id)).count, 2,
              "one game installed in two environments keeps two identities")

print("client catalogue")
let clients = GameClient.parse("""
steam|Steam|installed
epic|Epic Games Store|available
rockstar|Rockstar Games Launcher|available

""")
t.expectEqual(clients.count, 3, "reads every listed client")
t.expectEqual(clients.first?.id, "steam", "reads the id")
t.expect(clients.first?.installed == true, "reads installed state")
t.expect(clients.last?.installed == false, "reads available state")
// An interrupted install leaves an environment with no client in it. It is
// neither installed nor absent, and the difference decides what the app offers.
let partial = GameClient.parse("rockstar|Rockstar Games Launcher|incomplete")
t.expectEqual(partial.first?.state, .incomplete, "reads incomplete state")
t.expect(partial.first?.hasEnvironment == true, "an incomplete client has an environment")
t.expect(partial.first?.installed == false, "an incomplete client is not installed")
t.expect(GameClient.parse("x|X|nonsense").first?.state == .available,
         "an unrecognised state is treated as no environment")
t.expectEqual(clients.map(\.name).last, "Rockstar Games Launcher",
              "keeps names containing spaces intact")
// The runtime already sorts; the app must not re-order.
t.expectEqual(clients.map(\.id), ["steam", "epic", "rockstar"],
              "preserves the runtime's ordering")
t.expect(GameClient.parse("").isEmpty, "empty output yields no clients")

print("environment identity")
t.expectEqual(EnvironmentIdentity.identifier(for: "Need for Speed: Underground 2"),
              "need-for-speed-underground-2", "matches the runtime's environment slug")
let mergedClients = GameClient.merged(
    catalogue: [GameClient(id: "steam", name: "Steam", state: .installed)],
    environments: [GameClient(id: "steam", name: "Steam", state: .installed,
                              icon: "/icons/steam.ico",
                              lastPlayed: Date(timeIntervalSince1970: 5)),
                   GameClient(id: "own", name: "Own", state: .installed)])
t.expectEqual(mergedClients.map(\.id), ["steam", "own"], "lists launchers, then your own games")
t.expectEqual(mergedClients.first?.lastPlayed, Date(timeIntervalSince1970: 5),
              "a launcher keeps when it was last played")
t.expectEqual(mergedClients.first?.icon, "/icons/steam.ico",
              "a launcher keeps the icon its environment reports")
let knownLibrary = [GameClient(id: "kept", name: "Kept", state: .installed)]
t.expectEqual(GameClient.library(catalogue: "steam|Steam|installed",
                                 environments: "steam|Steam|stopped\nown|Own|stopped",
                                 known: knownLibrary).map(\.id),
              ["steam", "own"], "the library joins both answers")
t.expectEqual(GameClient.library(catalogue: nil, environments: "own|Own|stopped",
                                 known: knownLibrary).map(\.id),
              ["kept"], "with no catalogue ever answered the known list stands")
t.expectEqual(GameClient.library(catalogue: "steam|Steam|installed", environments: "",
                                 known: knownLibrary).map(\.id),
              ["steam"], "an answered empty environment list is honoured")
let rockstarRegistry = """
[Software\\\\Wow6432Node\\\\Rockstar Games\\\\Launcher] 1794686656
"InstallFolder"="C:\\\\Program Files\\\\Rockstar Games\\\\Launcher"
[Software\\\\Wow6432Node\\\\Rockstar Games\\\\Red Dead Redemption 2] 1795624384
#time=1dc5
"InstallFolder"="C:\\\\Program Files\\\\Rockstar Games\\\\Red Dead Redemption 2"
[Software\\\\Wow6432Node\\\\Rockstar Games\\\\Rockstar Games Social Club] 1795705465
"InstallFolder"="C:\\\\Program Files\\\\Rockstar Games\\\\Social Club"
"""
let rockstarTitles = RockstarLibrary.titles(inRegistry: rockstarRegistry)
t.expectEqual(rockstarTitles.map(\.name), ["Red Dead Redemption 2"],
              "reads Rockstar's games, not the launcher or Social Club")
t.expectEqual(rockstarTitles.first?.folder ?? "",
              "C:\\Program Files\\Rockstar Games\\Red Dead Redemption 2",
              "with the folder the launcher is asked to start")
t.expectEqual(EnvironmentIdentity.identifier(for: "  Déjà  Vu!  "), "d-j-vu",
              "uses ASCII identifiers and collapses separators")
t.expectEqual(EnvironmentIdentity.identifier(for: String(repeating: "a", count: 50)).count,
              40, "limits an environment id to forty characters")
t.expectEqual(EnvironmentIdentity.createdIdentifier(from: """
Creating the environment...
Ready.
nfu2
"""), "nfu2", "reads the final id rather than creation progress")
t.expect(EnvironmentIdentity.createdIdentifier(from: "Creating the environment...") == nil,
         "does not mistake progress for an environment id")
t.expect(GameClient.parse("   \n\n").isEmpty, "blank lines are ignored")
t.expect(GameClient.parse("orphan").isEmpty, "a line with no fields is ignored")
t.expect(GameClient.parse("id|name").isEmpty, "a line missing state is ignored")
t.expect(!GameClient(id: "rockstar", name: "R").symbol.isEmpty, "every client has a symbol")

print("environment status")
let statusJSON = """
{
  "wrapper": "/tmp/W.app",
  "dataRoot": "/tmp",
  "environments": "/tmp/Environments",
  "supported": true,
  "engine": "gamebeyond-engine-11.0",
  "engineCurrent": false,
  "previousEngine": "gamebeyond-engine-10.0",
  "engineUpdateInterrupted": false,
  "profile": "modern",
  "desktop": "1920x1200",
  "msync": true,
  "windows": "win7",
  "homeAccess": "on",
  "retina": "on",
  "installedComponents": ["vcrun2005", "corefonts"],
  "steamInstalled": true,
  "steamUIFix": true,
  "running": true,
  "steamRunning": false
}
"""
if let status = EnvironmentStatus.parse(statusJSON) {
    t.expectEqual(status.wrapper, "/tmp/W.app", "reads the wrapper path")
    // Needed so a sidebar row can find its own client's icon rather than
    // looking inside whichever environment is selected.
    t.expectEqual(status.environments, "/tmp/Environments", "reads the environments root")
    t.expectEqual(status.engine, "gamebeyond-engine-11.0", "reads the engine name")
    t.expect(status.isSupported, "reads a supported environment as supported")
    t.expectEqual(status.profile, "modern", "reads the compatibility profile")
    t.expect(!status.isLegacyProfile, "modern is not the legacy profile")
    t.expectEqual(status.desktop, "1920x1200", "reads the desktop size")
    t.expect(status.msync, "reads msync")
    t.expectEqual(status.windows, "win7", "reads the Windows version")
    t.expect(status.sharesHomeFolders, "reads home folder access as on")
    t.expect(status.drawsAtRetina, "reads Retina as on")
    t.expectEqual(status.installedComponents ?? [], ["vcrun2005", "corefonts"],
                  "reads the installed Windows extras")
    t.expect(status.running, "reads the environment state")
    t.expect(!status.steamRunning, "distinguishes Steam from the environment")
    t.expect(!status.engineCurrent, "reads an engine older than the staged one")
    t.expectEqual(status.previousEngine, "gamebeyond-engine-10.0", "reads the engine to go back to")
    t.expect(!status.engineUpdateInterrupted, "reads an update as not cut short")
} else {
    t.expect(false, "failed to parse a well-formed status")
}

// A runtime predating profiles only ever reported the fields above; the
// field is optional so such output still decodes.
let preProfileJSON = statusJSON
    .replacingOccurrences(of: "  \"profile\": \"modern\",\n", with: "")
if let preProfile = EnvironmentStatus.parse(preProfileJSON) {
    t.expect(preProfile.profile == nil, "an absent profile decodes as nil")
    t.expect(!preProfile.isLegacyProfile, "an absent profile is not treated as legacy")
} else {
    t.expect(false, "a status predating profiles should still decode")
}
t.expect(EnvironmentStatus.parse(statusJSON.replacingOccurrences(
    of: "  \"engineCurrent\": false,\n", with: "")) == nil,
    "the engine update fields are required: app and runtime ship together")
t.expect(EnvironmentStatus.parse(statusJSON.replacingOccurrences(
    of: "\"profile\": \"modern\"", with: "\"profile\": \"winxp32\""))?.isLegacyProfile == true,
    "recognises the legacy profile")
t.expect(EnvironmentStatus.parse(statusJSON.replacingOccurrences(
    of: "\"homeAccess\": \"on\"", with: "\"homeAccess\": \"off\""))?.sharesHomeFolders == false,
    "reads home folder access as off")
// The toggle must never show shared folders the runtime did not report.
t.expect(EnvironmentStatus.parse(statusJSON.replacingOccurrences(
    of: "  \"homeAccess\": \"on\",\n", with: ""))?.sharesHomeFolders == false,
    "an absent home folder access reads as off")
t.expect(EnvironmentStatus.parse(statusJSON.replacingOccurrences(
    of: "  \"retina\": \"on\",\n", with: ""))?.drawsAtRetina == false,
    "an absent Retina setting reads as off")
let dlssStatus = EnvironmentStatus.parse(statusJSON.replacingOccurrences(
    of: "  \"retina\": \"on\",\n",
    with: "  \"retina\": \"on\",\n  \"dlss\": \"on\",\n  \"dlssAvailable\": true,\n"))
t.expect(dlssStatus?.usesDLSS == true, "reads DLSS on")
t.expect(dlssStatus?.offersDLSS == true, "reads that DLSS is available")
let noDLSS = EnvironmentStatus.parse(statusJSON)
t.expect(noDLSS?.usesDLSS == false && noDLSS?.offersDLSS == false,
         "an absent DLSS reads as off and unavailable")

// A command may print before the object, so it need not start at byte 0.
t.expect(EnvironmentStatus.parse("Staging the engine\n" + statusJSON) != nil,
         "tolerates leading output")

// GameBeyondEngine is the only engine, so an environment an older version
// created is reported unsupported and the app must offer only removal.
let unsupportedJSON = statusJSON.replacingOccurrences(
    of: "\"supported\": true", with: "\"supported\": false")
t.expect(EnvironmentStatus.parse(unsupportedJSON)?.isSupported == false,
         "reads an unsupported environment as unsupported")
// A runtime predating the field only ever managed supported environments.
t.expect(EnvironmentStatus.parse(
    statusJSON.replacingOccurrences(of: "  \"supported\": true,\n", with: ""))?
        .isSupported == true,
         "an absent flag means supported")
t.expect(EnvironmentStatus.parse("error: wrapper is absent") == nil,
         "an error message is not a status")
t.expect(EnvironmentStatus.parse("") == nil, "empty output is not a status")
t.expect(EnvironmentStatus.parse("{\"wrapper\": \"/x\"}") == nil,
         "a partial object is rejected rather than half read")

print("failure messages")
t.expectEqual(
    CommandFailure.explain("Staging the engine\nerror: Steam is not installed\n",
                           label: "Starting Portal 2"),
    "Steam is not installed", "prefers the runtime's own error line")
t.expectEqual(
    CommandFailure.explain("error: first\nerror: second", label: "x"),
    "second", "uses the last stated error")
t.expect(
    CommandFailure.explain("curl: (22) The requested URL returned 404",
                           label: "Installing Epic").hasPrefix("Download failed."),
    "names a failed download")
t.expectEqual(
    CommandFailure.explain("Starting the engine\nClosing the engine", label: "x"),
    "Closing the engine", "falls back to the last thing said")
t.expectEqual(
    CommandFailure.explain("   \n\n", label: "Installing Steam"),
    "Installing Steam failed for an unknown reason", "never shows an empty reason")

print("removing everything")
t.expectEqual(RemoveEverything.outcome("Steam removed.\nEverything GameBeyond put on this Mac is removed.\n"),
              "Everything was removed.", "says everything went")
let keptOutput = "Steam removed.\n"
    + "Second Game is on a disk that is not connected: /Volumes/X/second-game.app\n"
    + "Far Game is on a disk that is not connected: /Volumes/Y/far-game.app\n"
    + "Everything else is removed; 2 games on disks that are not connected were kept.\n"
t.expectEqual(RemoveEverything.left(in: keptOutput).count, 2,
              "reads each game kept on a disk that is not connected")
t.expectEqual(RemoveEverything.outcome(keptOutput + "Left as it is: /Volumes/Z/a.app\n"),
              "Everything else was removed.\n"
                  + "Second Game is on a disk that is not connected: /Volumes/X/second-game.app\n"
                  + "Far Game is on a disk that is not connected: /Volumes/Y/far-game.app\n"
                  + "Left as it is: /Volumes/Z/a.app",
              "names what was left, and where")

print("progress parsing")
t.expectEqual(ProgressLine.fraction(in: "######################  79.2%"), 0.792,
              "reads a percentage from curl's bar")
t.expectEqual(ProgressLine.fraction(in: "#### 5.0%"), 0.05, "reads a small percentage")
t.expectEqual(ProgressLine.fraction(in: "########## 100.0%"), 1.0, "reads completion")
t.expect(ProgressLine.fraction(in: "Downloading Steam...") == nil,
         "prose is not progress")
t.expect(ProgressLine.fraction(in: "") == nil, "an empty line is not progress")
t.expect(ProgressLine.fraction(in: "Installing 200% faster") == nil,
         "an out-of-range percentage is rejected")
t.expectEqual(ProgressLine.message(in: "Downloading Steam..."), "Downloading Steam...",
              "keeps a real message")
t.expect(ProgressLine.message(in: "###########  79.2%") == nil,
         "a bar with only a percentage carries no message")
// Different curl builds draw the bar with different characters, and one of
// them reached the window as "==".
t.expect(ProgressLine.message(in: "=========  34.0%") == nil,
         "an equals-sign bar carries no message")
t.expect(ProgressLine.message(in: "==") == nil, "a bare bar carries no message")
t.expect(ProgressLine.message(in: "-----") == nil, "a dash bar carries no message")
t.expect(ProgressLine.message(in: "  100.0%") == nil, "a bare percentage is not a message")
t.expectEqual(ProgressLine.message(in: "Downloading Steam... 34%"),
              "Downloading Steam... 34%", "keeps a message that has words in it")
t.expect(ProgressLine.message(in: "   ") == nil, "blank is not a message")

print("system report")
let reportJSON = """
{
  "macOS": "27.0",
  "architecture": "arm64",
  "freeDisk": "49Gi",
  "rosetta": true,
  "pinnedEngine": "",
  "gameBeyondEngine": "gamebeyond-engine-11.0-cx26.3.0"
}
"""
if let report = SystemReport.parse(reportJSON) {
    t.expectEqual(report.macOS, "27.0", "reads the macOS version")
    t.expectEqual(report.freeDisk, "49Gi", "reads free disk")
    t.expect(report.rosetta, "reads Rosetta readiness")
    t.expectEqual(report.gameBeyondEngine, "gamebeyond-engine-11.0-cx26.3.0",
                  "reads the staged beta engine")
    t.expect(report.isReady, "a machine with Rosetta and an engine is ready")
} else {
    t.expect(false, "failed to parse a well-formed report")
}
// Before the first environment there is no engine yet, which is the state a
// new user is actually in.
let noBeta = SystemReport.parse(reportJSON.replacingOccurrences(
    of: "\"gamebeyond-engine-11.0-cx26.3.0\"", with: "\"\""))
t.expect(noBeta?.isReady == false, "no GameBeyondEngine beta means not ready")
t.expect(noBeta?.needsEngine == true, "no engine means it needs downloading")
t.expect(SystemReport.parse(reportJSON)?.needsEngine == false, "a staged engine needs nothing")
t.expectEqual(noBeta?.engineDownloadPrompt, "GameBeyond needs its Windows engine.",
              "an unpinned download is offered without a size")
let sized = SystemReport.parse(reportJSON.replacingOccurrences(
    of: "\"rosetta\": true", with: "\"rosetta\": true, \"engineDownloadMegabytes\": 312"))
t.expectEqual(sized?.engineDownloadPrompt, "GameBeyond needs its Windows engine (about 312 MB).",
              "says how big the download is")
t.expect(SystemReport.parse(reportJSON.replacingOccurrences(
    of: "\"rosetta\": true", with: "\"rosetta\": true, \"engineDownloadMegabytes\": null")) != nil,
         "reads a size the runtime has not pinned")
t.expect(SystemReport.parse(reportJSON)?.engineUpdateAvailable == false,
         "no pinned engine named, no update offered")
t.expect(SystemReport.parse(reportJSON.replacingOccurrences(of: "  \"pinnedEngine\": \"\",\n", with: "")) == nil,
         "the pinned engine is required")
let pinned = SystemReport.parse(reportJSON.replacingOccurrences(
    of: "\"pinnedEngine\": \"\"",
    with: "\"engineDownloadMegabytes\": 228, \"pinnedEngine\": \"gamebeyond-engine-2\""))
t.expect(pinned?.engineUpdateAvailable == true, "a pinned engine not staged is offered")
t.expectEqual(pinned?.engineOffer?.title, "A newer Windows engine is available (about 228 MB).",
              "the offer names the newer engine and its size")
t.expectEqual(pinned?.engineOffer?.detail,
              "New games use it; your games keep theirs until you update them.",
              "and says existing games keep theirs")
t.expect(pinned?.isReady == true, "the staged engine keeps everything working meanwhile")
let current = SystemReport.parse(reportJSON.replacingOccurrences(
    of: "\"pinnedEngine\": \"\"", with: "\"pinnedEngine\": \"gamebeyond-engine-11.0-cx26.3.0\""))
t.expect(current?.engineOffer == nil, "the pinned engine staged: nothing to offer")
t.expectEqual(noBeta?.engineOffer?.detail, "Downloaded once, for every game.",
              "the first download keeps its own offer")
let withD3DMetal = SystemReport.parse(reportJSON.replacingOccurrences(
    of: "\"rosetta\": true", with: "\"rosetta\": true, \"d3dmetal\": \"4.0b3\""))
t.expect(withD3DMetal?.hasD3DMetal == true, "reads the D3DMetal copy the user added")
t.expect(SystemReport.parse(reportJSON)?.hasD3DMetal == false, "none added means none")
let noRosetta = SystemReport.parse(reportJSON.replacingOccurrences(
    of: "\"rosetta\": true", with: "\"rosetta\": false"))
t.expect(noRosetta?.isReady == false, "no Rosetta means not ready")
t.expect(noRosetta?.blocksInstalls == true, "and nothing can be added without it")
t.expect(SystemReport.parse("error: something") == nil, "an error is not a report")

print("sidebar sections")
let roster = [
    GameClient(id: "steam", name: "Steam", state: .installed),
    GameClient(id: "ubisoft", name: "Ubisoft Connect", state: .incomplete),
    GameClient(id: "gog", name: "GOG Galaxy", state: .available),
]
let inEnvironments = ClientSections.environments(roster).map(\.id)
let inAvailable = ClientSections.available(roster).map(\.id)
t.expectEqual(inEnvironments, ["steam", "ubisoft"], "an unfinished install is an environment")
t.expectEqual(inAvailable, ["gog"], "only clients with no environment are offered")
// The bug this guards: a client vanished from both lists at once.
for client in roster {
    t.expect(inEnvironments.contains(client.id) != inAvailable.contains(client.id),
             "\(client.id) appears in exactly one section")
}
// A client being built shows as an environment before anything exists on disk.
let building = ClientSections.environments(roster, installing: ["gog"]).map(\.id)
t.expect(building.contains("gog"), "a client being installed shows as an environment")
t.expect(!ClientSections.available(roster, installing: ["gog"]).map(\.id).contains("gog"),
         "and is not offered for installing at the same time")

print("environment profile")
t.expectEqual(EnvironmentProfile.modern.rawValue, "modern",
              "matches the runtime's profile name")
t.expectEqual(EnvironmentProfile.winxp32.rawValue, "winxp32",
              "matches the runtime's profile name")
t.expectEqual(EnvironmentProfile.allCases.count, 2, "offers exactly two profiles")

print("custom environments")
// An environment made for an installer of your own is not in the catalogue,
// and must still reach the sidebar.
let envs = GameClient.parseEnvironments("""
steam|Steam
diablo-ii|Diablo II
""")
t.expectEqual(envs.map(\.id), ["steam", "diablo-ii"], "reads every environment")
t.expectEqual(envs.last?.name, "Diablo II", "keeps the name that was typed")
t.expect(envs.allSatisfy(\.hasEnvironment), "an existing environment counts as one")
let rich = GameClient.parseEnvironments("nfsu2|NFS Underground 2|stopped|/x/GameIcon.ico|1789000000|yes")
t.expectEqual(rich.first?.icon, "/x/GameIcon.ico", "reads the extracted icon path")
t.expectEqual(rich.first?.lastPlayed, Date(timeIntervalSince1970: 1_789_000_000), "reads when it was last played")
t.expect(rich.first?.playable == true, "reads whether Play would do anything")
let bare = GameClient.parseEnvironments("old|Old||||no")
t.expect(bare.first?.icon == nil && bare.first?.lastPlayed == nil && bare.first?.playable == false,
         "empty trailing fields mean none")
t.expect(GameClient.parseEnvironments("").isEmpty, "no output means no environments")
t.expect(GameClient.parseEnvironments("orphan").isEmpty, "a line with no name is ignored")

// MARK: - Steam cover art

print("steam cover art")

do {
    let fm = FileManager.default
    let wrapper = NSTemporaryDirectory() + "gamebeyond-covers-\(UUID().uuidString)"
    let cache = SteamLibrary.steamRoot(wrapper: wrapper) + "/appcache/librarycache"
    try fm.createDirectory(atPath: cache + "/620", withIntermediateDirectories: true)
    defer { try? fm.removeItem(atPath: wrapper) }
    t.expect(SteamLibrary.cover(wrapper: wrapper, appID: "620") == nil,
             "no cover until Steam cached one")
    fm.createFile(atPath: cache + "/620/library_600x900.jpg", contents: Data())
    t.expectEqual(SteamLibrary.cover(wrapper: wrapper, appID: "620"),
                  cache + "/620/library_600x900.jpg", "finds the per-app cover")
    fm.createFile(atPath: cache + "/400_library_600x900.jpg", contents: Data())
    t.expectEqual(SteamLibrary.cover(wrapper: wrapper, appID: "400"),
                  cache + "/400_library_600x900.jpg", "finds an older client's flat cover")
    t.expect(SteamLibrary.cover(wrapper: wrapper, appID: "") == nil,
             "a game of your own has none")
} catch {
    t.expect(false, "cover fixture: \(error)")
}

// MARK: - Log search

print("log search")

let log = "0024:err:d3d11:create failed\n0024:fixme:dxgi:stub\n0030:ERR:ntdll:load"
t.expectEqual(LogSearch.matching(log, query: "").count, 3, "an empty query keeps every line")
t.expectEqual(LogSearch.matching(log, query: "err").count, 2, "matches ignoring case")
t.expectEqual(LogSearch.matching(log, query: "d3d11 err").map(String.init),
              ["0024:err:d3d11:create failed"], "needs every word, in any order")
t.expect(LogSearch.matching(log, query: "vulkan").isEmpty, "no match leaves nothing")

print("deadline")
t.expectEqual(await Deadline.value(within: 5) { 7 }, 7, "work that answers in time is waited for")
let waitStarted = Date()
let abandoned = await Deadline.value(within: 0.2) { () async -> Int in
    try? await Task.sleep(for: .seconds(30))
    return 7
}
t.expect(abandoned == nil && Date().timeIntervalSince(waitStarted) < 5,
         "work that does not answer is given up on at the deadline")

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    func raise() { lock.lock(); raised = true; lock.unlock() }
    var isRaised: Bool { lock.lock(); defer { lock.unlock() }; return raised }
}
let late = Flag()
let lateAnswer = await Deadline.value(within: 0.1, whenLate: { late.raise() }) { () async -> Int in
    try? await Task.sleep(for: .milliseconds(400))
    return 7
}
try? await Task.sleep(for: .seconds(1))
t.expect(lateAnswer == nil && late.isRaised, "work given up on says when it does finish")
let onTime = Flag()
_ = await Deadline.value(within: 5, whenLate: { onTime.raise() }) { 7 }
t.expect(!onTime.isRaised, "work in time is not late")

print("blocking work")
// More blocked threads than the shared pool has, each waiting until all have
// started: on that pool this never finishes.
let blockers = ProcessInfo.processInfo.activeProcessorCount * 2 + 2
let started = DispatchSemaphore(value: 0)
let release = DispatchSemaphore(value: 0)
let allRan = await Deadline.value(within: 10) { () async -> Bool in
    await withTaskGroup(of: Void.self) { group in
        for _ in 0..<blockers {
            group.addTask {
                await BlockingWork.value {
                    started.signal()
                    release.wait()
                }
            }
        }
        group.addTask {
            await BlockingWork.value {
                for _ in 0..<blockers { started.wait() }
                for _ in 0..<blockers { release.signal() }
            }
        }
    }
    return true
}
t.expect(allRan == true, "blocking work does not wait for the shared pool's threads")

print("stuck work")
final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
let pieces = StuckWork()
let hang = DispatchSemaphore(value: 0)
let starts = Count()
let stuck = { @Sendable () async -> Int in
    starts.add()
    return await BlockingWork.value { hang.wait(); return 2 }
}
t.expectEqual(await pieces.value("ssd", within: 5) { 1 }, 1, "a piece in time is its result")
t.expect(await pieces.value("ssd", within: 0.2, stuck) == nil, "a stuck one is given up on")
let skipStarted = Date()
t.expect(await pieces.value("ssd", within: 5, stuck) == nil
         && Date().timeIntervalSince(skipStarted) < 1,
         "while it is still out the next is skipped at once")
t.expectEqual(starts.value, 1, "and not started beside it")
t.expectEqual(pieces.last("ssd", as: Int.self), 1, "the last result stands")
t.expectEqual(await pieces.value("internal", within: 5) { 3 }, 3, "other pieces read afresh")
hang.signal()
for _ in 0..<50 where pieces.isRunning("ssd") { try? await Task.sleep(for: .milliseconds(20)) }
t.expectEqual(pieces.last("ssd", as: Int.self), 2, "a late result is kept once it comes")
t.expectEqual(await pieces.value("ssd", within: 5) { 4 }, 4, "and the piece is read again")
let slow = Task { await pieces.value("both", within: 5) { () async -> Int in
    try? await Task.sleep(for: .milliseconds(300))
    return 5
} }
try? await Task.sleep(for: .milliseconds(50))
t.expectEqual(await pieces.value("both", within: 5) { 6 }, 6,
              "a piece within its budget does not hold back one beside it")
t.expectEqual(await slow.value, 5, "and both answer")
t.expectEqual(pieces.last("both", as: Int.self), 6, "the one begun later is the last result")
let good = { @Sendable (value: Int) -> Bool in value > 0 }
t.expectEqual(await pieces.value("answer", within: 5, keeping: good) { 7 }, 7, "a good answer")
t.expectEqual(await pieces.value("answer", within: 5, keeping: good) { -1 }, -1,
              "a failed one is still returned")
t.expectEqual(pieces.last("answer", as: Int.self), 7, "but the last good answer stands")

print("request gate")
let gate = RequestGate(limit: 1)
t.expect(await gate.enter(), "a request gets a turn")
let queued = Task { await gate.enter() }
try? await Task.sleep(for: .milliseconds(100))
gate.isOpen = false
t.expect(await queued.value == false, "one waiting for a turn is turned away once closed")
t.expect(await gate.enter() == false, "and so is any new one")
gate.leave()
gate.isOpen = true
t.expect(await gate.enter(), "open again, it goes out")
let next = Task { await gate.enter() }
try? await Task.sleep(for: .milliseconds(100))
gate.leave()
t.expect(await next.value, "a finished request hands its turn on")

testGraphics(&t)
testLibrary(&t)
testDisks(&t)
testArt(&t)
testQuit(&t)
testEngineUpdate(&t)
testRealDoctor(&t)

t.report()
