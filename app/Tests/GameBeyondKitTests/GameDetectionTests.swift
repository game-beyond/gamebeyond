import Foundation
import GameBeyondKit
import TestHarness

/// The least of a Windows program that names its imports: one section at
/// 0x1000 holding the import tables, the delay-load ones and their names.
func windowsProgram(imports: [String] = [], delayed: [String] = [], dotNet: Bool = false,
                    wide: Bool = true, padding: Int = 0) -> Data {
    var bytes = [UInt8](repeating: 0, count: 0x1200 + padding)
    func put16(_ value: Int, _ at: Int) { bytes[at] = UInt8(value & 0xFF); bytes[at + 1] = UInt8(value >> 8 & 0xFF) }
    func put32(_ value: Int, _ at: Int) { put16(value & 0xFFFF, at); put16(value >> 16 & 0xFFFF, at + 2) }
    bytes[0] = 0x4D; bytes[1] = 0x5A
    put32(0x40, 0x3C)
    bytes[0x40] = 0x50; bytes[0x41] = 0x45
    put16(wide ? 0x8664 : 0x14C, 0x44)
    put16(1, 0x46)
    let optionalSize = wide ? 240 : 224
    put16(optionalSize, 0x54)
    let optional = 0x58
    put16(wide ? 0x20B : 0x10B, optional)
    let directories = optional + (wide ? 112 : 96)
    put32(16, directories - 4)
    let section = optional + optionalSize
    put32(0x1000, section + 8)       // virtual size
    put32(0x1000, section + 12)      // virtual address
    put32(0x1000, section + 16)      // raw size
    put32(0x200, section + 20)       // raw offset
    func rva(_ offset: Int) -> Int { offset - 0x200 + 0x1000 }
    var names = 0x200 + 0x600
    func name(_ text: String) -> Int {
        let at = names
        for (index, byte) in text.utf8.enumerated() { bytes[at + index] = byte }
        names += text.utf8.count + 1
        return rva(at)
    }
    if !imports.isEmpty {
        put32(rva(0x200), directories + 8)
        put32(20 * (imports.count + 1), directories + 12)
        for (index, dll) in imports.enumerated() { put32(name(dll), 0x200 + 20 * index + 12) }
    }
    if !delayed.isEmpty {
        put32(rva(0x400), directories + 13 * 8)
        put32(32 * (delayed.count + 1), directories + 13 * 8 + 4)
        for (index, dll) in delayed.enumerated() {
            put32(1, 0x400 + 32 * index)
            put32(name(dll), 0x400 + 32 * index + 4)
        }
    }
    if dotNet {
        put32(0x1F00, directories + 14 * 8)
        put32(72, directories + 14 * 8 + 4)
    }
    return Data(bytes)
}

func testGameDetection(_ t: inout Harness) {
    print("game detection")
    let scratch = Scratch()
    defer { scratch.remove() }
    func program(_ path: String, _ data: Data) -> String {
        let full = scratch.root + "/" + path
        try? FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: full, contents: data)
        return full
    }
    func read(_ data: Data) -> PortableExecutable? {
        PortableExecutable(path: program("one/\(UUID().uuidString).exe", data))
    }

    t.expectEqual(read(windowsProgram(imports: ["KERNEL32.dll", "d3d9.dll"]))?.imports,
                  ["d3d9.dll", "kernel32.dll"], "a 64-bit program's imports read, in lower case")
    t.expectEqual(read(windowsProgram(imports: ["d3d11.dll"], wide: false))?.imports,
                  ["d3d11.dll"], "and a 32-bit one's")
    t.expectEqual(read(windowsProgram(imports: ["user32.dll"], delayed: ["d3d12.dll"]))?.imports,
                  ["d3d12.dll", "user32.dll"], "a delay-loaded DLL counts as imported")
    t.expectEqual(read(windowsProgram(imports: ["mscoree.dll"], dotNet: true))?.isDotNet, true,
                  "a CLR header is a .NET program")
    t.expectEqual(read(windowsProgram(imports: ["d3d9.dll"]))?.isDotNet, false, "and its absence is not")
    t.expect(read(Data("MZ not a program".utf8)) == nil, "a file too short to be a program is none")
    var broken = windowsProgram(imports: ["d3d9.dll"])
    broken[0x40] = 0
    t.expect(read(broken) == nil, "nor is one without the PE signature")
    var wild = windowsProgram(imports: ["d3d9.dll"])
    wild[0x200 + 12] = 0xFF; wild[0x200 + 15] = 0x7F
    t.expectEqual(read(wild)?.imports, [], "an import name pointing nowhere is skipped, not read")

    t.expectEqual(GameDetection.direct3d(imports: ["d3d10_1.dll", "d3d11.dll", "dxgi.dll", "d3d10core.dll"]),
                  [10, 11], "Direct3D versions are named by their DLLs, dxgi by none")
    t.expectEqual(GameDetection.direct3d(imports: ["d3d12.dll", "vulkan-1.dll"]), [],
                  "a program also importing Vulkan is unknown")
    t.expectEqual(GameDetection.direct3d(imports: ["d3d9.dll", "d3d11.dll"]), [],
                  "and so is one naming versions no one layer serves together")

    // a Steam-like game: a small .NET launcher, a large DirectX 9 game
    _ = program("batman/Binaries/BmLauncher.exe", windowsProgram(imports: ["mscoree.dll"], dotNet: true))
    _ = program("batman/Binaries/ShippingPC-BmGame.exe", windowsProgram(imports: ["d3d9.dll"], padding: 4096))
    _ = program("batman/Binaries/ModTool.exe", windowsProgram(imports: ["mscoree.dll"], dotNet: true))
    _ = program("batman/_CommonRedist/huge.exe", windowsProgram(imports: ["d3d12.dll"], padding: 65536))
    _ = program("batman/Binaries/CrashReportClient.exe", windowsProgram(imports: ["d3d11.dll"], padding: 65536))
    let batman = GameDetection.detect(path: scratch.root + "/batman/")
    t.expectEqual(batman.program, scratch.root + "/batman/Binaries/ShippingPC-BmGame.exe",
                  "the main program is the largest, past redistributables and crash reporters")
    t.expectEqual(batman.direct3d, [9], "its Direct3D version is what it imports")
    t.expect(batman.dotnet, "a .NET launcher beside it makes the game .NET")
    _ = program("tool/Game.exe", windowsProgram(imports: ["d3d11.dll"], padding: 4096))
    _ = program("tool/Editor.exe", windowsProgram(imports: ["mscoree.dll"], dotNet: true))
    t.expect(!GameDetection.detect(path: scratch.root + "/tool").dotnet,
             "any other .NET program beside it does not")
    _ = program("crash/TheCrashSite.exe", windowsProgram(imports: ["d3d11.dll"], padding: 4096))
    t.expectEqual(GameDetection.detect(path: scratch.root + "/crash").direct3d, [11],
                  "a game whose name holds \"crash\" is still its own main program")

    // the program imports none: the DLLs beside it say, a placed renderer not
    _ = program("unity/Game.exe", windowsProgram(imports: ["kernel32.dll"], padding: 8192))
    _ = program("unity/UnityPlayer.dll", windowsProgram(imports: ["d3d11.dll"]))
    _ = program("unity/d3d9.dll", windowsProgram(imports: ["d3d11.dll", "d3d9.dll"]))
    mkfifo(scratch.root + "/unity/pipe.dll", 0o644)
    let unity = GameDetection.detect(path: scratch.root + "/unity")
    t.expectEqual(unity.direct3d, [11], "a program importing none takes its DLLs' versions, past a pipe")
    t.expect(!unity.dotnet, "and is not .NET")

    _ = program("packed/Game.exe", windowsProgram(imports: ["kernel32.dll"]))
    t.expectEqual(GameDetection.detect(path: scratch.root + "/packed").direct3d, [],
                  "nothing found is unknown, not a guess")
    t.expectEqual(GameDetection.detect(path: scratch.root + "/missing"), GameDetection(),
                  "a folder that is not there is unknown")
    let own = GameDetection.detect(path: scratch.root + "/batman/Binaries/BmLauncher.exe")
    t.expect(own.dotnet, "a game of your own is read from the program it starts")

    testGameDetectionCache(&t, scratch: scratch)
}

func testGameDetectionCache(_ t: inout Harness, scratch: Scratch) {
    print("game detection cache")
    let file = scratch.root + "/detection.jsonl"
    let game = scratch.root + "/cached"
    let main = game + "/Game.exe"
    try? FileManager.default.createDirectory(atPath: game, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: main, contents: windowsProgram(imports: ["d3d11.dll"]))
    var reads = 0
    let cache = GameDetectionCache(file: file) { reads += 1; return GameDetection.detect(path: $0) }
    let request = GameDetectionCache.Request(key: "1", flags: "4", path: game)
    t.expectEqual(cache.answers([request])["1"]?.direct3d, [11], "a game is read")
    _ = cache.answers([request])
    t.expectEqual(reads, 1, "and kept while nothing changed")
    _ = cache.answers([GameDetectionCache.Request(key: "1", flags: "1026", path: game)])
    t.expectEqual(reads, 2, "read again when Steam's state for it changes")
    FileManager.default.createFile(atPath: main, contents: windowsProgram(imports: ["d3d9.dll"], padding: 64))
    let updated = GameDetectionCache.Request(key: "1", flags: "1026", path: game)
    t.expectEqual(cache.answers([updated])["1"]?.direct3d, [9], "and when its program changes")

    // killed partway: the game being read is unknown from then on
    let hung = GameDetectionCache.Request(key: "2", flags: "4", path: scratch.root + "/hung")
    let line = #"{"flags":"4","key":"2","path":"\#(hung.path)","pending":true}"# + "\n"
    if let handle = FileHandle(forWritingAtPath: file) {
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        handle.closeFile()
    }
    reads = 0
    let answers = cache.answers([updated, hung])
    t.expectEqual(answers["2"], GameDetection(), "a reading that never finished is unknown")
    t.expectEqual(reads, 0, "and is not tried again on every read")
    _ = cache.answers([updated])
    let lines = (try? String(contentsOfFile: file, encoding: .utf8))?.split(separator: "\n").count
    t.expectEqual(lines, 1, "a game no longer asked for is forgotten, one line kept per game")
    FileManager.default.createFile(atPath: file, contents: Data("not json\n".utf8))
    t.expectEqual(cache.answers([updated])["1"]?.direct3d, [9], "an unreadable cache is read afresh")
}
