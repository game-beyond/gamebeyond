import Foundation
import GameBeyondCore
import Sparkle

/// Sparkle obeys the quit rule: an update installs when the app quits, and
/// its relaunch waits while a game runs or a command is busy, since
/// relaunching stops every game and cancels every command.
@MainActor
final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
    private let model: GameBeyondModel
    private var waiting: Task<Void, Never>?

    init(model: GameBeyondModel) {
        self.model = model
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        UpdatePreferences.channels(
            from: UserDefaults.standard.string(forKey: UpdatePreferences.channelKey),
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        UpdatePreferences.feed(
            from: UserDefaults.standard.string(forKey: UpdatePreferences.feedKey))
    }

    /// Keeps Sparkle's own reminder; it installs on quit either way.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        false
    }

    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard let warning = model.quitWarning() else { return false }
        let version = item.displayVersionString
        model.updateWaiting = warning.updateWaiting(version: version)
        waiting?.cancel()
        waiting = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { return }
                if let warning = self.model.quitWarning() {
                    self.model.updateWaiting = warning.updateWaiting(version: version)
                    continue
                }
                self.model.updateWaiting = nil
                installHandler()
                return
            }
        }
        return true
    }
}
