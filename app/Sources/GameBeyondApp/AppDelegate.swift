import AppKit
import GameBeyondCore
import Sparkle
import SwiftUI

@MainActor
final class GameBeyondAppDelegate: NSObject, NSApplicationDelegate {
    private let manager = GameBeyondPaths.manager
    /// Commands Quit Anyway cancelled, waited for before games are stopped.
    private var cancelled: [RunningCommand] = []
    /// One window, one model: the quit prompt and updates ask it what runs.
    private(set) lazy var model = GameBeyondModel()
    private lazy var updaterDelegate = UpdaterDelegate(model: model)
    /// Only a release has a feed; see UpdatePreferences.hasFeed.
    let updatesEnabled = UpdatePreferences.hasFeed(
        bundled: Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
        override: UserDefaults.standard.string(forKey: UpdatePreferences.feedKey))
    /// Feed, key and daily checks come from Info.plist; bin/release sets them.
    private(set) lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: updatesEnabled, updaterDelegate: updaterDelegate, userDriverDelegate: nil)

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Quitting stops every game and cancels every command, so it asks first
    /// while anything runs, and on Quit Anyway cancels the commands before
    /// `applicationWillTerminate` stops the games.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let warning = model.quitWarning() else { return .terminateNow }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = warning.message
        alert.informativeText = warning.detail
        alert.addButton(withTitle: "Quit Anyway")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        cancelled = model.cancelAllCommands()
        return .terminateNow
    }

    /// Longest the app will wait for the environment to stop before giving up
    /// and letting termination proceed.
    private static let shutdownTimeout: TimeInterval = 20

    /// Every environment, so quitting stops all of them.
    ///
    /// `stop` acts on one environment, chosen by `GAMEBEYOND_ENV` and
    /// defaulting to Steam. Running it bare left a game in any other
    /// environment alive after the quit warning had promised to close it.
    private func environmentIDs() -> [String] {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: manager)
        process.arguments = ["environments"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
            .components(separatedBy: .newlines)
            .compactMap { line in
                let id = line.components(separatedBy: "|").first?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                return id.isEmpty ? nil : id
            }
    }

    /// The app owns every environment: nothing runs while it is closed. A crash
    /// or force quit skips `applicationWillTerminate`, so whatever it left
    /// behind is closed the next time the app starts — before anything can be
    /// launched, so the sweep never races a game started from the new window.
    func applicationDidFinishLaunching(_ notification: Notification) {
        stopAll()
        _ = updaterController
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopAll()
    }

    private func stopAll() {
        let deadline = Date().addingTimeInterval(Self.shutdownTimeout)
        // within the same budget, and never past it: no KILL
        while cancelled.contains(where: \.isRunning) && Date() < deadline {
            usleep(50_000)
        }
        // Fall back to the default environment when the list cannot be read, so
        // a failure here still stops the common case.
        let targets = environmentIDs()
        for target in targets.isEmpty ? [nil] : targets.map(Optional.init) {
            guard Date() < deadline else { break }
            stop(environment: target, before: deadline)
        }
    }

    private func stop(environment: String?, before deadline: Date) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: manager)
        process.arguments = ["stop"]
        if let environment {
            var variables = ProcessInfo.processInfo.environment
            variables["GAMEBEYOND_ENV"] = environment
            process.environment = variables
        }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            // There may be no environment to stop, which is safe during shutdown.
            return
        }
        while process.isRunning && Date() < deadline {
            usleep(50_000)
        }
        if process.isRunning {
            // A wedged game must not prevent the app from quitting.
            process.terminate()
        }
    }
}
