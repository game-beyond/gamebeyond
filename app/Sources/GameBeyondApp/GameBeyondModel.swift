import AppKit
import GameBeyondCore
import SwiftUI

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
    /// Update, Go Back and Keep, or finishing an update cut short
    @Published var engineUpdate = EngineUpdateOffer.none
    /// The selected game's engine, as its status names it; nil when unread.
    @Published var engine: String?
    @Published var homeAccess = false
    @Published var retina = false
    @Published var dlss = false
    /// The user's D3DMetal can do DLSS.
    @Published var dlssAvailable = false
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
    var placeholders: [GameClient] = []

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

    func markUsed(_ id: String) {
        lastUsed[id] = Date()
        UserDefaults.standard.set(lastUsed, forKey: "environmentLastUsed")
    }
    /// Operations are isolated by environment just like their Wine prefixes.
    /// Installing in one must not lock launch and settings in another.
    @Published var busyEnvironments: Set<String> = []
    @Published var activities: [String: String] = [:]
    /// Beside a command's progress, for as long as it runs: why it is going
    /// where it is going. Progress lines replace the activity within seconds.
    @Published var activityNotes: [String: String] = [:]
    var activityNote: String? { activityNotes[selected] }

    /// A new game is going to this Mac only because the chosen folder's disk
    /// is unplugged, and stays there once made.
    func notePlacedOnThisMac(_ environment: String, unplugged disk: String) {
        activityNotes[environment] = "Going to this Mac, as \(disk) is not connected"
    }
    @Published var progresses: [String: Double] = [:]
    @Published var cancellableEnvironments: Set<String> = []
    /// Every running command, cancellable or not: quitting cancels them all.
    var currentCommands: [String: RunningCommand] = [:]
    /// What each busy environment is doing, such as "Downloading the Windows
    /// engine", for the quit prompt. Only read for environments still busy.
    var busyLabels: [String: String] = [:]
    /// The runtime command each busy environment is running, such as
    /// "move-env", from its start until its completion has run.
    var activeCommands: [String: String] = [:]
    /// The install that last failed in each environment, to run again as is.
    @Published var retries: [String: Retry] = [:]

    /// Nothing can be added while the Mac lacks the engine or Rosetta, or
    /// while that is not known.
    var installsBlocked: Bool { system?.blocksInstalls ?? true }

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
    @Published var showingInstaller = false
    /// Collapsed by default: components are for the rare game that asks.
    @Published var showingComponents = false
    /// Which row the cursor is over. On the model rather than in `@State`,
    /// because the `@State` macro needs a SwiftUI plugin the Command Line
    /// Tools do not ship.
    @Published var hoveredRow: String?
    /// The button under the cursor inside a hovered row, kept apart so the
    /// row stays hovered while its button is.
    @Published var hoveredControl: String?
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
    /// it reads less often: each read starts several processes and wakes the
    /// games' disk, which drained the battery. Once a minute with nothing
    /// running; while a game plays in front, often enough to see it stop.
    func startPolling(every seconds: TimeInterval = 3) {
        poll?.invalidate()
        poll = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.readsInFlight == 0 else { return }
                guard Date().timeIntervalSince(self.lastPoll) >= self.backgroundPollInterval
                else { return }
                self.lastPoll = Date()
                self.refresh()
            }
        }
        poll?.tolerance = 1
    }

    static let idlePollInterval: TimeInterval = 60
    static let playingPollInterval: TimeInterval = 15

    /// Zero while the window is in front or a command runs: every tick reads.
    private var backgroundPollInterval: TimeInterval {
        guard !NSApp.isActive, busyEnvironments.isEmpty else { return 0 }
        return runningEnvironments.isEmpty ? Self.idlePollInterval : Self.playingPollInterval
    }
    private var lastPoll = Date.distantPast

    func stopPolling() {
        poll?.invalidate()
        poll = nil
    }

    func showComponents() {
        showingComponents = true
        showingInstaller = true
    }

    /// Set while a client install runs, so its outcome can be judged from the
    /// state afterwards rather than from an exit code. These installers hand
    /// off to a vendor's own setup, which succeeds as a process even when the
    /// user cancels it or it stalls partway.
    var installingClients: [String: GameClient] = [:]
    /// Launchers whose environment has not reached where new games are kept,
    /// remembered across launches so Finish Installing after a relaunch still
    /// goes there rather than quietly to this Mac. One leaves it once a
    /// reading sees it moved, on a finished install, and on Move, Move Back
    /// and Remove: from then on it stays where it is.
    var unplacedClients = Set(UserDefaults.standard.stringArray(
        forKey: "unplacedEnvironments") ?? []) {
        didSet { UserDefaults.standard.set(Array(unplacedClients), forKey: "unplacedEnvironments") }
    }

    @Published var showingLogs = false

    /// Creation is a destination like a client, not a modal: it gathers every
    /// way to make a new environment in one place.
    @Published var showingCustom = false
    /// The app's own settings, a page like Home.
    @Published var showingSettings = false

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

    /// Why the last try to add the file in the sheet failed.
    @Published var addFailure: String?

    /// The file chosen on the creation screen, waiting for its name and place
    /// to be confirmed.
    @Published var pendingInstaller: URL?

    @Published var addProblems: [AddProblem] = []

}
