import AppKit
import GameBeyondCore
import SwiftUI

/// What can be changed about a game, behind its card's "…" and on
/// right-click wherever it is listed.
private struct GameMenuItems: View {
    let game: SteamGame
    @ObservedObject var model: GameBeyondModel

    var body: some View {
        let environment = game.environment.isEmpty ? model.selected : game.environment
        // A game of your own has no Steam id to keep options against.
        if !game.appID.isEmpty {
            Button("Launch Options…", systemImage: "terminal") {
                model.editLaunchOptions(game)
            }
            .disabled(model.isBusy(environment))
            if let options = model.graphicsByEnvironment[environment],
               !options.gameChoices.isEmpty {
                GameGraphicsMenu(game: game, environment: environment,
                                 options: options, model: model)
            }
        }
    }
}

extension View {
    func gameMenu(_ game: SteamGame, model: GameBeyondModel) -> some View {
        contextMenu { GameMenuItems(game: game, model: model) }
    }
}

/// The same menu as a button, so nobody has to think of right-clicking.
struct GameMenuButton: View {
    let game: SteamGame
    @ObservedObject var model: GameBeyondModel

    var body: some View {
        if !game.appID.isEmpty {
            Menu {
                GameMenuItems(game: game, model: model)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(.black.opacity(0.5), in: .circle)
                    .contentShape(.circle)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Options for \(game.name)")
            .accessibilityLabel("Options for \(game.name)")
        }
    }
}

extension GameBeyondModel {
    /// Options a Steam game starts with, such as -vulkan, without going
    /// through Steam's own properties dialog.
    func editLaunchOptions(_ game: SteamGame) {
        let target = game.environment.isEmpty ? selected : game.environment
        let alert = NSAlert()
        alert.messageText = "Launch options for \(game.name)"
        alert.informativeText = "Passed to the game each time you press Play here, "
            + "separated by spaces, such as -vulkan. Leave empty for none. "
            + "Steam may ask you to allow them the first time."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = launchOptions(for: game, environment: target)
        field.placeholderString = "-vulkan"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let options = field.stringValue.split(whereSeparator: \.isWhitespace).map(String.init)
        run(["launch-options", game.appID] + options,
            label: "Saving launch options for " + game.name, environment: target)
    }

    /// Arguments a game of your own starts with; Steam games have their own.
    func editLaunchArguments() {
        guard let client = selectedClient else { return }
        let alert = NSAlert()
        alert.messageText = "Launch arguments for \(client.name)"
        alert.informativeText = "Passed to the game each time it starts, "
            + "separated by spaces, such as -windowed. Leave empty for none."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = plistValue("GameBeyond Launch Arguments", environment: client.id)
        field.placeholderString = "-windowed"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let arguments = field.stringValue.split(whereSeparator: \.isWhitespace).map(String.init)
        run(["launch-arguments"] + arguments,
            label: "Saving launch arguments for " + client.name, environment: client.id)
    }

    private func launchOptions(for game: SteamGame, environment: String) -> String {
        plistValue("GameBeyond Launch Options \(game.appID)", environment: environment)
    }

    private func plistValue(_ key: String, environment: String) -> String {
        let wrapper = clients.first { $0.id == environment }.map { wrapper(for: $0) }
            ?? self.wrapper
        guard let data = FileManager.default.contents(atPath: wrapper + "/Contents/Info.plist"),
              let values = try? PropertyListSerialization.propertyList(
                from: data, format: nil) as? [String: Any] else { return "" }
        return values[key] as? String ?? ""
    }
}
