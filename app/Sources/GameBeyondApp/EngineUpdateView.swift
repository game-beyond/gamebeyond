import AppKit
import GameBeyondCore
import SwiftUI

extension GameBeyondModel {
    var engineUpdateRow: EngineUpdateRow? {
        EngineUpdateRow.make(game: selectedName, outdated: engineOutdated[selected],
                             previousEngine: previousEngine, running: running,
                             offline: selectedClient?.state == .offline,
                             failed: engineUpdateFailures[selected] != nil)
    }

    func updateEngine() {
        guard !busy else { return }
        let name = selectedName, target = selected
        let confirmation = EngineUpdateRow.updateConfirmation(game: name)
        guard confirm(confirmation.message, confirmation.detail, button: "Update") else { return }
        engineUpdateFailures[target] = nil
        run(["engine-update"], label: "Updating the Windows engine", reportsProgress: true,
            environment: target, successMessage: EngineUpdateRow.success(output:),
            failureOutput: { [weak self] output in self?.engineUpdateFailures[target] = output })
    }

    func goBackToPreviousEngine() {
        guard !busy else { return }
        let confirmation = EngineUpdateRow.goBackConfirmation
        guard confirm(confirmation.message, confirmation.detail, button: "Go Back") else { return }
        run(["engine-rollback"], label: "Going back to the previous Windows engine")
    }

    func keepEngineUpdate() {
        guard !busy else { return }
        run(["engine-keep"], label: "Keeping the new Windows engine")
    }

    func showEngineUpdateFailure() {
        let alert = NSAlert()
        alert.messageText = EngineUpdateRow.failure(game: selectedName)
        alert.informativeText = engineUpdateFailures[selected] ?? ""
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func confirm(_ message: String, _ detail: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// A game's own Windows engine: the offer of a newer one, and the way back.
struct EngineUpdateGroup: View {
    @ObservedObject var model: GameBeyondModel
    let row: EngineUpdateRow

    var body: some View {
        GroupBox {
            DetailRow(title: row.title, symbol: "arrow.triangle.2.circlepath.circle",
                      detail: row.detail) {
                ForEach(row.actions, id: \.self) { action in button(action) }
            }
            .padding(Layout.groupPadding)
        } label: {
            Label("Windows engine", systemImage: "cpu")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func button(_ action: EngineUpdateRow.Action) -> some View {
        switch action {
        case .update:
            Button("Update") { model.updateEngine() }
                .disabled(!row.actionable || model.busy)
        case .goBack:
            Button("Go Back") { model.goBackToPreviousEngine() }
                .disabled(!row.actionable || model.busy)
        case .keep:
            Button("Keep") { model.keepEngineUpdate() }
                .disabled(!row.actionable || model.busy)
        case .showDetails:
            Button("Show Details") { model.showEngineUpdateFailure() }
        }
    }
}
