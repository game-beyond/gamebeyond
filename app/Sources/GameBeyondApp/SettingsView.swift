import GameBeyondCore
import SwiftUI

/// What applies to the whole app rather than one game, in the same rows as
/// a game's own settings.
struct SettingsView: View {
    @ObservedObject var model: GameBeyondModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Settings").font(.title2.weight(.bold))
            GroupBox {
                VStack(spacing: 0) {
                    // The only thing the app sends out: game names, to Steam's
                    // store search. Off, nothing is asked and kept covers stay.
                    DetailRow(title: "Download cover art", symbol: "photo.on.rectangle",
                              detail: "Looks up your games by name on Steam's store.") {
                        SettingSwitch(isOn: model.downloadsCoverArt) {
                            model.downloadsCoverArt = $0
                        }
                    }
                    D3DMetalRow(model: model)
                    DetailRow(title: "GameBeyond's files", symbol: "folder", detail: nil) {
                        Button("Show Files") { model.revealDataFolder() }
                    }
                    RemoveEverythingRow(model: model)
                }
                .padding(Layout.groupPadding)
            }
        }
        // the empty toolbar strip above is already the top margin
        .padding([.horizontal, .bottom], 30)
        .padding(.top, 4)
        .frame(maxWidth: 760, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
