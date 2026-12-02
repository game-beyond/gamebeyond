import Darwin
import Foundation
import GameBeyondKit
import GameBeyondSystem
import TestHarness

/// The prefix as untrusted input: links, swaps mid-run, names the engine does not own.
func testPrefix(_ t: inout Harness) {
    print("prefix containment")
    let scratch = Scratch()
    defer { scratch.remove() }
    let engine = scratch.engine()
    let tool = try! RendererTool(engineRoot: engine, out: { _ in }, warn: { _ in })
    let outside = scratch.root + "/outside"
    try? FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: true)
    func outsideIsEmpty() -> Bool { ((try? FileManager.default.contentsOfDirectory(atPath: outside)) ?? ["?"]).isEmpty }

    for linked in ["drive_c/windows/system32", "drive_c/windows/syswow64", "drive_c"] {
        let prefix = scratch.prefix("linked-" + FilePaths.name(linked))
        let real = prefix + "/" + linked
        try? FileManager.default.moveItem(atPath: real, toPath: real + ".real")
        symlink(outside, real)
        t.expectEqual(refusal { try tool.install(api: "d3d10", renderer: "dxvk", prefix: prefix) }, 2,
                      "a linked \(linked) is refused")
        t.expectEqual(refusal { try tool.remove(prefix: prefix, api: nil) }, 2, "for remove too")
        t.expect(outsideIsEmpty(), "and nothing is written through the linked \(linked)")
    }

    let swapped = scratch.prefix("swapped")
    let system32 = swapped + "/drive_c/windows/system32"
    TestHooks.configure([:]) { kind, number in
        guard kind == "copy" && number == 1 else { return }
        try? FileManager.default.moveItem(atPath: system32, toPath: system32 + ".moved")
        symlink(outside, system32)
    }
    _ = refusal { try tool.install(api: "d3d10", renderer: "dxvk", prefix: swapped) }
    TestHooks.configure([:])
    t.expect(outsideIsEmpty(), "system32 swapped for a link mid-run: nothing lands outside the prefix")
    t.expect(FileManager.default.fileExists(atPath: system32 + ".moved/d3d10.dll"),
             "the run finishes in the folder it opened")

    let kernel = scratch.prefix("kernel32")
    let kernelPath = kernel + "/drive_c/windows/system32/kernel32.dll"
    scratch.write("windows itself\n", kernelPath)
    scratch.write("kept\n", kernel + "/drive_c/windows/system32/kernel32.dll.gbe-displaced")
    scratch.write("kept\n", kernel + "/drive_c/windows/system32/.gbe-hold.1.kernel32.dll")
    let receipt = RendererReceipt(entries: [ReceiptEntry(renderer: "dxvk", api: "d3d9", bits: [64], kind: "payload", files: [
        ReceiptFile(bits: 64, path: "drive_c/windows/system32/kernel32.dll", dll: "kernel32.dll",
                    sha256: SHA256File.hash(kernelPath), displaced: false)
    ])])
    FileManager.default.createFile(atPath: kernel + "/" + RendererReceipt.fileName, contents: receipt.encoded())
    let before = Scratch.snapshot(kernel + "/drive_c")
    t.expectEqual(refusal { try tool.remove(prefix: kernel, api: nil) }, 0, "a receipt naming kernel32.dll is removed")
    t.expectEqual(Scratch.snapshot(kernel + "/drive_c"), before,
                  "kernel32.dll, its backup name and a hold name for it all survive: the engine owns no such DLL")

    let link = scratch.prefix("dll-link")
    let dll = link + "/drive_c/windows/system32/d3d9.dll"
    try? FileManager.default.removeItem(atPath: dll)
    symlink(outside + "/target.dll", dll)
    let linkBefore = Scratch.snapshot(link)
    t.expectEqual(refusal { try tool.install(api: "d3d9", renderer: "dxvk", prefix: link) }, 1,
                  "a link at a payload DLL path is refused")
    t.expectEqual(Scratch.snapshot(link), linkBefore, "before any change")
    t.expect(outsideIsEmpty(), "and nothing is written where it points")
}

/// the exit code a refusal carries, 0 if there was none
func refusal(_ body: () throws -> Void) -> Int32 {
    do {
        try body()
        return 0
    } catch let error as RuntimeError {
        return error.code
    } catch {
        return -1
    }
}
