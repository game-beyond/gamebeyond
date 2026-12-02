import Foundation
import GameBeyondCore
import TestHarness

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
        // nothing inherited: a developer's GAMEBEYOND_ENGINE_SOURCE or
        // GAMEBEYOND_ENV would change the answer
        process.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": fixture.path,
            "GAMEBEYOND_ROOT": fixture.path,
            "GAMEBEYOND_DATA": fixture.path,
        ]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        // its output is a few lines, well within the pipe's buffer
        guard exited.wait(timeout: .now() + 30) == .success else {
            process.terminate()
            t.expect(false, "doctor --json did not finish within 30 seconds")
            return
        }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        t.expectEqual(process.terminationStatus, 0, "doctor --json succeeds")
        guard let report = SystemReport.parse(output) else {
            t.expect(false, "the app reads the runtime's report: \(output)")
            return
        }
        t.expect(!report.macOS.isEmpty, "reads the macOS version")
        t.expect(!report.architecture.isEmpty, "reads the architecture")
        t.expect(report.needsEngine, "an empty fixture has no engine")
        t.expect(!report.pinnedEngineStaged, "nor the pinned one")
        t.expect(!report.engineUpdateAvailable, "so the first download is offered, not an update")
        t.expect(report.engineDownloadMegabytes ?? 0 > 0, "the pinned download has a size")
        t.expect(!report.hasD3DMetal, "and no D3DMetal")
    } catch {
        t.expect(false, "could not run the runtime: \(error)")
    }
}
