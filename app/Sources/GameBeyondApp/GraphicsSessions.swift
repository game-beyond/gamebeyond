import Foundation
import GameBeyondCore

/// A game being played, so how it ran can be asked for once it stops.
struct GameSession {
    let environment: String
    /// Empty for a game of your own: the environment is the game.
    let appID: String
    let name: String
    /// How the process list names it: Steam's folder for the game.
    let runningAs: String
    let start: Date
}

/// A suggestion after a slow session.
struct GraphicsNotice: Equatable {
    let environment: String
    let appID: String
    let name: String
    /// The choice that drew the session.
    let used: String
    let advice: GraphicsAdvice

    /// The choice the notice suggests.
    var suggested: String {
        switch advice {
        case .tryOther(let id, _, _): id
        case .goBack(let id, _, _): id
        case .stoppedEarly(let id): id
        }
    }
}

extension GameBeyondModel {
    var graphics: GraphicsOptions? { graphicsByEnvironment[selected] }

    private func graphicsOptions(for game: SteamGame) -> GraphicsOptions? {
        graphicsByEnvironment[game.environment.isEmpty ? selected : game.environment]
    }

    /// The layer drawing the game, its own choice or what Automatic means;
    /// nil when unknown.
    func graphicsLayer(for game: SteamGame) -> String? {
        GraphicsChain.layer(forGame: game.appID, options: graphicsOptions(for: game))
    }

    /// The selected game or launcher, for the status bar.
    var selectedChain: GraphicsChain {
        GraphicsChain(engine: engine,
                      layer: GraphicsChain.layer(forGame: "", options: graphics),
                      dlss: dlss, dlssAvailable: dlssAvailable)
    }

    /// The game's choice when it is not Automatic, so it is never hidden.
    func graphicsLabel(for game: SteamGame) -> String? {
        guard let options = graphicsOptions(for: game) else { return nil }
        let choice = game.appID.isEmpty
            ? options.environment.choice : options.choice(forGame: game.appID)
        return choice == "auto" ? nil : GraphicsChoice.name(choice)
    }

    /// Sets the environment's choice, which needs the environment stopped, or
    /// one launcher game's when `appID` is given, which mostly does not: the
    /// runtime refuses what waits for the launcher's start, or the game's end.
    func setGraphics(_ choice: String, environment: String? = nil, appID: String = "",
                     name: String? = nil,
                     completion: (@MainActor (Bool) -> Void)? = nil) {
        let target = environment ?? selected
        guard !isBusy(target), !appID.isEmpty || !isRunning(target) else { return }
        let game = appID.isEmpty ? [] : ["--game", appID]
        let label = "Changing graphics for " + (name ?? selectedName)
        run(["graphics", choice] + game,
            label: label,
            environment: target,
            completion: { [weak self] succeeded in
                self?.loadGraphics(for: [target])
                completion?(succeeded)
            },
            // such as D3DMetal games running faster once Steam restarts
            successMessage: { output in
                output.split(separator: "\n").last { $0.hasSuffix("restarts.") }.map(String.init)
                    ?? label + " complete"
            })
    }

    /// Home lists games from environments that may not be selected.
    func loadGraphics(for environments: Set<String>) {
        let executable = manager
        for environment in environments {
            Task {
                let output = await Task.detached(priority: .utility) {
                    await CommandRunner.run(executable, ["graphics", "--json"],
                                            environment: environment).output
                }.value
                graphicsByEnvironment[environment] = GraphicsOptions.parse(output)
            }
        }
    }

    /// Starts and ends sessions from the latest reading. A launcher game is
    /// seen only while its environment is selected; a game of your own is
    /// its environment, seen running in any.
    func trackSessions(games: [SteamGame]) {
        let now = Date()
        if let session = gameSessions[selected], !session.appID.isEmpty,
           runningGame != session.runningAs {
            endSession(selected)
        }
        if let running = runningGame, gameSessions[selected] == nil,
           let game = games.first(where: { $0.name == running || $0.installDirectory == running }) {
            gameSessions[selected] = GameSession(environment: selected, appID: game.appID,
                                                 name: game.name, runningAs: running,
                                                 start: now)
        }
        for environment in Array(gameSessions.keys) where !isRunning(environment) {
            endSession(environment)
        }
        for client in clients where !cataloguedClientIDs.contains(client.id)
            && client.playable && !installing.contains(client.id)
            && isRunning(client.id) && gameSessions[client.id] == nil {
            gameSessions[client.id] = GameSession(environment: client.id, appID: "",
                                                  name: client.name, runningAs: "",
                                                  start: now)
        }
    }

    /// Asks how the session ran. Anything missing, such as an older runtime
    /// without these commands, ends it quietly.
    private func endSession(_ environment: String) {
        guard let session = gameSessions.removeValue(forKey: environment) else { return }
        let executable = manager
        let since = String(Int(session.start.timeIntervalSince1970))
        Task {
            let (report, options) = await Task.detached(priority: .utility) {
                let performance = await CommandRunner.run(
                    executable, ["performance", "--since", since, "--json"],
                    environment: environment).output
                let graphics = await CommandRunner.run(
                    executable, ["graphics", "--json"], environment: environment).output
                return (PerformanceReport.parse(performance), GraphicsOptions.parse(graphics))
            }.value
            guard let report, let options,
                  let used = options.inUse(forGame: session.appID) else { return }
            graphicsByEnvironment[environment] = options
            let key = Self.historyKey(environment: environment, appID: session.appID)
            let review = GraphicsAdvisor.review(
                report, used: used, available: options.choices(forGame: session.appID),
                checked: options.games[session.appID]?.note != nil,
                history: Self.graphicsHistory(key))
            Self.saveGraphicsHistory(review.history, key: key)
            if let advice = review.advice {
                graphicsNotice = GraphicsNotice(environment: environment, appID: session.appID,
                                                name: session.name, used: used, advice: advice)
            }
        }
    }

    /// Applies what the notice suggests and, for a new try, remembers what to
    /// compare it with.
    func acceptGraphicsNotice() {
        guard let notice = graphicsNotice else { return }
        let options = graphicsByEnvironment[notice.environment]
        setGraphics(options?.choiceToSet(notice.suggested, forGame: notice.appID) ?? notice.suggested,
                    environment: notice.environment, appID: notice.appID,
                    name: notice.name) { [weak self] succeeded in
            guard let self, succeeded else { return }
            if case .tryOther = notice.advice {
                let key = Self.historyKey(environment: notice.environment, appID: notice.appID)
                var history = Self.graphicsHistory(key)
                history.switchedFrom = notice.used
                Self.saveGraphicsHistory(history, key: key)
            }
            if graphicsNotice == notice { graphicsNotice = nil }
        }
    }

    private static let historyDefaultsKey = "graphicsHistory"

    private static func historyKey(environment: String, appID: String) -> String {
        environment + ":" + appID
    }

    private static func allGraphicsHistory() -> [String: GraphicsHistory] {
        UserDefaults.standard.data(forKey: historyDefaultsKey)
            .flatMap { try? JSONDecoder().decode([String: GraphicsHistory].self, from: $0) } ?? [:]
    }

    private static func graphicsHistory(_ key: String) -> GraphicsHistory {
        allGraphicsHistory()[key] ?? GraphicsHistory()
    }

    private static func saveGraphicsHistory(_ history: GraphicsHistory, key: String) {
        var all = allGraphicsHistory()
        all[key] = history
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: historyDefaultsKey)
        }
    }
}

extension GraphicsChoice {
    /// The name without its vendor, where room is short: a poster's corner,
    /// the status bar.
    static func shortName(_ id: String) -> String {
        let full = name(id)
        return full.hasPrefix("Apple ") ? String(full.dropFirst("Apple ".count)) : full
    }
}
