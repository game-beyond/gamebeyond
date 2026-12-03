import AppKit
import GameBeyondCore

extension GameBeyondModel {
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

    func markBusy(_ environment: String, label: String) {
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

    func setActivity(_ message: String, for environment: String) {
        activities[environment] = message
    }

    /// The activity, if it belongs to what is being shown.
    var visibleActivity: String {
        showingHome ? "Ready" : activities[selected] ?? "Ready"
    }
    /// Commands after which sizes are measured again.
    private static let resizingCommands: Set<String> = [
        "install-client", "new-env", "run-installer", "move-env", "remove-env",
        "remove-all",
    ]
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
    func start(_ arguments: [String], label: String, reportsProgress: Bool,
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
    func finish(_ environment: String) {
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
        successMessage: ((String) -> String)? = nil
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

    /// The last thing that happened went wrong, and should look like it. A
    /// failed install says why beside its Try Again, whatever the words.
    var activityFailed: Bool { visibleActivity.hasPrefix("Failed") || canRetry }
}
