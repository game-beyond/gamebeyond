import GameBeyondCore

extension GameBeyondModel {
    /// What quitting would end, as the window shows it: each running game,
    /// each launcher or game of your own whose environment is up, and every
    /// busy command. Nil when nothing would be lost.
    func quitWarning() -> QuitWarning? {
        let environments = runningEnvironments.sorted().map { id in
            QuitWarning.Environment(
                name: clients.first { $0.id == id }?.name ?? id,
                games: allGames.filter { $0.environment == id && isRunning($0) }.map(\.name))
        }
        // the processes too: the last reading may be seconds old
        let playing = QuitWarning.playing(environments, processGame: Self.currentGame())
        return QuitWarning(playing: playing, busy: runningWork)
    }
}
