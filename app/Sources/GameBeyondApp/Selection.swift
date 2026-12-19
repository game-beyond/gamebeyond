import AppKit
import GameBeyondCore

extension GameBeyondModel {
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
        showingSettings = false
        changeSelection(to: id)
    }

    /// A game's or launcher's own page, rather than Home, Add or Settings.
    var showingGame: Bool { !showingHome && !showingCustom && !showingSettings }

    func showSettings() {
        showingSettings = true
        showingHome = false
        showingCustom = false
    }

    /// The one place `selected` changes. Its settings come from its own last
    /// reading or are greyed until one arrives, never the previous game's.
    func changeSelection(to id: String) {
        guard selected != id else { return }
        selected = id
        gameTab = .games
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
    func fallbackSelection(excluding id: String) -> String {
        clients.first { $0.id != id && $0.hasEnvironment && $0.state != .offline }?.id ?? "steam"
    }

    func showHome() {
        showingHome = true
        showingCustom = false
        showingSettings = false
        refresh()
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
}
