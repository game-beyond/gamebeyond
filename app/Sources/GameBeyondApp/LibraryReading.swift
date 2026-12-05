import Foundation
import GameBeyondCore

/// One look at the whole library and at the selected game, gathered off the
/// main actor and applied in one go.
///
/// The library part never depends on the selected game. Its status cannot be
/// read when it is unplugged, not made yet or not there at all, and when a
/// failed status skipped everything, other games looked stopped and Home
/// never loaded.
struct LibraryReading: Sendable {
    let target: String
    /// Nil when the catalogue could not be read; the last one stands.
    let catalogue: Set<String>?
    /// Whether `clients` answered this time, rather than its last answer
    /// standing in.
    let catalogueAnswered: Bool
    let clients: [GameClient]
    let runningEnvironments: Set<String>
    /// The Steam game running in the selected environment, by folder name.
    let runningSteamGame: String?
    /// Launcher titles whose own process is running, by game id.
    let runningTitles: Set<String>
    let allGames: [SteamGame]
    /// Steam's cached cover and banner per game id.
    let covers: [String: String]
    let banners: [String: String]
    /// The Windows program each launcher title starts, by game id, and when
    /// each environment's registry last changed, for the titles' icons.
    let titlePrograms: [String: String]
    let registryDates: [String: Date]
    let files: [String: EnvironmentFiles]
    let rootFreeBytes: Int64?
    /// This Mac, then every other disk holding a game or chosen for new ones.
    let disks: [DiskSpace]
    let chosenFolder: FolderReading?
    /// Nil when the selected game's status could not be read.
    let details: EnvironmentReading?
    /// False when its status did not answer in time, which says nothing
    /// about whether the game is there.
    let statusAnswered: Bool
    /// False when the selected game's files were to be read and never were:
    /// stuck on a disk that stopped answering, with no earlier result.
    let selectedFilesRead: Bool
}

/// What only the selected environment's status says.
struct EnvironmentReading: Sendable {
    let status: EnvironmentStatus
    let games: [SteamGame]
    let graphics: GraphicsOptions?
}

/// The folder new games are kept in, which may be on a disk since unplugged.
struct FolderReading: Sendable {
    let path: String
    let reachable: Bool
    let freeBytes: Int64?
    let totalBytes: Int64?
}

/// What one environment's files tell, read in one go on a thread that may
/// block: a disk that stopped answering holds it, not the shared pool.
private struct EnvironmentFacts: Sendable {
    let files: EnvironmentFiles?
    let games: [SteamGame]
    let covers: [String: String]
    let banners: [String: String]
    let titlePrograms: [String: String]
    let registryDate: Date?
}

extension LibraryReading {
    /// Each piece that may hang (a command, one environment's files, a
    /// disk's free space) runs under its own key: one stuck on a disk that
    /// stopped answering is skipped, its last result standing, while every
    /// other piece is read afresh, and it is not started again beside itself.
    private static let pieces = StuckWork()

    static func gather(manager: String, target: String, root: String,
                       known: [GameClient], knownCatalogue: Set<String>,
                       chosenFolder: String?) async -> LibraryReading {
        async let catalogueAnswer = answer("clients", manager, ["clients"])
        async let environmentsAnswer = answer("environments", manager, ["environments"])
        async let processes = piece("processes") { processCommands() }
        let statusOutput = await piece("status " + target) {
            readStatus(manager, environment: target)
        } ?? nil
        let status = statusOutput.flatMap(EnvironmentStatus.parse)
        // Only for a supported environment: an older version's environment
        // has no engine of ours to ask. It runs beside the file checks.
        async let graphicsOutput = status?.isSupported == true
            ? command("graphics " + target, manager, ["graphics", "--json"],
                      environment: target) : nil
        // One hung disk keeps `environments` from answering at all; the last
        // answer stands rather than every game of your own vanishing.
        let (catalogueOutput, catalogueAnswered) = await catalogueAnswer
        let (environmentList, _) = await environmentsAnswer
        // Environments made for an installer of your own are not in the
        // catalogue, so they are merged in rather than dropped.
        let clients = GameClient.library(catalogue: catalogueOutput, environments: environmentList,
                                         known: known)
        let catalogued = catalogueOutput.map { Set(GameClient.parse($0).map(\.id)) }
            ?? knownCatalogue
        async let rootFreeBytes = lastOrFresh("free space " + root) {
            EnvironmentFiles.freeBytes(at: root)
        }
        async let rootTotalBytes = lastOrFresh("size " + root) { DiskSpace.totalBytes(at: root) }
        async let folder = readFolder(chosenFolder)
        let facts = await readEnvironments(clients: clients, catalogued: catalogued, root: root,
                                           target: target, selectedReadable: status != nil)
        let readsSelected = status != nil
            || clients.contains { $0.id == target && $0.hasEnvironment }
        let selectedGames = status != nil
            ? datedByLauncher(facts[target]?.games ?? [], clients: clients) : []
        let allGames = overview(clients: clients, catalogued: catalogued, facts: facts)
        let files = facts.compactMapValues(\.files)
        let commands = await processes ?? []

        let moved = Dictionary(files.compactMap { id, files in files.movedTo.map { ($0, id) } },
                               uniquingKeysWith: { first, _ in first })
        var running = EnvironmentSessions.runningIDs(
            inCommands: commands, environmentsRoot: root, moved: moved)
            .union(GameClient.runningEnvironmentIDs(environmentList ?? ""))
        if status?.running == true { running.insert(target) }
        let runningTitles = Set(allGames.filter { game in
            guard let folder = game.titleFolder, running.contains(game.environment) else {
                return false
            }
            return RunningGame.isRunning(titleFolder: folder, inCommands: commands)
        }.map(\.id))
        let graphics = await graphicsOutput
        let chosen = await folder
        let rootFree = await rootFreeBytes ?? nil
        let disks = DiskSpace.list(
            thisMac: DiskSpace(name: DiskSpace.thisMac, freeBytes: rootFree,
                               totalBytes: await rootTotalBytes ?? nil),
            others: files.values.compactMap { files in
                files.diskName.map {
                    DiskSpace(name: $0, freeBytes: files.freeBytes,
                              totalBytes: files.totalBytes, connected: files.connected)
                }
            } + (chosen.flatMap { folder in
                EnvironmentFiles.diskName(ofPath: folder.path).map {
                    DiskSpace(name: $0, freeBytes: folder.freeBytes,
                              totalBytes: folder.totalBytes, connected: folder.reachable)
                }
            }.map { [$0] } ?? []))
        let merge = { (part: (EnvironmentFacts) -> [String: String]) in
            facts.values.reduce(into: [String: String]()) { all, one in
                all.merge(part(one), uniquingKeysWith: { first, _ in first })
            }
        }

        return LibraryReading(
            target: target,
            catalogue: catalogueOutput == nil ? nil : catalogued,
            catalogueAnswered: catalogueAnswered,
            clients: clients,
            runningEnvironments: running,
            runningSteamGame: running.contains(target)
                ? RunningGame.first(inCommands: commands,
                                    installedIn: (facts[target]?.games ?? []).map(\.installDirectory))
                : nil,
            runningTitles: runningTitles,
            allGames: allGames,
            covers: merge(\.covers),
            banners: merge(\.banners),
            titlePrograms: merge(\.titlePrograms),
            registryDates: facts.compactMapValues(\.registryDate),
            files: files,
            rootFreeBytes: rootFree,
            disks: disks,
            chosenFolder: chosen,
            details: status.map {
                EnvironmentReading(status: $0, games: selectedGames,
                                   graphics: graphics.flatMap(GraphicsOptions.parse))
            },
            statusAnswered: statusOutput != nil,
            selectedFilesRead: !readsSelected || facts[target] != nil)
    }

    /// Blocking work off the shared pool, or nil when it is stuck.
    private static func piece<Value: Sendable>(
        _ key: String, _ work: @escaping @Sendable () -> Value
    ) async -> Value? {
        await pieces.value(key, within: ReadingBudget.piece) { await BlockingWork.value(work) }
    }

    /// For what is still true when a little old: a stuck piece's last result.
    private static func lastOrFresh<Value: Sendable>(
        _ key: String, _ work: @escaping @Sendable () -> Value
    ) async -> Value? {
        await piece(key, work) ?? pieces.last(key)
    }

    /// A listing command's output and whether it answered this time: when
    /// it did not (killed, stuck, a failed exit), its last answer, or nil
    /// when it never answered. A partial output of a killed run is no answer.
    private static func answer(_ key: String, _ manager: String,
                               _ arguments: [String]) async -> (String?, Bool) {
        let fresh = await pieces.value(key, within: ReadingBudget.piece,
                                       keeping: { $0.code == 0 }) {
            await CommandRunner.run(manager, arguments, onProgress: nil,
                                    timeout: ReadingBudget.command)
        }
        if let fresh, fresh.code == 0 { return (fresh.output, true) }
        return (pieces.last(key, as: CommandResult.self)?.output, false)
    }

    /// A runtime command's output, killed past `ReadingBudget.command`;
    /// nothing when it outlived even that.
    private static func command(_ key: String, _ manager: String, _ arguments: [String],
                                environment: String? = nil) async -> String {
        await pieces.value(key, within: ReadingBudget.piece) {
            await CommandRunner.run(manager, arguments, onProgress: nil,
                                    environment: environment,
                                    timeout: ReadingBudget.command).output
        } ?? ""
    }

    /// Every environment's files side by side, each its own piece.
    private static func readEnvironments(clients: [GameClient], catalogued: Set<String>,
                                         root: String, target: String,
                                         selectedReadable: Bool) async -> [String: EnvironmentFacts] {
        let withFiles = Set(clients.filter(\.hasEnvironment).map(\.id))
        let reachable = Set(clients.filter { $0.hasEnvironment && $0.state != .offline }.map(\.id))
        let own = Dictionary(ownGames(clients: clients, catalogued: catalogued)
            .map { ($0.environment, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = withFiles.union(selectedReadable ? [target] : [])
        return await withTaskGroup(of: (String, EnvironmentFacts?).self) { group in
            for id in ids {
                let readsLibrary = reachable.contains(id) || (id == target && selectedReadable)
                let readsFiles = withFiles.contains(id), ownGame = own[id]
                group.addTask {
                    (id, await lastOrFresh("files " + id) {
                        readEnvironment(id, wrapper: root + "/" + id + ".app", readsFiles: readsFiles,
                                        readsLibrary: readsLibrary, ownGame: ownGame)
                    })
                }
            }
            var facts: [String: EnvironmentFacts] = [:]
            for await (id, one) in group { facts[id] = one }
            return facts
        }
    }

    private static func readEnvironment(_ id: String, wrapper: String, readsFiles: Bool,
                                        readsLibrary: Bool, ownGame: SteamGame?) -> EnvironmentFacts {
        let games = readsLibrary ? SteamLibrary.library(wrapper: wrapper, environment: id) : []
        let shown = games + (ownGame.map { [$0] } ?? [])
        let art = { (find: (String, String) -> String?) in
            Dictionary(shown.compactMap { game in
                find(wrapper, game.appID).map { (game.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
        }
        let titles = shown.filter { $0.titleFolder != nil }
        let titlePrograms = Dictionary(titles.compactMap { game in
            game.titleFolder.flatMap {
                RockstarLibrary.program(forTitle: $0, wrapper: wrapper)
            }.map { (game.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        return EnvironmentFacts(
            files: readsFiles ? EnvironmentFiles.read(wrapper: wrapper) : nil,
            games: games,
            covers: art { SteamLibrary.cover(wrapper: $0, appID: $1) },
            banners: art { SteamLibrary.banner(wrapper: $0, appID: $1) },
            titlePrograms: titlePrograms,
            registryDate: titles.isEmpty ? nil : RockstarLibrary.registryModified(wrapper: wrapper))
    }

    private static func readFolder(_ path: String?) async -> FolderReading? {
        guard let path else { return nil }
        return await lastOrFresh("folder " + path) { readFolder(path) }
    }

    private static func readFolder(_ path: String) -> FolderReading {
        var isDirectory: ObjCBool = false
        let reachable = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
        return FolderReading(path: path, reachable: reachable,
                             freeBytes: reachable ? EnvironmentFiles.freeBytes(at: path) : nil,
                             totalBytes: reachable ? DiskSpace.totalBytes(at: path) : nil)
    }

    /// Games of your own that can be played: environments outside the catalogue.
    private static func ownGames(clients: [GameClient], catalogued: Set<String>) -> [SteamGame] {
        clients.filter { $0.hasEnvironment && $0.state != .offline }
            .filter { $0.playable && !catalogued.contains($0.id) }
            .map { SteamGame(appID: "", name: $0.name, installDirectory: "",
                             sizeOnDisk: 0, lastPlayed: $0.lastPlayed, environment: $0.id) }
    }

    /// Every environment's library as one shelf, so Home need not send you
    /// round each launcher to find a game: Steam's and Rockstar's records,
    /// plus every game of your own that can be played.
    private static func overview(clients: [GameClient], catalogued: Set<String>,
                                 facts: [String: EnvironmentFacts]) -> [SteamGame] {
        let reachable = clients.filter { $0.hasEnvironment && $0.state != .offline }
        return (datedByLauncher(reachable.flatMap { facts[$0.id]?.games ?? [] }, clients: clients)
            + ownGames(clients: clients, catalogued: catalogued))
            .sorted(by: SteamLibrary.recentlyPlayedFirst)
    }

    /// A launcher's own titles carry no play date; its last start is the
    /// closest there is, and puts them in order with the rest.
    private static func datedByLauncher(_ games: [SteamGame], clients: [GameClient]) -> [SteamGame] {
        let played = Dictionary(clients.map { ($0.id, $0.lastPlayed) },
                                uniquingKeysWith: { first, _ in first })
        return games.map { game in
            guard game.titleFolder != nil, game.lastPlayed == nil,
                  let date = played[game.environment] ?? nil else { return game }
            return SteamGame(appID: game.appID, name: game.name,
                             installDirectory: game.installDirectory,
                             sizeOnDisk: game.sizeOnDisk, lastPlayed: date,
                             environment: game.environment, titleFolder: game.titleFolder)
        }
    }

    /// The status's output; nil when it was killed for not answering in
    /// time (`ReadingBudget.command`), which is not the same as no game.
    static func readStatus(_ manager: String, environment: String) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: manager)
        process.arguments = ["status", "--json"]
        var variables = ProcessInfo.processInfo.environment
        variables["GAMEBEYOND_ENV"] = environment
        process.environment = variables
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        RunningCommand.stop(process, after: ReadingBudget.command)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationReason == .uncaughtSignal, process.terminationStatus == SIGKILL {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func processCommands() -> [String] {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-Ao", "args="]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
    }
}
