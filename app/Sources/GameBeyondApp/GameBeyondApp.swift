import AppKit
import GameBeyondCore
import Sparkle
import SwiftUI

@main
struct GameBeyondApp: App {
    @NSApplicationDelegateAdaptor(GameBeyondAppDelegate.self) private var appDelegate
    // feed, key and daily checks come from Info.plist
    private let updaterController = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    var body: some Scene {
        WindowGroup {
            ControlCenterView()
        }
        .defaultSize(width: 1180, height: 730)
        .commands {
            CommandGroup(replacing: .newItem) { }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    updaterController.checkForUpdates(nil)
                }
            }
        }
    }
}
