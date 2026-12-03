import AppKit
import GameBeyondCore

extension GameBeyondModel {
    func isRunning(_ environment: String) -> Bool {
        runningEnvironments.contains(environment)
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

    func stopSelected() {
        run(["stop"], label: "Stopping \(selectedName)")
    }

    func stop(_ client: GameClient) {
        run(["stop"], label: "Stopping \(client.name)", environment: client.id)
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
}
