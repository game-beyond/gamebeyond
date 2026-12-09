import GameBeyondCore
import SwiftUI

/// Player-facing words for each graphics choice.
enum GraphicsChoice {
    static func name(_ id: String) -> String {
        switch id {
        case "auto": "Automatic"
        case "d3dmetal": "Apple D3DMetal"
        case "dxvk": "DXVK"
        case "dxmt": "DXMT"
        case "builtin": "Built-in"
        default: id
        }
    }

    static func explanation(_ id: String) -> String {
        switch id {
        case "auto": "Recommended. Picks what usually works best."
        case "d3dmetal": "Needed for the newest DirectX 12 games."
        case "dxvk": "Often faster for DirectX 9–11 games."
        case "dxmt": "Made for the Mac, for DirectX 10–11 games."
        case "builtin": "Most compatible. Try it if the others glitch."
        default: ""
        }
    }

    /// "Automatic (Apple D3DMetal)" when what Automatic picks is known.
    static func label(_ id: String, automatic: String?) -> String {
        guard id == "auto", let automatic else { return name(id) }
        return "\(name(id)) (\(name(automatic)))"
    }

    /// What is wrong with the game's graphics, in a sentence: a saved choice
    /// that cannot run it, or nothing here that can.
    static func problem(_ options: GraphicsOptions, game appID: String) -> String? {
        let unfit = options.unfitChoice(forGame: appID)
        if !options.works(forGame: appID) {
            return unfit.map { "\(name($0)) can't run this game. Choose Automatic." }
                ?? "This game needs Apple's D3DMetal."
        }
        guard let unfit, let layer = options.inUse(forGame: appID) else { return nil }
        return "\(name(unfit)) can't run this game, so it uses \(name(layer))."
    }

    /// The menu's title: the choice, or what draws the game in its place.
    static func current(_ options: GraphicsOptions, game appID: String, choice: String) -> String {
        if options.unfitChoice(forGame: appID) != nil, let layer = options.inUse(forGame: appID) {
            return "\(name(layer)) (\(name(choice)) can't run it)"
        }
        return label(choice, automatic: options.automatic(forGame: appID))
    }

    static func help(choices: [String], launcher: String?) -> String {
        var text = "How the game's DirectX graphics are drawn on your Mac. Automatic "
            + "suits most games. If a game stutters or shows glitches, try another option."
        if let launcher {
            text += " This is the default for \(launcher) and its games; right-click "
                + "a game to choose for that game alone."
        }
        return text + "\n\n" + choices.map { "\(name($0)): \(explanation($0))" }
            .joined(separator: "\n")
    }
}

/// The choices as a menu section, with a checkmark on the current one.
struct GraphicsPicker: View {
    let choices: [String]
    let current: String
    let automatic: String?
    let select: (String) -> Void

    var body: some View {
        Picker("Graphics", selection: Binding(
            get: { current },
            set: { if $0 != current { select($0) } })) {
            ForEach(choices, id: \.self) { id in
                Text(GraphicsChoice.label(id, automatic: automatic)).tag(id)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

/// The Graphics row in Settings: the game's choice for a game of your own,
/// the default for a launcher and its games.
struct GraphicsRow: View {
    @ObservedObject var model: GameBeyondModel
    let options: GraphicsOptions

    private var automatic: String? { options.automatic(forGame: "") }
    /// What is wrong, for a game of your own: the environment is the game.
    private var problem: String? {
        model.selectedIsCustom ? GraphicsChoice.problem(options, game: "") : nil
    }

    var body: some View {
        SettingRow("Graphics", symbol: "cube.transparent",
                   help: GraphicsChoice.help(
                       choices: options.environmentChoices,
                       launcher: model.selectedIsCustom ? nil : model.selectedName),
                   model: model) {
            SettingMenu(model.selectedIsCustom
                        ? GraphicsChoice.current(options, game: "", choice: options.environment.choice)
                        : GraphicsChoice.label(options.environment.choice, automatic: automatic)) {
                if let problem { Text(problem) }
                if model.selectedIsCustom, let note = options.games[""]?.profile?.note { Text(note) }
                GraphicsPicker(choices: options.environmentChoices,
                               current: options.environment.choice,
                               automatic: automatic) { model.setGraphics($0) }
            }
        }
    }
}

/// A launcher game's own choice, in its right-click menu: only the choices
/// that can run it.
struct GameGraphicsMenu: View {
    let game: SteamGame
    let environment: String
    let options: GraphicsOptions
    @ObservedObject var model: GameBeyondModel

    private var launcherRunning: Bool { model.isRunning(environment) }
    private var gameRunning: Bool { model.isRunning(game) }
    private var fitting: [String] { options.choices(forGame: game.appID) }
    /// Most choices apply on the game's next Play while the launcher runs.
    private var choices: [String] {
        launcherRunning ? options.liveChoices(forGame: game.appID) : fitting
    }
    private var locked: Bool { model.isBusy(environment) || gameRunning || choices.isEmpty }
    private var launcher: String {
        model.clients.first { $0.id == environment }?.name ?? "the launcher"
    }

    var body: some View {
        Menu("Graphics", systemImage: "cube.transparent") {
            if let problem = GraphicsChoice.problem(options, game: game.appID) {
                Text(problem)
            }
            if let note = options.games[game.appID]?.profile?.note { Text(note) }
            if gameRunning {
                Text("Quit \(game.name) to change this")
            } else if choices.isEmpty {
                Text("Stop \(launcher) to change this")
            } else if choices.count < fitting.count {
                Text("Stop \(launcher) for the other choices")
            }
            GraphicsPicker(choices: choices.isEmpty ? fitting : choices,
                           current: options.choice(forGame: game.appID),
                           automatic: options.automatic(forGame: game.appID)) {
                model.setGraphics($0, environment: environment, appID: game.appID,
                                  name: game.name)
            }
            .disabled(locked)
        }
    }
}
