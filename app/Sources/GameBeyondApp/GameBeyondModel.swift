import AppKit
import GameBeyondCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class GameBeyondModel: ObservableObject {
    /// The selected environment, or where it would be.
    var wrapper: String { environmentsRoot + "/" + selected + ".app" }
    @Published var desktop = ""
    @Published var windows = "win10"
    /// "modern" (64-bit) or "winxp32" (legacy, 32-bit-only). A prefix property,
    /// fixed at creation; there is nothing to change here after the fact.
    @Published var profile = "modern"
    /// Graphics choices per environment id, as far as they have been read.
    @Published var graphicsByEnvironment: [String: GraphicsOptions] = [:]
    /// At most one suggestion after a slow session.
    @Published var graphicsNotice: GraphicsNotice?
    /// Games being played, by environment id, to measure when they stop.
    var gameSessions: [String: GameSession] = [:]
    /// Where environments live, so a row can find its own client's icon rather
    /// than looking inside whichever environment happens to be selected. Known
    /// from the data root, not from any one environment's status.
    let environmentsRoot = WrapperLocation.environments()

    @Published var runtimeAvailable = true
    /// False for an environment an older version created. It can be shown,
    /// stopped and removed; nothing else applies to it.
    @Published var supported = true
    @Published var msync = true
    @Published var homeAccess = false
    @Published var retina = false
    @Published var dlss = false
    /// The user's D3DMetal can do DLSS, so the switch is worth showing.
    @Published var dlssAvailable = false
    /// Whether each game's engine is older than the staged one, as last read;
    /// kept while its disk is away, so the page can say why it waits.
    @Published var engineOutdated: [String: Bool] = [:]
    /// The selected game's rollback point; empty for none.
    @Published var previousEngine = ""
    /// What the last engine update said, per game, when it did not finish.
    @Published var engineUpdateFailures: [String: String] = [:]
    @Published var installedComponents: Set<String> = []
    @Published var games: [SteamGame] = []
    @Published var showingAllGames = false
    /// Which setting's explanation is expanded, by title.
    @Published var visibleHelp: String?
    /// Every launcher and game, as the runtime lists them, plus the games
    /// being added that it has not made yet.
    @Published private(set) var clients: [GameClient] = []
    /// The runtime's list alone.
    private(set) var runtimeClients: [GameClient] = []
    /// Shown in the sidebar from the click, before `new-env` has made anything.
    private var placeholders: [GameClient] = []

    func setClients(_ runtime: [GameClient]) {
        runtimeClients = runtime
        placeholders.removeAll { placeholder in runtime.contains { $0.id == placeholder.id } }
        clients = runtime + placeholders
    }
    /// IDs returned by the runtime catalogue. Environments outside this set
    /// came from the user's own installer and need an explicit launch target.
    @Published var cataloguedClientIDs: Set<String> = []
    /// Whether the last reading's catalogue was a fresh answer, not the one
    /// before standing in for a `clients` that did not answer.
    var catalogueAnswered = false
    /// Which client's environment the window is showing.
    @Published var selected = "steam"
    /// Clients whose environment is being built right now. They appear in the
    /// sidebar immediately, before the runtime has created anything.
    @Published var installing: Set<String> = []
    /// When each environment was last launched, so the one most recently played
    /// stays at the top. Deliberately not updated by selection: a list that
    /// reorders under the cursor as you click through it is unusable.
    @Published var lastUsed: [String: Date] = UserDefaults.standard
        .dictionary(forKey: "environmentLastUsed") as? [String: Date] ?? [:]

    private func markUsed(_ id: String) {
        lastUsed[id] = Date()
        UserDefaults.standard.set(lastUsed, forKey: "environmentLastUsed")
    }
    /// Operations are isolated by environment just like their Wine prefixes.
    /// Installing in one must not lock launch and settings in another.
    @Published private var busyEnvironments: Set<String> = []
    @Published private var activities: [String: String] = [:]
    /// Beside a command's progress, for as long as it runs: why it is going
    /// where it is going. Progress lines replace the activity within seconds.
    @Published private var activityNotes: [String: String] = [:]
    var activityNote: String? { activityNotes[selected] }

    /// A new game is going to this Mac only because the chosen folder's disk
    /// is unplugged, and stays there once made.
    private func notePlacedOnThisMac(_ environment: String, unplugged disk: String) {
        activityNotes[environment] = "Going to this Mac, as \(disk) is not connected"
    }
    @Published private var progresses: [String: Double] = [:]
    @Published private var cancellableEnvironments: Set<String> = []
    /// Every running command, cancellable or not: quitting cancels them all.
    private var currentCommands: [String: RunningCommand] = [:]
    /// What each busy environment is doing, such as "Downloading the Windows
    /// engine", for the quit prompt. Only read for environments still busy.
    private var busyLabels: [String: String] = [:]
    /// The runtime command each busy environment is running, such as
    /// "move-env", from its start until its completion has run.
    private(set) var activeCommands: [String: String] = [:]
    /// The install that last failed in each environment, to run again as is.
    @Published private var retries: [String: Retry] = [:]

    struct Retry {
        let action: @MainActor () -> Void
    }

    var busy: Bool { isBusy(selected) }
    var running: Bool { isRunning(selected) }
    var progress: Double? { progresses[selected] }
    var cancellable: Bool { cancellableEnvironments.contains(selected) }
    var canRetry: Bool { !busy && retries[selected] != nil }

    func retry() {
        retries.removeValue(forKey: selected)?.action()
    }

    /// Removing everything leaves nothing else to be started meanwhile.
    func isBusy(_ environment: String) -> Bool {
        busyEnvironments.contains(environment)
            || busyEnvironments.contains(Self.removeEverythingKey)
    }

    var isAnythingBusy: Bool { !busyEnvironments.isEmpty }

    private func markBusy(_ environment: String, label: String) {
        busyEnvironments.insert(environment)
        busyLabels[environment] = label
    }

    /// What is still running, in words. A stop is left out: quitting stops
    /// everything anyway.
    var runningWork: [QuitWarning.Work] {
        busyEnvironments.filter { activeCommands[$0] != "stop" }.sorted()
            .compactMap { environment in
                busyLabels[environment].map {
                    QuitWarning.Work(label: $0, command: activeCommands[environment])
                }
            }
    }

    /// Quitting, best effort: TERM to every command's whole process group,
    /// so none should outlive the app or run on from a bundle an update has
    /// replaced. A command may ignore it; the caller waits a while for them.
    func cancelAllCommands() -> [RunningCommand] {
        let commands = Array(currentCommands.values)
        for command in commands { command.cancel() }
        return commands
    }

    /// Nothing can be added while the Mac lacks the engine or Rosetta, or
    /// while that is not known.
    var installsBlocked: Bool { system?.blocksInstalls ?? true }

    func isRunning(_ environment: String) -> Bool {
        runningEnvironments.contains(environment)
    }

    private func setActivity(_ message: String, for environment: String) {
        activities[environment] = message
    }

    func toggleHelp(_ title: String) {
        visibleHelp = visibleHelp == title ? nil : title
    }

    /// The game Steam is currently running, if any.
    @Published var runningGame: String?
    private var poll: Timer?
    @Published var wrapperExists = false
    @Published var steamInstalled = false
    /// Active Wine servers, one per wrapper. A server owns the environment's
    /// game, desktop, helpers, and any crash debugger as one stoppable session.
    @Published var runningEnvironments: Set<String> = []
    @Published var rosettaReady = false
    /// The activity, if it belongs to what is being shown.
    var visibleActivity: String {
        showingHome ? "Ready" : activities[selected] ?? "Ready"
    }
    @Published var showingInstaller = false
    /// Collapsed by default: components are for the rare game that asks.
    @Published var showingComponents = false
    /// Which row the cursor is over. On the model rather than in `@State`,
    /// because the `@State` macro needs a SwiftUI plugin the Command Line
    /// Tools do not ship.
    @Published var hoveredRow: String?
    /// How many columns the game grid fits; here for the same reason. Only
    /// the count is kept, so resizing redraws only when it changes. One grid
    /// shows at a time.
    @Published var gameGridColumns = 1
    /// A downloaded update waiting for games and commands to end, in words.
    @Published var updateWaiting: String?
    /// Home is a place, not a client, so selection tracks it separately.
    @Published var showingHome = true

    /// Every game across every environment, most recently played first.
    @Published var allGames: [SteamGame] = []
    /// Launcher titles whose own process is running, by game id.
    @Published var runningTitles: Set<String> = []
    /// Steam's cached cover and banner per game id, found off the main actor.
    @Published var covers: [String: String] = [:]
    @Published var banners: [String: String] = [:]
    /// Art found beyond the reading; see GameArtwork.swift.
    @Published var titleIcons: [String: String] = [:]
    @Published var storeCovers: [String: String] = [:]
    @Published var storeBanners: [String: String] = [:]
    var titleIconRequests = TitleIconRequests()
    var titleIconRegistryDates: [String: Date] = [:]
    var artRequested: Set<String> = []
    @Published var downloadsCoverArt = UserDefaults.standard
        .object(forKey: GameBeyondModel.coverArtKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(downloadsCoverArt, forKey: Self.coverArtKey)
            StoreArtCache.shared.downloads.isOpen = downloadsCoverArt
            if downloadsCoverArt { artRequested = [] }
            requestArt()
        }
    }
    /// What each environment's files say, read off the main actor; views
    /// read this rather than the disk, which may be asleep.
    @Published var environmentFiles: [String: EnvironmentFiles] = [:]
    @Published var rootFreeBytes: Int64?
    /// This Mac and every disk holding a game, for the status bar.
    @Published var disks: [DiskSpace] = []
    /// Apparent size per environment id; see `sizeOnDisk`.
    @Published var environmentSizes: [String: Int64] = [:]
    var lastSized = Date.distantPast
    var sizing = false
    /// Set at launch and when a command changed what is on disk.
    var sizesStale = true
    /// Commands after which sizes are measured again.
    private static let resizingCommands: Set<String> = [
        "install-client", "new-env", "run-installer", "move-env", "remove-env",
        "remove-all",
    ]
    /// Readings are numbered so a slow one cannot undo a newer one, and the
    /// poll waits while one is still out rather than piling them up behind a
    /// disk that is slow to answer.
    var readSequence = 0
    var appliedSequence = 0
    var readsInFlight = 0
    /// False until the first read finishes, so the window does not flash an
    /// empty library before the real one arrives.
    @Published var hasLoaded = false
    /// The machine's readiness, shown on Home.
    @Published var system: SystemReport?
    /// The runtime's answer did not read as a report: treated as not ready.
    @Published var systemReportFailed = false
    @Published var checkingSystem = false

    /// Rarely changes, so it is read once rather than on every poll.
    /// A doctor that hangs is killed past this and counts as a failure.
    static let systemReportTimeout: Double = 30

    func loadSystemReport() {
        let executable = manager
        checkingSystem = true
        Task {
            let output = await Task.detached(priority: .utility) {
                await CommandRunner.run(executable, ["doctor", "--json"], onProgress: nil,
                                        timeout: Self.systemReportTimeout).output
            }.value
            system = SystemReport.parse(output)
            systemReportFailed = system == nil
            checkingSystem = false
        }
    }

    func revealDataFolder() {
        NSWorkspace.shared.selectFile(
            environmentsRoot, inFileViewerRootedAtPath: "")
    }

    var manager: String { GameBeyondPaths.manager }
    var prefix: String { wrapper + "/Contents/drive_c" }

    init() {
        StoreArtCache.shared.downloads.isOpen = downloadsCoverArt
        refresh()
    }

    /// The last reading of each environment, shown at once when it is selected
    /// again; the fresh one replaces it a moment later.
    var readings: [String: EnvironmentReading] = [:]
    /// False between selecting an environment never read before and its first
    /// reading, when the settings on screen are still the previous game's.
    @Published var detailsLoaded = true

    /// Nothing read yet at launch, or not yet for the game just selected.
    var loadingDetails: Bool { !hasLoaded || !detailsLoaded }

    /// Re-reads state on a timer so the window reflects games starting and
    /// stopping without anyone pressing Refresh. Left open behind other apps
    /// with nothing running, it reads once a minute instead: each read starts
    /// several processes and wakes the games' disk, which drained the battery.
    func startPolling(every seconds: TimeInterval = 3) {
        poll?.invalidate()
        poll = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.readsInFlight == 0 else { return }
                let idle = !NSApp.isActive && self.runningEnvironments.isEmpty
                    && self.busyEnvironments.isEmpty
                guard !idle || Date().timeIntervalSince(self.lastPoll) >= Self.idlePollInterval
                else { return }
                self.lastPoll = Date()
                self.refresh()
            }
        }
        poll?.tolerance = 1
    }

    static let idlePollInterval: TimeInterval = 60
    private var lastPoll = Date.distantPast

    func stopPolling() {
        poll?.invalidate()
        poll = nil
    }

    nonisolated static func currentGame() -> String? {
        RunningGame.first(inCommands: LibraryReading.processCommands())
    }

    /// Where an environment's processes run from: its usual path and, once
    /// moved, the folder that path links to. A process reports the resolved
    /// one, so matching the link alone never found a moved game's window.
    func processPaths(for environment: String) -> [String] {
        [environmentsRoot + "/" + environment + ".app",
         environmentFiles[environment]?.movedTo].compactMap { $0 }
    }

    private static func visibleWineApplication(in paths: [String]) -> NSRunningApplication? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID)
            as? [[String: Any]] ?? []
        let pid = windows.compactMap { window -> pid_t? in
            let owner = window[kCGWindowOwnerName as String] as? String
            let layer = window[kCGWindowLayer as String] as? Int
            let bounds = window[kCGWindowBounds as String] as? [String: Any]
            let width = (bounds?["Width"] as? NSNumber)?.doubleValue ?? 0
            let height = (bounds?["Height"] as? NSNumber)?.doubleValue ?? 0
            let pid = window[kCGWindowOwnerPID as String] as? pid_t
            guard let owner, wineWindowOwners.contains(owner), let pid,
                  let executable = NSRunningApplication(processIdentifier: pid)?.executableURL?.path,
                  paths.contains(where: { executable.hasPrefix($0 + "/") }) else { return nil }
            return layer == 0 && width > 200 && height > 150 ? pid : nil
        }.first
        return pid.flatMap(NSRunningApplication.init(processIdentifier:))
    }

    private static func wineWindowIsVisible(in paths: [String]) -> Bool {
        visibleWineApplication(in: paths) != nil
    }

    struct CommandOutcome {
        let result: CommandResult
        let cancelled: Bool
    }

    /// Marks the environment busy and runs one command in it, with its
    /// progress shown and, for long ones, a Cancel. Nil when the environment
    /// is already busy. The marking happens before this returns, so a second
    /// click cannot start a second command. It stays busy past the command's
    /// end, until the caller's `finish`, so nothing can start between the
    /// command and what its completion decides from the reading after it.
    ///
    /// - Parameters:
    ///   - reportsProgress: for commands long enough that their output is the
    ///     only sign of life. Everything else keeps a fixed label, per the
    ///     rule that normal actions do not expose raw wrapper output.
    ///   - cancellable: for long downloads, copies and installs. Never for a
    ///     command that starts a game or launcher: Cancel stops the command's
    ///     whole process group, which is then Steam itself, maybe mid-update.
    private func start(_ arguments: [String], label: String, reportsProgress: Bool,
                       cancellable: Bool, environment: String) -> Task<CommandOutcome, Never>? {
        guard !isBusy(environment) else { return nil }
        markBusy(environment, label: label)
        activeCommands[environment] = arguments.first
        retries.removeValue(forKey: environment)
        setActivity(label + "…", for: environment)
        progresses.removeValue(forKey: environment)
        var progress: (@Sendable (String) -> Void)?
        if reportsProgress {
            progress = { [weak self] line in
                let fraction = ProgressLine.fraction(in: line)
                let message = ProgressLine.message(in: line)
                // Only a move ends there; an install goes on to download.
                let pastCancelling = arguments.first == "move-env"
                    && ProgressLine.endsCancellation(line)
                Task { @MainActor in
                    guard let self, self.isBusy(environment) else { return }
                    if pastCancelling { self.cancellableEnvironments.remove(environment) }
                    if let fraction { self.progresses[environment] = fraction }
                    // Keep the last real message while a bar is redrawing, so
                    // the text does not flicker between it and nothing.
                    if let message { self.setActivity(message, for: environment) }
                }
            }
        }
        let onProgress = progress
        let handle = RunningCommand()
        currentCommands[environment] = handle
        if cancellable { cancellableEnvironments.insert(environment) }
        let executable = manager
        return Task {
            let result = await CommandRunner.run(
                executable, arguments, onProgress: onProgress, handle: handle,
                environment: environment)
            cancellableEnvironments.remove(environment)
            progresses.removeValue(forKey: environment)
            currentCommands.removeValue(forKey: environment)
            if let command = arguments.first, Self.resizingCommands.contains(command) {
                sizesStale = true
            }
            // By how it ended, not by the button: the runtime exits 0 for a
            // move that got as far as removing the old copy.
            return CommandOutcome(result: result,
                                  cancelled: handle.wasCancelled && result.code != 0)
        }
    }

    /// Ends what `start` began. Whatever the caller starts next must follow
    /// on the same turn, so that no click can come in between.
    private func finish(_ environment: String) {
        busyEnvironments.remove(environment)
        activeCommands.removeValue(forKey: environment)
        activityNotes.removeValue(forKey: environment)
    }

    /// Runs a command and says how it went. The completion sees a fresh
    /// reading, so what it decides is not based on the state before.
    func run(
        _ arguments: [String],
        label: String,
        reportsProgress: Bool = false,
        cancellable: Bool = false,
        retryable: Bool = false,
        environment: String? = nil,
        completion: (@MainActor (Bool) -> Void)? = nil,
        successMessage: ((String) -> String)? = nil,
        failureOutput: (@MainActor (String) -> Void)? = nil
    ) {
        let environment = environment ?? selected
        guard let command = start(arguments, label: label, reportsProgress: reportsProgress,
                                  cancellable: cancellable, environment: environment)
        else { return }
        let pending = installingClients.removeValue(forKey: environment)
        Task {
            let outcome = await command.value
            let result = outcome.result
            await refreshNow()
            installing.remove(environment)
            var failed = result.code != 0
            if outcome.cancelled {
                failed = false
                setActivity(label + " cancelled", for: environment)
            } else if let client = pending {
                let outcome = InstallOutcome.judge(
                    state: clients.first { $0.id == client.id }?.state,
                    catalogueAnswered: catalogueAnswered, code: result.code, output: result.output)
                failed = outcome != .installed
                switch outcome {
                case .installed: setActivity(client.name + " installed", for: environment)
                case .stated(let reason): setActivity("Failed: " + reason, for: environment)
                case .unfinished:
                    setActivity(client.name + " did not finish installing", for: environment)
                case .notInstalled: setActivity(client.name + " was not installed", for: environment)
                }
            } else if result.code == 0 {
                setActivity(successMessage?(result.output) ?? label + " complete", for: environment)
            } else {
                setActivity("Failed: " + CommandFailure.explain(result.output, label: label),
                            for: environment)
                failureOutput?(result.output)
            }
            if retryable, failed {
                // A client install goes back through install() so its outcome
                // is judged by state again, and its place is decided afresh.
                retries[environment] = Retry { [weak self] in
                    guard let self else { return }
                    if let client = pending {
                        self.install(self.clients.first { $0.id == client.id } ?? client)
                    } else {
                        self.run(arguments, label: label, reportsProgress: reportsProgress,
                                 cancellable: cancellable, retryable: true,
                                 environment: environment, completion: completion,
                                 successMessage: successMessage)
                    }
                }
            }
            finish(environment)
            if !outcome.cancelled { completion?(result.code == 0) }
        }
    }

    func cancelCurrent() {
        cancel(selected)
    }

    func cancel(_ environment: String) {
        guard cancellableEnvironments.contains(environment) else { return }
        currentCommands[environment]?.cancel()
        setActivity("Cancelling…", for: environment)
    }

    /// For a command not shown in the selected game's status line, such as
    /// the engine download.
    func progress(in environment: String) -> Double? { progresses[environment] }
    func activity(in environment: String) -> String? { activities[environment] }
    func clearActivity(in environment: String) { activities.removeValue(forKey: environment) }
    func isCancellable(_ environment: String) -> Bool { cancellableEnvironments.contains(environment) }

    func stopSelected() {
        run(["stop"], label: "Stopping \(selectedName)")
    }

    func stop(_ client: GameClient) {
        run(["stop"], label: "Stopping \(client.name)", environment: client.id)
    }

    func showComponents() {
        showingComponents = true
        showingInstaller = true
    }

    /// `launch` under a handle, so quitting cancels it like any command
    /// rather than stopping the environment before Wine is up.
    private func launch(in target: String) async -> CommandResult {
        let handle = RunningCommand()
        currentCommands[target] = handle
        defer { currentCommands.removeValue(forKey: target) }
        return await CommandRunner.run(manager, ["launch"], onProgress: nil, handle: handle,
                                       environment: target)
    }

    func launchSelected() {
        let target = selected
        guard !isBusy(target), selectedIsInstalled, supported else { return }
        let name = selectedName
        markBusy(target, label: "Opening \(name)")
        setActivity("Opening \(name)…", for: target)
        let paths = processPaths(for: target)
        markUsed(target)
        Task {
            let result = await launch(in: target)
            guard result.code == 0 else {
                busyEnvironments.remove(target)
                refresh()
                setActivity("Failed: " + (result.output.isEmpty ? "unknown error" : result.output),
                            for: target)
                return
            }

            setActivity("\(name) is starting…", for: target)
            for _ in 0..<40 {
                if Self.wineWindowIsVisible(in: paths) {
                    refresh()
                    // Wine can create its first window behind the manager. A
                    // successful launch must present that window, not merely
                    // change the button to Stop while the player
                    // still sees GameBeyond. Chromium launchers can replace
                    // their bootstrap window with a different Wine process a
                    // moment later, so raise the current window a few times
                    // while that hand-off settles. This must be activate-only:
                    // a temporary window gap is normal during the hand-off and
                    // is not permission to launch the executable again.
                    for presentationAttempt in 0..<4 {
                        Self.visibleWineApplication(in: paths)?
                            .activate(options: [.activateAllWindows])
                        if presentationAttempt < 3 {
                            try? await Task.sleep(for: .seconds(1))
                        }
                    }
                    busyEnvironments.remove(target)
                    setActivity("\(name) is running", for: target)
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }

            refresh()
            busyEnvironments.remove(target)
            setActivity(isRunning(target)
                ? "\(name) is running; its window is still loading"
                : "\(name) did not start", for: target)
        }
    }

    /// Always through Steam's own -applaunch: starting a game's executable
    /// directly skips Steam's handshake and hangs Source titles on loading.
    ///
    /// Home lists every environment's library, so the game names the
    /// environment to start it in. Using the selected one asked the wrong
    /// prefix — usually one with no Steam in it at all.
    func play(_ game: SteamGame) {
        let target = game.environment.isEmpty ? selected : game.environment
        if let folder = game.titleFolder {
            run(["play-title", folder], label: "Starting " + game.name, environment: target)
        } else if game.appID.isEmpty {
            // A game of your own has no Steam id: it is the environment's program.
            run(["launch"], label: "Starting " + game.name, environment: target)
        } else {
            // No Cancel: what it waits on is Steam starting, which Cancel
            // would kill along with the command.
            run(["play", game.appID], label: "Starting " + game.name,
                reportsProgress: true, environment: target)
        }
    }

    /// Whether this entry is running: a Steam game by name, a launcher's
    /// title by its own process, a game of your own by its environment. A
    /// title shares its launcher's environment, so that being up says nothing.
    func isRunning(_ game: SteamGame) -> Bool {
        guard isRunning(game.environment.isEmpty ? selected : game.environment) else {
            return false
        }
        if game.titleFolder != nil { return runningTitles.contains(game.id) }
        return game.appID.isEmpty || runningGame == game.name
    }

    /// The runtime owns the catalogue, so ask it rather than keeping a second
    /// copy of the vendors and their download URLs here.
    func loadClients() {
        guard clients.isEmpty else { return }
        // Through the full reading: the catalogue alone omits environments
        // made from the user's own installer, which dropped them from the
        // sidebar.
        refresh()
    }

    /// The environment belonging to a client, whether or not it is selected.
    func wrapper(for client: GameClient) -> String {
        "\(environmentsRoot)/\(client.id).app"
    }

    var selectedClient: GameClient? { clients.first { $0.id == selected } }
    var selectedName: String { selectedClient?.name ?? "Steam" }
    var isInstallingSelected: Bool { installing.contains(selected) }
    /// Whether the selected client is installed in its own environment.
    /// `steamInstalled` from the runtime only ever describes Steam, which is
    /// wrong for every other environment.
    var selectedIsInstalled: Bool {
        selectedClient.map(\.installed) ?? steamInstalled
    }

    var selectedIsCustom: Bool {
        selectedClient != nil && !cataloguedClientIDs.contains(selected)
    }

    var selectedNeedsLaunchExecutable: Bool {
        wrapperExists && selectedIsCustom && selectedFiles?.launchExecutable == nil
    }

    var selectedFiles: EnvironmentFiles? { environmentFiles[selected] }

    /// Environments, most recently played first. One being built goes first:
    /// it is what the click just asked for.
    var environmentClients: [GameClient] {
        ClientSections.environments(clients, installing: installing)
            .sorted { a, b in
                let aBuilding = installing.contains(a.id)
                let bBuilding = installing.contains(b.id)
                if aBuilding != bBuilding { return aBuilding }
                let aUsed = lastUsed[a.id] ?? .distantPast
                let bUsed = lastUsed[b.id] ?? .distantPast
                if aUsed != bUsed { return aUsed > bUsed }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
    }

    var installableClients: [GameClient] {
        ClientSections.available(clients, installing: installing)
    }

    /// Selecting an environment shows its page and re-reads everything for it.
    func select(_ id: String) {
        showingHome = false
        showingCustom = false
        changeSelection(to: id)
    }

    /// The one place `selected` changes. Its settings come from its own last
    /// reading or are greyed until one arrives, never the previous game's.
    func changeSelection(to id: String) {
        guard selected != id else { return }
        selected = id
        runningGame = nil
        if let remembered = readings[id] {
            applyDetails(remembered)
        } else {
            detailsLoaded = false
        }
        refresh()
    }

    /// Where to go when the selected game goes away: another that can be
    /// opened, not one on an unplugged disk.
    private func fallbackSelection(excluding id: String) -> String {
        clients.first { $0.id != id && $0.hasEnvironment && $0.state != .offline }?.id ?? "steam"
    }

    func showHome() {
        showingHome = true
        showingCustom = false
        refresh()
    }

    /// A new name for the sidebar and the page; the folder keeps its id.
    func rename(_ client: GameClient) {
        guard !isBusy(client.id) else { return }
        let alert = NSAlert()
        alert.messageText = "Rename \(client.name)"
        alert.informativeText = "Only the name changes. Everything installed stays where it is."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = client.name
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != client.name else { return }
        run(["rename-env", name], label: "Renaming " + client.name, environment: client.id)
    }

    /// Moves an environment's files to a folder of your choosing, such as an
    /// external disk. The runtime leaves a link in its place.
    func move(_ client: GameClient) {
        let panel = NSOpenPanel()
        panel.title = "Move \(client.name)"
        panel.message = "Choose a folder, such as one on an external disk. "
            + "The disk must be APFS or Mac OS Extended."
        panel.prompt = "Move Here"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Where it goes is now the user's choice, not the folder for new games.
        unplacedClients.remove(client.id)
        run(["move-env", url.path], label: "Moving " + client.name,
            reportsProgress: true, cancellable: true, environment: client.id)
    }

    func moveBack(_ client: GameClient) {
        unplacedClients.remove(client.id)
        run(["move-env", environmentsRoot], label: "Moving " + client.name + " back",
            reportsProgress: true, cancellable: true, environment: client.id)
    }

    func isMoved(_ client: GameClient) -> Bool {
        environmentFiles[client.id]?.isMoved ?? false
    }

    /// The external disk an environment is on, by name, also while unplugged;
    /// nil on this Mac.
    func diskName(of client: GameClient) -> String? {
        environmentFiles[client.id]?.diskName
    }

    func remove(_ client: GameClient) {
        guard !isBusy(client.id) else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        // With its disk unplugged the runtime can only drop the link; saying
        // it deletes everything was untrue and alarming.
        let offline = client.state == .offline
        if offline {
            alert.messageText = "Forget \(client.name)?"
            alert.informativeText = "It leaves your library. Its files stay on "
                + (diskName(of: client) ?? "its disk") + ", as they are."
            alert.addButton(withTitle: "Forget")
        } else {
            alert.messageText = "Remove \(client.name)?"
            alert.informativeText = "This deletes everything installed in it. "
                + "Your other games are untouched."
            alert.addButton(withTitle: "Remove")
        }
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        unplacedClients.remove(client.id)
        run(["remove-env", client.id],
            label: (offline ? "Forgetting " : "Removing ") + client.name,
            environment: client.id)
        if selected == client.id { changeSelection(to: fallbackSelection(excluding: client.id)) }
    }

    /// Set while a client install runs, so its outcome can be judged from the
    /// state afterwards rather than from an exit code. These installers hand
    /// off to a vendor's own setup, which succeeds as a process even when the
    /// user cancels it or it stalls partway.
    private var installingClients: [String: GameClient] = [:]
    /// Launchers whose environment has not reached where new games are kept,
    /// remembered across launches so Finish Installing after a relaunch still
    /// goes there rather than quietly to this Mac. One leaves it once a
    /// reading sees it moved, on a finished install, and on Move, Move Back
    /// and Remove: from then on it stays where it is.
    var unplacedClients = Set(UserDefaults.standard.stringArray(
        forKey: "unplacedEnvironments") ?? []) {
        didSet { UserDefaults.standard.set(Array(unplacedClients), forKey: "unplacedEnvironments") }
    }

    /// One rule wherever Install is pressed: a launcher with no environment
    /// yet, or one whose environment never got there, goes where new games
    /// are kept as chosen now. Try Again therefore follows a changed choice.
    /// With that folder's disk unplugged it goes to this Mac, says so, and
    /// stays there once installed; Move… takes it to the disk later.
    func install(_ client: GameClient) {
        guard !isBusy(client.id) else { return }
        if client.state == .available { unplacedClients.insert(client.id) }
        let placing = unplacedClients.contains(client.id) && !isMoved(client)
        let folder = placing ? newEnvironmentDestination : nil
        let unplugged = placing ? unpluggedFolder : nil
        installingClients[client.id] = client
        // Show the environment and switch to it before the runtime has built
        // anything, so the click has an immediate effect.
        installing.insert(client.id)
        select(client.id)
        var arguments = ["install-client", client.id]
        if let folder { arguments += ["--in", folder] }
        run(arguments, label: "Installing " + client.name, reportsProgress: true,
            cancellable: true, retryable: true, environment: client.id) { [weak self] succeeded in
                guard let self, succeeded else { return }
                self.unplacedClients.remove(client.id)
            }
        if let unplugged { notePlacedOnThisMac(client.id, unplugged: unplugged) }
    }

    /// Sizes offered for the Wine desktop Steam runs in. "off" lets Steam use
    /// native windows, at the risk of its login dialog landing off-screen.
    static let desktopSizes = ["1280x800", "1600x1000", "1920x1200", "2560x1600", "off"]

    func setDesktop(_ value: String) {
        guard !busy else { return }
        desktop = value
        run(["desktop", value], label: "Changing the screen size")
    }

    /// Reporting an older Windows is the usual first thing to try when an
    /// installer refuses to run or a game misbehaves.
    static let windowsVersions = [
        ("win10", "Windows 10"),
        ("win81", "Windows 8.1"),
        ("win7", "Windows 7"),
        ("winxp", "Windows XP"),
    ]

    var windowsLabel: String {
        Self.windowsVersions.first { $0.0 == windows }?.1 ?? "Windows 10"
    }

    func setWindows(_ value: String) {
        guard !busy else { return }
        windows = value
        run(["windows", value], label: "Changing the Windows version")
    }

    func setMSync(_ enabled: Bool) {
        guard !busy else { return }
        msync = enabled
        run(["msync", enabled ? "on" : "off"], label: "Updating multithreading")
    }

    /// Changes the prefix itself, so like every other setting it needs the
    /// environment stopped; the next status read reports what actually applied.
    func setHomeAccess(_ enabled: Bool) {
        guard !busy, !running else { return }
        homeAccess = enabled
        run(["home-access", enabled ? "on" : "off"],
            label: enabled ? "Sharing your Mac folders" : "Unsharing your Mac folders")
    }

    func setRetina(_ enabled: Bool) {
        guard !busy, !running else { return }
        retina = enabled
        run(["retina", enabled ? "on" : "off"], label: "Changing sharpness")
    }

    func setDLSS(_ enabled: Bool) {
        guard !busy, !running else { return }
        dlss = enabled
        run(["dlss", enabled ? "on" : "off"], label: "Changing DLSS")
    }

    func openPrefix() {
        NSWorkspace.shared.open(URL(fileURLWithPath: prefix))
    }

    func openPrefix(of client: GameClient) {
        NSWorkspace.shared.open(URL(fileURLWithPath: wrapper(for: client) + "/Contents/drive_c"))
    }

    /// The last thing that happened went wrong, and should look like it. A
    /// failed install says why beside its Try Again, whatever the words.
    var activityFailed: Bool { visibleActivity.hasPrefix("Failed") || canRetry }

    /// Selects a disc for the environment and mounts it now. Selecting another
    /// image replaces the association; later launches mount that image again.
    func chooseEnvironmentDisc() {
        guard wrapperExists, !busy else { return }
        let panel = NSOpenPanel()
        panel.title = "Select a CD/DVD image for \(selectedName)"
        panel.message = "The image will be mounted as drive D: whenever this "
            + "environment launches."
        panel.prompt = "Select"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["iso", "img", "dmg", "cdr"].compactMap {
            UTType(filenameExtension: $0)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run(["disc", url.path], label: "Mounting " + url.lastPathComponent,
            environment: selected)
    }

    var selectedDiscImage: String? { selectedFiles?.discImage }

    var selectedDiscName: String? {
        selectedDiscImage.map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    var selectedDiscIsMounted: Bool { selectedFiles?.discMounted ?? false }

    func setEnvironmentDiscMounted(_ mounted: Bool) {
        guard !busy, selectedDiscImage != nil else { return }
        run(["disc", mounted ? "mount" : "eject"],
            label: mounted ? "Mounting CD/DVD" : "Ejecting CD/DVD",
            environment: selected)
    }

    func clearEnvironmentDisc() {
        guard !busy, selectedDiscImage != nil else { return }
        run(["disc", "clear"], label: "Clearing CD/DVD", environment: selected)
    }

    /// A custom installer can put several helper executables in its prefix, so
    /// the user makes the final, unambiguous choice of what Launch should run.
    func chooseLaunchExecutable() {
        guard wrapperExists, !busy, let client = selectedClient else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose what \(selectedName) launches"
        panel.message = "Choose the game's main .exe inside this environment, "
            + "or a .bat or shortcut that starts it."
        panel.prompt = "Use for Launch"
        panel.directoryURL = URL(fileURLWithPath: wrapper(for: client) + "/Contents/drive_c")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["exe", "bat", "cmd", "lnk"]
            .compactMap { UTType(filenameExtension: $0) }
        // A shortcut is a file to choose, not a link for the panel to follow.
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run(["program", url.path], label: "Remembering what starts the game",
            environment: selected)
    }

    @Published var showingLogs = false

    private var logFolders: [String] { EnvironmentFiles.logFolders(wrapper: wrapper) }

    func openLogs() {
        guard let path = logFolders.first(where: FileManager.default.fileExists(atPath:)) else {
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// Logs with something in them, most recently written first. Read when
    /// the logs are opened; `hasLogs` comes from the last reading.
    var logFiles: [URL] { EnvironmentFiles.logFiles(wrapper: wrapper) }

    var hasLogs: Bool { selectedFiles?.hasLogs ?? false }

    static let wineWindowOwners: Set<String> = ["wine", "GameBeyond"]

    /// - Parameter environment: which environment's window to raise. Home's
    ///   shelf spans every environment, so it names one rather than relying on
    ///   whichever happens to be selected.
    func bringSteamForward(environment: String? = nil) {
        let target = environment ?? selected
        let client = clients.first { $0.id == target }
        let name = client?.name ?? selectedName
        let paths = processPaths(for: target)
        if let application = Self.visibleWineApplication(in: paths) {
            application.activate(options: [.activateAllWindows])
            setActivity("\(name) is already running", for: target)
        } else if isRunning(target), client?.installed ?? selectedIsInstalled,
                  !isBusy(target) {
            // Some singleton launchers minimize their UI after an updater
            // hand-off. macOS activation cannot restore a window that the
            // Windows application itself minimized, but starting the launcher
            // again asks its existing instance to show that window.
            markBusy(target, label: "Restoring \(name)")
            setActivity("Restoring \(name)…", for: target)
            Task {
                let result = await launch(in: target)
                guard result.code == 0 else {
                    busyEnvironments.remove(target)
                    setActivity("Failed: " + (result.output.isEmpty
                        ? "could not restore the window" : result.output), for: target)
                    return
                }
                for _ in 0..<20 {
                    if let application = Self.visibleWineApplication(in: paths) {
                        application.activate(options: [.activateAllWindows])
                        busyEnvironments.remove(target)
                        setActivity("\(name) is already running", for: target)
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                busyEnvironments.remove(target)
                setActivity("\(name) is running, but its window stayed minimized",
                            for: target)
            }
        } else {
            setActivity("\(name) is running, but no visible window was found",
                        for: target)
        }
    }

    /// Creation is a destination like a client, not a modal: it gathers every
    /// way to make a new environment in one place.
    @Published var showingCustom = false

    /// Which part of a game's page is showing.
    enum GameTab: String, CaseIterable { case games = "Games", settings = "Settings", advanced = "Advanced" }
    @Published var gameTab = GameTab.games

    /// The name typed for an environment made from a local installer or image.
    @Published var newEnvironmentName = ""
    /// Which compatibility profile a new environment gets. Modern by default;
    /// legacy is a prefix property fixed at creation, not something later
    /// commands can change.
    @Published var newEnvironmentProfile = EnvironmentProfile.modern
    /// Where new environments are kept; nil is the default folder on this Mac.
    /// Remembered between launches: it is chosen once, for a disk, not per game.
    @Published var newEnvironmentFolder: URL? = UserDefaults.standard
        .string(forKey: GameBeyondModel.folderKey).map(URL.init(fileURLWithPath:)) {
        didSet {
            UserDefaults.standard.set(newEnvironmentFolder?.path, forKey: Self.folderKey)
            // Just chosen, so there; the next reading says otherwise if not.
            newEnvironmentFolderReachable = true
            newEnvironmentFolderFreeBytes = nil
            refresh()
        }
    }

    private static let folderKey = "newEnvironmentFolder"

    /// Whether the chosen folder's disk is connected, as last read; taken
    /// to be until the first reading says otherwise, so launch never waits
    /// on that disk.
    @Published var newEnvironmentFolderReachable = true
    @Published var newEnvironmentFolderFreeBytes: Int64?

    /// Where a new game actually goes: the chosen folder while its disk is
    /// connected; with it unplugged, this Mac rather than a failure. One
    /// added meanwhile stays on this Mac; the choice applies again to games
    /// added once the disk is back.
    var newEnvironmentDestination: String? {
        newEnvironmentFolderReachable ? newEnvironmentFolder?.path : nil
    }

    /// The chosen folder's disk, by name, while it is unplugged.
    var unpluggedFolder: String? {
        guard let folder = newEnvironmentFolder, !newEnvironmentFolderReachable else { return nil }
        return EnvironmentFiles.diskName(ofPath: folder.path) ?? folder.lastPathComponent
    }

    var newEnvironmentFolderName: String {
        guard let folder = newEnvironmentFolder else { return "This Mac" }
        let name = folder.lastPathComponent
        let place = EnvironmentFiles.diskName(ofPath: folder.path)
            .flatMap { $0 == name ? nil : $0 + " › " + name } ?? name
        return newEnvironmentFolderReachable ? place : place + " (not connected)"
    }

    /// A launcher from the catalogue, as opposed to a game of your own.
    func isLauncher(_ client: GameClient) -> Bool { cataloguedClientIDs.contains(client.id) }

    /// The disk the selected environment is on, by name, and whether it is
    /// connected: an unplugged one is not "This Mac".
    var selectedLocationName: String {
        guard let files = selectedFiles, let disk = files.diskName else { return "This Mac" }
        return files.connected ? disk : disk + ", not connected"
    }

    /// Its size; the room left on its disk is in the status bar.
    var selectedStorageDetail: String? {
        guard let client = selectedClient else { return nil }
        return environmentSizes[client.id].flatMap {
            $0 > 0 ? $0.formatted(.byteCount(style: .file)) : nil
        }
    }

    /// What a game of your own starts from, as a file name.
    var selectedLaunchTarget: String? {
        selectedFiles?.launchExecutable.map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    func chooseNewEnvironmentFolder() {
        let panel = NSOpenPanel()
        panel.title = "Where to Keep New Games"
        panel.message = "Choose a folder, such as one on an external disk. "
            + "The disk must be APFS or Mac OS Extended."
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        newEnvironmentFolder = url
    }

    func showCustom() {
        showingCustom = true
        showingHome = false
    }

    var canInstallCustom: Bool {
        !newEnvironmentName.trimmingCharacters(in: .whitespaces).isEmpty
            && newEnvironmentNameProblem == nil && !installsBlocked
    }

    /// The runtime keys environments by the id made from the name, so a name
    /// with no id, or one already taken by a game or a launcher, cannot be used.
    var newEnvironmentNameProblem: EnvironmentIdentity.NameProblem? {
        EnvironmentIdentity.problem(
            withName: newEnvironmentName,
            launchers: clients.filter { cataloguedClientIDs.contains($0.id) },
            existing: Set(clients.filter(\.hasEnvironment).map(\.id)).union(installing),
            unfinished: Set(clients.filter {
                $0.hasEnvironment && $0.state != .offline && !$0.playable && !isLauncher($0)
                    && !installing.contains($0.id)
            }.map(\.id)))
    }

    /// Why the add sheet's name cannot be used, in a player's words.
    var newEnvironmentNameMessage: String? {
        switch newEnvironmentNameProblem {
        case nil: nil
        case .noLetters: "Use at least one letter from A to Z or a number in the name."
        case .launcher(let name): "\(name) is a launcher. Add it from the list instead."
        case .taken: "A game with this name is already in your library."
        case .unfinished: "A game with this name is in your library but not ready to play. "
            + "Remove it from your library to add it again, or use another name."
        }
    }

    /// Why the last try to add the file in the sheet failed.
    @Published var addFailure: String?

    func chooseWindowsInstaller() {
        pickInstaller(
            title: "Choose a Windows installer",
            message: "Choose an .exe or .msi to install as a new game.",
            extensions: ["exe", "msi"])
    }

    func chooseDiscImage() {
        pickInstaller(
            title: "Choose a disc image",
            message: "Choose an .iso, .img, .dmg or .cdr to install from.",
            extensions: ["iso", "img", "dmg", "cdr"])
    }

    /// The file chosen on the creation screen, waiting for its name and place
    /// to be confirmed.
    @Published var pendingInstaller: URL?

    /// The file comes first: its name suggests the game's, so nothing has to
    /// be typed before the real choice can be made.
    private func pickInstaller(title: String, message: String, extensions: [String]) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.prompt = "Choose"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        newEnvironmentName = EnvironmentIdentity.suggestedName(forInstaller: url)
        newEnvironmentProfile = .modern
        addFailure = nil
        pendingInstaller = url
    }

    func cancelPendingInstaller() {
        pendingInstaller = nil
        newEnvironmentName = ""
        newEnvironmentProfile = .modern
        addFailure = nil
    }

    /// What one add was asked to do, kept by that add: the sheet is free for
    /// the next game the moment Add is pressed, and finishing never touches it.
    struct AddRequest: Identifiable {
        /// The environment id the runtime makes from the name.
        let id: String
        let name: String
        let file: URL
        let profile: EnvironmentProfile
    }

    /// An add that did not happen: a reason, or nil when it was cancelled.
    /// Shown wherever the user is, until dismissed or tried again.
    struct AddProblem: Identifiable {
        let request: AddRequest
        let reason: String?
        var id: String { request.id }
    }
    @Published var addProblems: [AddProblem] = []

    /// Installs something the catalogue does not cover. It always gets a new
    /// environment so programs, settings and redistributables cannot collide.
    func addPendingInstaller() {
        guard canInstallCustom, let file = pendingInstaller else { return }
        let name = newEnvironmentName.trimmingCharacters(in: .whitespaces)
        let request = AddRequest(id: EnvironmentIdentity.identifier(for: name), name: name,
                                 file: file, profile: newEnvironmentProfile)
        let id = request.id
        guard !isBusy(id) else { return }
        let folder = newEnvironmentDestination
        let unplugged = folder == nil ? unpluggedFolder : nil
        cancelPendingInstaller()
        addProblems.removeAll { $0.id == id }

        // Switch immediately, before cloning starts. The placeholder uses the
        // same id the runtime will create, so the centre column and progress
        // belong to the new environment instead of the previously selected one.
        // Its id is never a catalogue row's, so no launcher is displaced.
        placeholders.append(GameClient(id: id, name: name, state: .incomplete))
        setClients(runtimeClients)
        installing.insert(id)
        select(id)
        var arguments = ["new-env", name]
        if request.profile != .modern { arguments += ["--profile", request.profile.rawValue] }
        if let folder { arguments += ["--in", folder] }
        // A base can take minutes to build, and a copy to another disk longer.
        guard let creating = start(arguments, label: "Setting up Windows for \(name)",
                                   reportsProgress: true, cancellable: true,
                                   environment: id) else {
            abandonNewGame(id)
            return
        }
        if let unplugged { notePlacedOnThisMac(id, unplugged: unplugged) }
        Task {
            let outcome = await creating.value
            let created = outcome.result.code == 0
                && EnvironmentIdentity.createdIdentifier(from: outcome.result.output) == id
            // The completion sees a fresh reading, so on a first add the
            // choice of what starts the game is offered, not skipped.
            await refreshNow()
            finish(id)
            guard created else {
                abandonNewGame(id)
                report(AddProblem(
                    request: request,
                    reason: outcome.cancelled ? nil : outcome.result.code == 0
                        ? "GameBeyond could not name the new game."
                        : CommandFailure.explain(outcome.result.output, label: "Adding " + name)))
                return
            }
            run(["run-installer", file.path],
                label: "Installing " + file.deletingPathExtension().lastPathComponent,
                reportsProgress: true, cancellable: true, retryable: true,
                environment: id) { succeeded in
                    guard succeeded, self.selected == id, !self.showingHome,
                          !self.showingCustom else { return }
                    self.chooseLaunchExecutable()
                }
        }
    }

    /// A failure goes straight back to the sheet, same file, name and reason,
    /// when the user is on Add a Game with no other file waiting there.
    /// Anywhere else, or when cancelled, it is a notice that stays.
    private func report(_ problem: AddProblem) {
        if problem.reason != nil, showingCustom, pendingInstaller == nil {
            tryAgain(problem)
        } else {
            addProblems.append(problem)
        }
    }

    /// Back to the sheet with what that add was given, so trying again needs
    /// no second trip to Finder. Never over another file waiting there.
    func tryAgain(_ problem: AddProblem) {
        guard pendingInstaller == nil else { return }
        dismiss(problem)
        showCustom()
        newEnvironmentName = problem.request.name
        newEnvironmentProfile = problem.request.profile
        addFailure = problem.reason
        pendingInstaller = problem.request.file
    }

    func dismiss(_ problem: AddProblem) {
        addProblems.removeAll { $0.id == problem.id }
    }

    /// A game that was never made leaves no row behind, and the window goes
    /// back to Add a Game if it was showing it.
    private func abandonNewGame(_ id: String) {
        placeholders.removeAll { $0.id == id }
        setClients(runtimeClients)
        installing.remove(id)
        activities.removeValue(forKey: id)
        guard selected == id else { return }
        let onPage = !showingHome && !showingCustom
        changeSelection(to: fallbackSelection(excluding: id))
        if onPage { showCustom() }
    }

    /// Only launchers without an environment are offered on the creation
    /// screen. Keep that invariant at the action boundary as well as in UI.
    func createEnvironment(for client: GameClient) {
        guard client.state == .available else { return }
        install(client)
    }
}
