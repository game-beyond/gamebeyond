import AppKit
import GameBeyondCore
import UniformTypeIdentifiers

extension GameBeyondModel {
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

    /// Only launchers without an environment are offered on the creation
    /// screen. Keep that invariant at the action boundary as well as in UI.
    func createEnvironment(for client: GameClient) {
        guard client.state == .available else { return }
        install(client)
    }
}
