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

    // a Steam-like game: a small .NET launcher, a large DirectX 9 game
    _ = program("batman/Binaries/BmLauncher.exe", windowsProgram(imports: ["mscoree.dll"], dotNet: true))
    _ = program("batman/Binaries/ShippingPC-BmGame.exe", windowsProgram(imports: ["d3d9.dll"], padding: 4096))
    _ = program("batman/_CommonRedist/huge.exe", windowsProgram(imports: ["d3d12.dll"], padding: 65536))
    _ = program("batman/Binaries/UnrealCrashReporter.exe", windowsProgram(imports: ["d3d11.dll"], padding: 65536))
    scratch.write("""
        "InstallScript"
        {
            // comment
            "Run Process"
            {
                "DirectX" { "process 1" "%INSTALLDIR%\\\\_CommonRedist\\\\DXSETUP.exe" }
                ".NET 3.5" { "process 1" "dotnetfx35.exe" }
            }
            "Registry" { "HKEY_LOCAL_MACHINE\\\\Software" { "string" { "x" "y" } } }
        }
        """, scratch.root + "/batman/installscript.vdf")
    let batman = GameDetection.detect(path: scratch.root + "/batman/")
    t.expectEqual(batman.program, "Binaries/ShippingPC-BmGame.exe",
                  "the main program is the largest, past redistributables and crash reporters")
    t.expectEqual(batman.direct3d, [9], "its Direct3D version is what it imports")
    t.expect(batman.dotnet, "a .NET launcher beside it makes the game .NET")
    t.expectEqual(batman.redistributables, [".NET 3.5", "DirectX"],
                  "installscript.vdf's Run Process names what it installs")

    // the program imports none: the DLLs beside it say, a placed renderer not
    _ = program("unity/Game.exe", windowsProgram(imports: ["kernel32.dll"], padding: 8192))
    _ = program("unity/UnityPlayer.dll", windowsProgram(imports: ["d3d11.dll"]))
    _ = program("unity/d3d9.dll", windowsProgram(imports: ["d3d11.dll", "d3d9.dll"]))
    let unity = GameDetection.detect(path: scratch.root + "/unity")
    t.expectEqual(unity.direct3d, [11], "a program importing none takes its DLLs' versions")
    t.expect(!unity.dotnet, "and is not .NET")

    _ = program("packed/Game.exe", windowsProgram(imports: ["kernel32.dll"]))
    t.expectEqual(GameDetection.detect(path: scratch.root + "/packed").direct3d, [],
                  "nothing found is unknown, not a guess")
    t.expectEqual(GameDetection.detect(path: scratch.root + "/missing"), GameDetection(),
                  "a folder that is not there is unknown")
    let own = GameDetection.detect(path: scratch.root + "/batman/Binaries/BmLauncher.exe")
    t.expect(own.dotnet && own.program == "BmLauncher.exe",
             "a game of your own is read from the program it starts")
}
