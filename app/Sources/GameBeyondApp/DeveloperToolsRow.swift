import GameBeyondCore
import SwiftUI

extension GameBeyondModel {
    /// Opens Apple's own installer; Check Again reads the report afterwards.
    func installDeveloperTools() {
        let installer = Process()
        installer.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        installer.arguments = ["--install"]
        try? installer.run()
    }
}

/// Shown until Apple's Command Line Tools are installed: the runtime's
/// helpers need them, and without them the first install fails.
struct DeveloperToolsRow: View {
    @ObservedObject var model: GameBeyondModel

    var body: some View {
        if model.system?.needsDeveloperTools == true {
            GroupBox {
                DetailRow(title: "GameBeyond needs Apple's Command Line Tools.",
                          symbol: "wrench.and.screwdriver",
                          detail: "A free download from Apple. Install, then check again.") {
                    Button("Check Again") { model.loadSystemReport() }
                    Button("Install") { model.installDeveloperTools() }
                        .buttonStyle(.borderedProminent)
                }
                .padding(Layout.groupPadding)
            }
        }
    }
}
