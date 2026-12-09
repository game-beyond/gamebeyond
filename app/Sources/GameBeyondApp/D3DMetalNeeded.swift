import GameBeyondCore
import SwiftUI

/// On a game's page: the games here that Automatic would draw with Apple's
/// D3DMetal, which is not added, with the way to add it. A Direct3D 10 or 11
/// game plays meanwhile on what else can run it; a Direct3D 12 one cannot.
struct D3DMetalNeeded: View {
    @ObservedObject var model: GameBeyondModel
    let options: GraphicsOptions

    var body: some View {
        if let text = Self.text(options, names: names) {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text(text)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    D3DMetalRow(model: model)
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

    static func text(_ options: GraphicsOptions, names: [String: String]) -> String? {
        let missing = options.missingD3DMetal.filter { names[$0] != nil }
        guard !missing.isEmpty else { return nil }
        let blocked = missing.filter { !options.works(forGame: $0) }
        let waiting = missing.filter { options.works(forGame: $0) }
        var sentences: [String] = []
        if !blocked.isEmpty {
            sentences.append("\(list(blocked, names)) \(blocked.count == 1 ? "needs" : "need") "
                + "Apple's D3DMetal to play.")
        }
        if !waiting.isEmpty {
            let fallback = waiting.compactMap { options.inUse(forGame: $0) }.first
            sentences.append("\(list(waiting, names)) would use Apple's D3DMetal"
                + (fallback.map { "; until you add it, \(waiting.count == 1 ? "it uses" : "they use") "
                    + GraphicsChoice.name($0) } ?? "") + ".")
        }
        return sentences.joined(separator: " ")
    }

    private static func list(_ keys: [String], _ names: [String: String]) -> String {
        let named = keys.compactMap { names[$0] }.sorted()
        guard named.count > 1 else { return named.first ?? "" }
        return named.dropLast().joined(separator: ", ") + " and " + named.last!
    }
}
