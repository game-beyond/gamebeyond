import GameBeyondCore
import SwiftUI

extension GameBeyondModel {
    /// The download runs under its own key rather than a game's, so it blocks
    /// no game and shows in no game's status line.
    static let engineDownload = "engine-download"

    func downloadEngine() {
        run(["engine-fetch"], label: "Downloading the Windows engine", reportsProgress: true,
            cancellable: true, environment: Self.engineDownload) { [weak self] _ in
            self?.loadSystemReport()
        }
    }
}

/// The first-run offer. Nothing installs or plays without the engine, so
/// until it is here this is the first thing on Home and in Add a Game. After
/// an app update that pins a newer engine it offers that one instead.
struct EngineDownloadRow: View {
    @ObservedObject var model: GameBeyondModel

    private var key: String { GameBeyondModel.engineDownload }

    var body: some View {
        if let system = model.system, system.offersEngineDownload {
            GroupBox {
                DetailRow(title: system.engineDownloadPrompt, symbol: "arrow.down.circle",
                          detail: model.activity(in: key) ?? system.engineDownloadDetail) {
                    if model.isBusy(key) {
                        if let progress = model.progress(in: key) {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                                .frame(width: 120)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        // busy for Remove Everything too, which has no Cancel
                        if model.isCancellable(key) {
                            Button("Cancel", role: .destructive) { model.cancel(key) }
                        }
                    } else {
                        Button("Download") { model.downloadEngine() }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(Layout.groupPadding)
            }
        }
    }
}
