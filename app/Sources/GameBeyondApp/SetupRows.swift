import AppKit
import GameBeyondCore
import SwiftUI
import UniformTypeIdentifiers

extension GameBeyondModel {
    /// Setup runs under keys of its own rather than a game's, so it blocks no
    /// game and shows in no game's status line; one each, so neither row
    /// shows the other's progress.
    static let rosettaSetup = "setup-rosetta"
    static let d3dmetalSetup = "setup-d3dmetal"
    /// Apple's own download, which starts once the user is signed in there.
    /// Apple gives it only to a signed-in account, so the app cannot fetch it.
    static let d3dmetalDownload = URL(string: "https://download.developer.apple.com/Developer_Tools/"
        + "Evaluation_environment_for_Windows_games_4.0_beta_1/"
        + "Evaluation_environment_for_Windows_games_4.0_beta_3.dmg")!
    /// Every version, for when that one has been replaced.
    static let d3dmetalDownloads = URL(string: "https://developer.apple.com/download/all/?q=game%20porting%20toolkit")!

    func installRosetta() {
        run(["rosetta-install"], label: "Installing Rosetta",
            environment: Self.rosettaSetup) { [weak self] installed in
            self?.setupFinished(Self.rosettaSetup, succeeded: installed)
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
            environment: Self.d3dmetalSetup) { [weak self] added in
            self?.setupFinished(Self.d3dmetalSetup, succeeded: added)
        }
    }

    /// A success shows as the row's new state, read afresh; a failure stays.
    private func setupFinished(_ key: String, succeeded: Bool) {
        if succeeded { clearActivity(in: key) }
        loadSystemReport()
    }

}

/// Shown until Rosetta is installed: Windows games are Intel programs.
struct RosettaRow: View {
    @ObservedObject var model: GameBeyondModel

    var body: some View {
        if model.system?.rosetta == false {
            GroupBox {
                DetailRow(title: "GameBeyond needs Apple's Rosetta.", symbol: "cpu",
                          detail: model.activity(in: GameBeyondModel.rosettaSetup)
                              ?? "Free, from Apple, under Apple's licence. It lets this Mac run Windows games.") {
                    if model.isBusy(GameBeyondModel.rosettaSetup) {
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
        if let activity = model.activity(in: GameBeyondModel.d3dmetalSetup) { return activity }
        if let version = model.system?.d3dmetal, !version.isEmpty { return "Version \(version) added." }
        return "For many recent games. Get it from Apple (free sign-in), then add the file here."
    }

    var body: some View {
        DetailRow(title: "Apple's D3DMetal", symbol: "cube.transparent", detail: detail) {
            if model.isBusy(GameBeyondModel.d3dmetalSetup) {
                ProgressView().controlSize(.small)
            } else if model.system?.hasD3DMetal == true {
                Button("Replace…") { model.chooseD3DMetal() }
            } else {
                Button("Get from Apple") { NSWorkspace.shared.open(GameBeyondModel.d3dmetalDownload) }
                    .help("Downloads Apple's Evaluation environment for Windows games after you sign in")
                    .contextMenu {
                        Button("Other Versions…") { NSWorkspace.shared.open(GameBeyondModel.d3dmetalDownloads) }
                    }
                Button("Add…") { model.chooseD3DMetal() }
            }
        }
    }
}

/// Shown when the runtime did not say what this Mac has. Nothing can be added
/// until it does, so this is not left to look ready.
struct SystemCheckRow: View {
    @ObservedObject var model: GameBeyondModel

    var body: some View {
        if model.systemReportFailed {
            GroupBox {
                DetailRow(title: "GameBeyond could not check this Mac.", symbol: "exclamationmark.triangle",
                          detail: model.checkingSystem ? "Checking…"
                              : "Nothing can be added until it can see Rosetta and its Windows engine.") {
                    if model.checkingSystem {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Try Again") { model.loadSystemReport() }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(Layout.groupPadding)
            }
        }
    }
}
