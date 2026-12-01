import Foundation
import GameBeyondCore

/// The runtime's real answer, not a copy of it, so the two cannot drift
/// apart unnoticed. Read-only, against an empty fixture.
func testRealDoctor(_ t: inout Harness) {
    print("doctor --json from the runtime")
    let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let fixture = FileManager.default.temporaryDirectory
        .appendingPathComponent("gamebeyond-doctor-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: fixture) }
    do {
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        let process = Process()
        let pipe = Pipe()
        process.executableURL = repository.appendingPathComponent("bin/gamebeyond")
        process.arguments = ["doctor", "--json"]
        var environment = ProcessInfo.processInfo.environment
        environment["GAMEBEYOND_ROOT"] = fixture.path
        environment["GAMEBEYOND_DATA"] = fixture.path
        process.environment = environment
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        t.expectEqual(process.terminationStatus, 0, "doctor --json succeeds")
        guard let report = SystemReport.parse(output) else {
            t.expect(false, "the app reads the runtime's report: \(output)")
            return
        }
        t.expect(!report.macOS.isEmpty, "reads the macOS version")
        t.expect(!report.architecture.isEmpty, "reads the architecture")
        t.expect(report.needsEngine, "an empty fixture has no engine")
        t.expect(report.engineDownloadMegabytes ?? 0 > 0, "the pinned download has a size")
        t.expect(!report.hasD3DMetal, "and no D3DMetal")
    } catch {
        t.expect(false, "could not run the runtime: \(error)")
    }
}
