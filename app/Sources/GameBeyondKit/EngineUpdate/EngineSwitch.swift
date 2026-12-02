import Foundation
import GameBeyondSystem

/// The switching steps. From the `switching` marker on, the environment
/// changes, and a failure or a crash is undone by going back (EngineRollback),
/// never guessed at: the copies made while preparing are complete by then.
enum EngineSwitch {
    /// the old engine's renderers out, then the engine swapped by two renames
    static func start(_ folders: EnvironmentFolders, update: Folder) throws {
        guard update.status(UpdateEntry.newEngine).kind == .directory,
              update.status(UpdateEntry.prefix).kind == .directory else {
            throw RuntimeError("the update was not prepared completely", code: 2)
        }
        try update.makeMarker(EngineUpdatePhase.switching.rawValue)
        TestHooks.crash(at: "switching")
        // the receipt's backups hold the old engine's own DLLs: they go back
        // before Wine's update, which then writes the new engine's
        if folders.prefix.status(RendererReceipt.fileName).exists {
            let tool = try RendererTool(engineRoot: folders.enginePath, out: { _ in }, warn: { Console.error("warning: \($0)") })
            try tool.remove(prefix: folders.prefixPath, api: nil)
        }
        TestHooks.crash(at: "renderers-removed")
        try folders.support.rename(EnvironmentFolders.engine, to: update, UpdateEntry.previousEngine)
        update.flush()
        TestHooks.crash(at: "engine-set-aside")
        try update.rename(UpdateEntry.newEngine, to: folders.support, EnvironmentFolders.engine)
        folders.support.flush()
        TestHooks.crash(at: "engine-swapped")
    }

    /// after Wine's update: the profile as it was, each graphics choice again
    /// from the new engine, then `ready`. Returns what fell back to the default.
    static func finish(_ folders: EnvironmentFolders, update: Folder, label: String) throws -> [String] {
        try ProfileLinks.restore(folders, from: update)
        TestHooks.crash(at: "settings")
        let fallbacks = try reinstallRenderers(folders, update: update, label: label)
        TestHooks.crash(at: "renderers-installed")
        try update.rename(EngineUpdatePhase.switching.rawValue, to: update, EngineUpdatePhase.ready.rawValue)
        update.flush()
        TestHooks.crash(at: "ready")
        return fallbacks
    }

    /// the choices recorded before the update, installed from the new engine;
    /// one it cannot serve is left at the default and named
    private static func reinstallRenderers(_ folders: EnvironmentFolders, update: Folder, label: String) throws -> [String] {
        guard let copies = update.folder(UpdateEntry.prefix) else { throw RuntimeError("the update's copies are missing", code: 2) }
        let entries: [ReceiptEntry]
        switch copies.status(RendererReceipt.fileName).kind {
        case .missing:
            entries = []
        case .regular:
            guard let data = copies.read(RendererReceipt.fileName), let receipt = RendererReceipt.decode(data) else {
                throw RuntimeError("the copy of the graphics choice cannot be read", code: 2)
            }
            entries = receipt.entries
        default:
            throw RuntimeError("the copy of the graphics choice is not a file", code: 2)
        }
        guard !entries.isEmpty else { return [] }
        let tool = try RendererTool(engineRoot: folders.enginePath, out: { _ in }, warn: { Console.error("warning: \($0)") })
        let previous = try? RendererDescriptor.load(engineRoot: update.path + "/" + UpdateEntry.previousEngine)
        let hosted = try PrefixLayout.open(folders.prefixPath).hostedBits
        var fallbacks: [String] = []
        for entry in entries.sorted(by: { $0.api < $1.api }) {
            if serves(tool.descriptor, entry, hosted: hosted) {
                try tool.install(api: entry.api, renderer: entry.renderer, prefix: folders.prefixPath)
            } else {
                let name = tool.descriptor.renderer(entry.renderer)?.name ?? previous?.renderer(entry.renderer)?.name ?? entry.renderer
                let line = "The graphics choice \(name) isn't in the new engine, so \(label) uses the default again."
                if !fallbacks.contains(line) { fallbacks.append(line) }
            }
        }
        return fallbacks
    }

    private static func serves(_ descriptor: RendererDescriptor, _ entry: ReceiptEntry, hosted: [Int]) -> Bool {
        hosted.contains { descriptor.cell(entry.renderer, api: entry.api, bits: $0)?.supported == true }
    }
}
