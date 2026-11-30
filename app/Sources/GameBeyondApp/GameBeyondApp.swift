import AppKit
import GameBeyondCore
import SwiftUI

@main
struct GameBeyondApp: App {
    @NSApplicationDelegateAdaptor(GameBeyondAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ControlCenterView()
        }
        .defaultSize(width: 1180, height: 730)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }
    }
}
