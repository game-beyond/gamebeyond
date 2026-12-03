import AppKit
import GameBeyondCore
import SwiftUI

extension GameBeyondModel {
    func updateEngine() {
        let game = selectedName
        guard confirm(EngineUpdateOffer.updateQuestion(game: game), button: "Update") else { return }
        run(["engine-update"], label: "Updating the Windows engine", successMessage: { output in
            // a graphics choice the new engine lacks is worth more than "done"
            output.components(separatedBy: .newlines).first { $0.contains("isn't in the new engine") }
                ?? "Updated \(game)'s Windows engine"
        })
    }

    func goBackEngine() {
        var updated: Date?
        if case .updated(_, let on, _) = engineUpdate { updated = on }
        guard confirm(EngineUpdateOffer.goBackQuestion(game: selectedName, updated: updated), button: "Go Back") else { return }
        run(["engine-rollback", "--yes"], label: "Going back to the previous Windows engine")
    }

    func keepEngine() {
        guard confirm(EngineUpdateOffer.keepQuestion(game: selectedName), button: "Keep") else { return }
        run(["engine-keep"], label: "Keeping the new Windows engine")
    }

    func finishEngineUpdate() {
        run(["engine-recover"], label: "Finishing the last engine update")
    }

    func stayOnEngine() {
        guard confirm(EngineUpdateOffer.stayQuestion(game: selectedName), button: "Stay on This Engine") else { return }
        run(["engine-forget", "--yes"], label: "Dropping the last engine update's record")
    }

    private func confirm(_ question: (title: String, text: String), button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// The game's Windows engine: Update when a newer one is here, then Go Back
/// or Keep; Finish for an update that was cut short.
struct EngineUpdateRow: View {
    @ObservedObject var model: GameBeyondModel

    var body: some View {
        let offer = model.engineUpdate
        if offer != .none {
            DetailRow(title: offer.title, symbol: "arrow.triangle.2.circlepath.circle",
                      detail: offer.detail(game: model.selectedName, running: model.running)) {
                switch offer {
                case .available:
                    Button("Update…") { model.updateEngine() }
                        .disabled(model.busy || model.running)
                case .updated(_, _, let problem):
                    if problem == nil {
                        Button("Go Back…") { model.goBackEngine() }
                            .disabled(model.busy || model.running)
                    }
                    // only deletes the way back, so a running game is no reason to wait
                    Button("Keep…") { model.keepEngine() }
                        .disabled(model.busy)
                case .interrupted:
                    Button("Finish") { model.finishEngineUpdate() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.busy)
                case .unreadable(let problem, let canStay):
                    Button("Copy Details") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(problem, forType: .string)
                    }
                    if canStay {
                        Button("Stay on This Engine…") { model.stayOnEngine() }
                            .disabled(model.busy)
                    }
                case .none:
                    EmptyView()
                }
            }
            .help(offer.explanation(game: model.selectedName, launcher: !model.selectedIsCustom))
        }
    }
}
