import AppKit
import GameBeyondCore
import SwiftUI
import UniformTypeIdentifiers

extension GameBeyondModel {
    /// Setup runs under its own key rather than a game's, so it blocks no
    /// game and shows in no game's status line.
    static let setup = "setup"
    static let gamePortingToolkit = URL(string: "https://developer.apple.com/games/game-porting-toolkit/")!

    func installRosetta() {
        run(["rosetta-install"], label: "Installing Rosetta", environment: Self.setup) { [weak self] _ in
            self?.loadSystemReport()
        }
    }

    /// Apple's download as it arrived, or a folder holding its redist/lib.
    func chooseD3DMetal() {
        let panel = NSOpenPanel()
        panel.title = "Add Apple's D3DMetal"
        panel.message = "Choose the disk image you downloaded from Apple: "
            + "\"Evaluation environment for Windows games\"."
        panel.prompt = "Add"
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType.diskImage, UTType.folder]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run(["d3dmetal-import", url.path], label: "Adding Apple's D3DMetal",
            environment: Self.setup) { [weak self] _ in
            self?.loadSystemReport()
        }
    }
}

/// Shown until Rosetta is installed: Windows games are Intel programs.
struct RosettaRow: View {
    @ObservedObject var model: GameBeyondModel

    var body: some View {
        if model.system?.rosetta == false {
            GroupBox {
                DetailRow(title: "GameBeyond needs Apple's Rosetta.", symbol: "cpu",
                          detail: model.activity(in: GameBeyondModel.setup)
                              ?? "Free, from Apple, under Apple's licence. It lets this Mac run Windows games.") {
                    if model.isBusy(GameBeyondModel.setup) {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Install") { model.installRosetta() }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(Layout.groupPadding)
            }
        }
    }
}

/// Apple's D3DMetal among the app's settings: what it is for, and the way
/// to add the user's own copy. GameBeyond never downloads it.
struct D3DMetalRow: View {
    @ObservedObject var model: GameBeyondModel

    private var detail: String {
        if let activity = model.activity(in: GameBeyondModel.setup) { return activity }
        if let version = model.system?.d3dmetal, !version.isEmpty { return "Version \(version) added." }
        return "Needed by many recent games. Download it from Apple, then add it here."
    }

    var body: some View {
        DetailRow(title: "Apple's D3DMetal", symbol: "cube.transparent", detail: detail) {
            if model.isBusy(GameBeyondModel.setup) {
                ProgressView().controlSize(.small)
            } else if model.system?.hasD3DMetal == true {
                Button("Replace…") { model.chooseD3DMetal() }
            } else {
                Button("Get from Apple") { NSWorkspace.shared.open(GameBeyondModel.gamePortingToolkit) }
                Button("Add…") { model.chooseD3DMetal() }
            }
        }
    }
}
