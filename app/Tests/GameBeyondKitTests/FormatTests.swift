import Foundation
import GameBeyondKit
import GameBeyondSystem
import TestHarness

/// What the receipt and the descriptor accept: untrusted input, refused whole.
func testFormats(_ t: inout Harness) {
    print("receipt and descriptor")
    func decodes(_ text: String) -> Bool { RendererReceipt.decode(Data(text.utf8)) != nil }
    t.expect(decodes(#"{"schema":2,"entries":[]}"#), "an empty schema 2 receipt reads")
    t.expect(!decodes(#"{"schema":1,"entries":[]}"#), "another schema is refused")
    t.expect(!decodes(#"{"schema":2,"entries":[]} {"schema":2,"entries":[]}"#), "two documents are refused")
    t.expect(!decodes(#"{"schema":2,"entries":[1]}"#), "an entry that is no object is refused")
    t.expect(!decodes(#"{"schema":2,"entries":[{"api":"d3d8","renderer":"dxvk","files":[]}]}"#), "an unknown api is refused")
    t.expect(!decodes(#"{"schema":2,"entries":[{"api":"d3d9","renderer":"dxvk","files":[{"path":3}]}]}"#),
             "a path that is no string is refused")
    for path in ["../victim.dll", "drive_c/windows/system32/../../../victim.dll", "/elsewhere/victim.dll",
                 "drive_c/windows/system32/d3d9.dll\n../../../victim.dll", "drive_c/windows/system32/sub/d3d9.dll",
                 "drive_c/windows/system32/d3d9.exe", "drive_c/windows/system32/.dll",
                 "drive_c/windows/system32/kernel32.dll"] {
        t.expect(!ReceiptFile(bits: 64, path: path, dll: nil, sha256: nil, displaced: nil).isInside(["d3d9", "d3d10_1"]),
                 "a path outside system32/syswow64 or the engine's DLLs is ignored: \(path.debugDescription)")
    }
    t.expect(ReceiptFile(bits: 32, path: "drive_c/windows/syswow64/d3d10_1.dll", dll: nil, sha256: nil, displaced: nil).isInside(["d3d9", "d3d10_1"]),
             "a DLL directly in syswow64 is acted on")
    let receipt = RendererReceipt(entries: [ReceiptEntry(renderer: "dxvk", api: "d3d9", bits: [32], kind: "payload", files: [])])
    t.expectEqual(RendererReceipt.decode(receipt.encoded()), receipt, "a written receipt reads back")

    let scratch = Scratch()
    defer { scratch.remove() }
    t.expect((try? RendererDescriptor.load(engineRoot: scratch.engine())) != nil, "the fixture descriptor loads")
    for (label, edited) in [
        ("a payload outside the engine", Scratch.descriptor.replacingOccurrences(of: "share/gamebeyond/renderers/dxmt", with: "../dxmt")),
        ("an absolute payload", Scratch.descriptor.replacingOccurrences(of: "share/gamebeyond/renderers/dxmt", with: "/tmp/dxmt")),
        ("a payload through ..", Scratch.descriptor.replacingOccurrences(of: "share/gamebeyond/renderers/dxmt", with: "share/../../dxmt")),
        ("a DLL name with a path", Scratch.descriptor.replacingOccurrences(of: #"["d3d9"]"#, with: #"["../d3d9"]"#)),
        ("another schema", Scratch.descriptor.replacingOccurrences(of: #""schema": 1"#, with: #""schema": 3"#)),
        ("two documents", Scratch.descriptor + " {}"),
    ] {
        let engine = scratch.engine(UUID().uuidString, descriptor: edited)
        do {
            _ = try RendererDescriptor.load(engineRoot: engine)
            t.expect(false, "refuses \(label)")
        } catch let error as RuntimeError {
            t.expectEqual(error.code, 2, "refuses \(label)")
        } catch {
            t.expect(false, "refuses \(label) with a RuntimeError")
        }
    }
    if let descriptor = try? RendererDescriptor.load(engineRoot: scratch.engine("fragments")) {
        t.expectEqual(try? descriptor.fragment(api: "d3d10", renderer: "dxvk"), "d3d10,d3d11,dxgi=n",
                      "a fragment the same at both bitnesses is named once")
        t.expectEqual(try? descriptor.fragment(api: "d3d12", renderer: nil), "", "the default renderer needs no override")
    }
}
