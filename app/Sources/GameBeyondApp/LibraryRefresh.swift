import Foundation
import GameBeyondCore

extension GameBeyondModel {
    /// Re-reads state without blocking the window.
    ///
    /// Everything here shells out (`status --json`, `ps`, a directory walk per
    /// environment) or touches disks that may be asleep, so doing it inline
    /// delayed the first frame and then froze the interface on every poll.
    func refresh() {
        Task { await refreshNow() }
    }

    /// Awaitable form, for when the next decision depends on a fresh reading.
    func refreshNow() async {
        let fileManager = FileManager.default
        runtimeAvailable = GameBeyondPaths.isResolved
        rosettaReady = fileManager.fileExists(atPath: "/Library/Apple/usr/libexec/oah") ||
            fileManager.fileExists(atPath: "/usr/libexec/rosetta") ||
            ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        guard runtimeAvailable else {
            hasLoaded = true
            runningEnvironments = []
            runningGame = nil
            applyDetails(nil)
            return
        }
        readSequence += 1
        let sequence = readSequence
        readsInFlight += 1
        defer { readsInFlight -= 1 }
        let manager = manager, target = selected, root = environmentsRoot
        let known = runtimeClients, knownCatalogue = cataloguedClientIDs
        let folder = newEnvironmentFolder?.path
        // Never waits on a stuck disk for good: each piece that may hang is
        // given up on at its budget, and skipped while it is still out.
        let reading = await LibraryReading.gather(
            manager: manager, target: target, root: root, known: known,
            knownCatalogue: knownCatalogue, chosenFolder: folder)
        // A slow reading finishing after a newer one would undo it.
        guard sequence > appliedSequence else { return }
        appliedSequence = sequence
        apply(reading)
    }

    private func apply(_ reading: LibraryReading) {
        if let catalogue = reading.catalogue { cataloguedClientIDs = catalogue }
        catalogueAnswered = reading.catalogueAnswered
        setClients(reading.clients)
        environmentFiles = reading.files
        runningEnvironments = reading.runningEnvironments
        runningTitles = reading.runningTitles
        allGames = reading.allGames
        covers = reading.covers
        banners = reading.banners
        rootFreeBytes = reading.rootFreeBytes
        disks = reading.disks
        if let folder = reading.chosenFolder, folder.path == newEnvironmentFolder?.path {
            newEnvironmentFolderReachable = folder.reachable
            newEnvironmentFolderFreeBytes = folder.freeBytes
        }
        // Placed once it is seen moved: from then on it stays where it is.
        let placed = unplacedClients.filter { reading.files[$0]?.isMoved == true }
        if !placed.isEmpty { unplacedClients.subtract(placed) }
        hasLoaded = true
        measureSizes()
        requestTitleIcons(reading)
        requestArt()
        // Late readings arrive after the selection moved on; applying one
        // showed the previous game's settings under the new game's name.
        guard reading.target == selected else { return }
        // A move switches the environment's link, and its status cannot be
        // read for that moment; a status too slow to answer says nothing
        // either: the page is not "not set up" meanwhile.
        let keepPrevious = activeCommands[selected] == "move-env"
            || EnvironmentStatus.keepsPreviousDetails(
                answered: reading.statusAnswered, files: reading.files[selected],
                filesRead: reading.selectedFilesRead)
        if reading.details != nil || !keepPrevious {
            readings[selected] = reading.details
            applyDetails(reading.details)
        } else if readings[selected] == nil {
            // Nothing read before to keep: still loading, not "not set up".
            detailsLoaded = false
        }
        // What is running is never taken from memory: it changes on its own.
        runningGame = reading.runningSteamGame
        trackSessions(games: games)
        requestArt()
    }

    /// The selected game's own settings, or none: an offline or unmade game
    /// must not keep showing the previous one's.
    func applyDetails(_ details: EnvironmentReading?) {
        detailsLoaded = true
        guard let details else {
            wrapperExists = false
            supported = true
            engineUpdate = .none
            engine = nil
            profile = "modern"
            desktop = ""
            windows = "win10"
            msync = true
            homeAccess = false
            retina = false
            dlss = false
            dlssAvailable = false
            installedComponents = []
            steamInstalled = false
            games = []
            return
        }
        let status = details.status
        wrapperExists = true
        supported = status.isSupported
        engineUpdate = EngineUpdateOffer(status)
        engine = status.isSupported ? status.engine : nil
        profile = status.profile ?? "modern"
        desktop = status.desktop
        windows = status.windows
        msync = status.msync
        homeAccess = status.sharesHomeFolders
        retina = status.drawsAtRetina
        dlss = status.usesDLSS
        dlssAvailable = status.offersDLSS
        installedComponents = Set(status.installedComponents ?? [])
        // None when it was too slow to answer: the last choices stand.
        if let graphics = details.graphics { graphicsByEnvironment[selected] = graphics }
        steamInstalled = status.steamInstalled
        games = details.games
    }

    /// Measuring size walks every file in every environment and keeps an
    /// external disk awake, so it runs at launch, after something was
    /// installed, moved or removed, and otherwise every 15 minutes at most;
    /// one round at a time, off the main actor.
    private func measureSizes() {
        guard !sizing, sizesStale || Date().timeIntervalSince(lastSized) > 15 * 60
        else { return }
        let environments = clients.filter { $0.hasEnvironment && $0.state != .offline }
            .map { ($0.id, wrapper(for: $0)) }
        guard !environments.isEmpty else { return }
        sizing = true
        sizesStale = false
        Task {
            environmentSizes = await BlockingWork.value {
                Dictionary(environments.map { ($0.0, Self.sizeOnDisk($0.1)) },
                           uniquingKeysWith: { first, _ in first })
            }
            lastSized = Date()
            sizing = false
        }
    }

    /// Apparent size; environments are APFS clones, so this over-reports what
    /// they actually occupy. It answers "how big is my library", not "how much
    /// disk would I get back".
    nonisolated private static func sizeOnDisk(_ path: String) -> Int64 {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        // -H follows a moved environment's link to its files.
        process.arguments = ["-skH", path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return 0 }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard let kilobytes = Int64(text.split(separator: "\t").first?
            .trimmingCharacters(in: .whitespaces) ?? "") else { return 0 }
        return kilobytes * 1024
    }
}
