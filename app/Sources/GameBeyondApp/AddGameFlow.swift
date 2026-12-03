import AppKit
import GameBeyondCore
import UniformTypeIdentifiers

extension GameBeyondModel {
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
}
