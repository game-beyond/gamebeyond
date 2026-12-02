import Foundation
import GameBeyondKit
import GameBeyondSystem

/// Throwaway engines and prefixes under a fresh temporary folder.
struct Scratch {
    let root: String

    init() {
        root = FilePaths.real(NSTemporaryDirectory())! + "/gamebeyond-kit-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: root)
    }

    func write(_ text: String, _ path: String) {
        try? FileManager.default.createDirectory(atPath: FilePaths.parent(path), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: Data(text.utf8))
    }

    static let descriptor = """
        {"schema": 1, "engine": "kit-test",
         "default_renderer": {"d3d9": "wined3d", "d3d10": "wined3d", "d3d11": "wined3d", "d3d12": "vkd3d"},
         "renderers": [
          {"id": "wined3d", "payload": null, "apis": [
            {"api": "d3d9", "bits": 32, "status": "supported"}, {"api": "d3d9", "bits": 64, "status": "supported"},
            {"api": "d3d10", "bits": 64, "status": "supported"}, {"api": "d3d11", "bits": 64, "status": "supported"}]},
          {"id": "vkd3d", "payload": null, "apis": [{"api": "d3d12", "bits": 64, "status": "supported"}]},
          {"id": "dxvk", "payload": "share/gamebeyond/renderers/dxvk", "apis": [
            {"api": "d3d9", "bits": 32, "status": "supported", "dlls": ["d3d9"], "dll_overrides": "d3d9=n"},
            {"api": "d3d9", "bits": 64, "status": "supported", "dlls": ["d3d9"], "dll_overrides": "d3d9=n"},
            {"api": "d3d10", "bits": 32, "status": "supported", "dlls": ["d3d10", "d3d11", "dxgi"], "dll_overrides": "d3d10,d3d11,dxgi=n"},
            {"api": "d3d10", "bits": 64, "status": "supported", "dlls": ["d3d10", "d3d11", "dxgi"], "dll_overrides": "d3d10,d3d11,dxgi=n"},
            {"api": "d3d11", "bits": 32, "status": "supported", "dlls": ["d3d11", "dxgi"], "dll_overrides": "d3d11,dxgi=n"},
            {"api": "d3d11", "bits": 64, "status": "supported", "dlls": ["d3d11", "dxgi"], "dll_overrides": "d3d11,dxgi=n"}]},
          {"id": "dxmt", "payload": "share/gamebeyond/renderers/dxmt", "apis": [
            {"api": "d3d10", "bits": 64, "status": "supported", "dlls": ["d3d11", "dxgi"], "dll_overrides": "d3d11,dxgi=n"},
            {"api": "d3d11", "bits": 64, "status": "supported", "dlls": ["d3d11", "dxgi"], "dll_overrides": "d3d11,dxgi=n"}]}]}
        """

    /// an engine carrying the descriptor above and its payloads with SHA256SUMS
    func engine(_ name: String = "engine", descriptor: String = Scratch.descriptor) -> String {
        let engine = root + "/" + name
        let renderers = engine + "/share/gamebeyond/renderers"
        write(descriptor, renderers + "/renderers.json")
        for (renderer, dlls) in [("dxvk", ["d3d9", "d3d10", "d3d11", "dxgi"]), ("dxmt", ["d3d11", "dxgi"])] {
            var sums = ""
            for architecture in ["i386-windows", "x86_64-windows"] {
                for dll in dlls {
                    let relative = "\(architecture)/\(dll).dll"
                    write("\(renderer) \(relative)\n", "\(renderers)/\(renderer)/\(relative)")
                    sums += "\(SHA256File.hash("\(renderers)/\(renderer)/\(relative)")!)  \(relative)\n"
                }
            }
            write(sums, "\(renderers)/\(renderer)/SHA256SUMS")
        }
        return engine
    }

    /// a win64 prefix with originals for d3d9, d3d11 and dxgi in both system folders
    func prefix(_ name: String = "prefix") -> String {
        let prefix = root + "/" + name
        write("WINE REGISTRY Version 2\n#arch=win64\n", prefix + "/system.reg")
        for directory in ["system32", "syswow64"] {
            for dll in ["d3d9", "d3d11", "dxgi"] {
                write("original \(directory) \(dll)\n", "\(prefix)/drive_c/windows/\(directory)/\(dll).dll")
            }
        }
        return prefix
    }

    /// every path under a folder with its kind and content hash, the lock aside
    static func snapshot(_ folder: String) -> [String] {
        let entries = (FileManager.default.subpaths(atPath: folder) ?? []).sorted()
        return entries.filter { $0 != RendererTool.lockName }.map { relative in
            let status = FileStatus(folder + "/" + relative)
            return "\(relative) \(status.kind) \(SHA256File.hash(folder + "/" + relative) ?? "-")"
        }
    }
}
