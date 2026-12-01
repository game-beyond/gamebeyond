import AppKit
import GameBeyondCore
import SwiftUI

extension GameBeyondModel {
    /// Under its own key, like setup, so it shows in no game's status line.
    static let removeEverythingKey = "remove-all"

    func removeEverything() {
        guard !isAnythingBusy else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Remove everything GameBeyond put on this Mac?"
        alert.informativeText = "This deletes every game you added, the games installed in them "
            + "and their saves, the Windows engine and your copy of Apple's D3DMetal. "
            + "It does not delete the GameBeyond app itself, or games on disks that are not "
            + "connected. This cannot be undone."
        let remove = alert.addButton(withTitle: "Remove Everything")
        remove.hasDestructiveAction = true
        // return cancels: removing takes a click on the button itself
        remove.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        run(["remove-all", "--yes"], label: "Removing everything",
            environment: Self.removeEverythingKey,
            completion: { [weak self] removed in
                guard let self else { return }
                for key in [Self.engineDownload, Self.rosettaSetup, Self.d3dmetalSetup] {
                    self.clearActivity(in: key)
                }
                if removed {
                    self.changeSelection(to: "steam")
                    self.forgetPreferences()
                }
                self.loadSystemReport()
                // the row cuts its line short, and what was left is named in it
                let ended = NSAlert()
                ended.messageText = removed ? "Removed" : "Not everything was removed"
                ended.informativeText = self.activity(in: Self.removeEverythingKey) ?? ""
                ended.runModal()
            },
            successMessage: RemoveEverything.outcome)
    }

    /// The app's own settings, kept by macOS under its bundle identifier.
    private func forgetPreferences() {
        lastUsed = [:]
        unplacedClients = []
        newEnvironmentFolder = nil
        guard let domain = Bundle.main.bundleIdentifier else { return }
        UserDefaults.standard.removePersistentDomain(forName: domain)
    }
}

/// The way to undo everything GameBeyond did, short of finding its folder.
struct RemoveEverythingRow: View {
    @ObservedObject var model: GameBeyondModel

    private var key: String { GameBeyondModel.removeEverythingKey }

    var body: some View {
        DetailRow(title: "Remove everything", symbol: "trash",
                  detail: model.activity(in: key)
                      ?? "Every game, its saves, the engine and your D3DMetal copy.") {
            if model.isBusy(key) {
                ProgressView().controlSize(.small)
            } else {
                Button("Remove Everything…", role: .destructive) { model.removeEverything() }
                    .disabled(model.isAnythingBusy)
            }
        }
    }
}
