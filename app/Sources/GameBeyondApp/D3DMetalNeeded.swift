import GameBeyondCore
import SwiftUI

/// On a game's page, one line when a Direct3D 12 game here needs Apple's
/// D3DMetal and it is not added on this Mac, with the way to add it.
struct D3DMetalNeeded: View {
    @ObservedObject var model: GameBeyondModel
    let options: GraphicsOptions

    var body: some View {
        if let title = Self.title(options.missingD3DMetal, names: names) {
            GroupBox {
                DetailRow(title: title, symbol: "cube.transparent", detail: nil) {
                    Button("Get from Apple") { NSWorkspace.shared.open(GameBeyondModel.d3dmetalDownload) }
                    Button("Add…") { model.chooseD3DMetal() }
                        .disabled(model.isBusy(GameBeyondModel.d3dmetalSetup))
                }
                .padding(Layout.groupPadding)
            }
        }
    }

    /// A game's name by its key: a Steam game's, or this game of your own.
    private var names: [String: String] {
        var names = Dictionary(model.games.map { ($0.appID, $0.name) },
                               uniquingKeysWith: { first, _ in first })
        names[""] = model.selectedName
        return names
    }

    static func title(_ keys: [String], names: [String: String]) -> String? {
        let named = keys.compactMap { names[$0] }
        guard let first = named.first else { return nil }
        return named.count == 1 ? "\(first) needs Apple's D3DMetal."
            : "\(named.count) games here need Apple's D3DMetal."
    }
}
