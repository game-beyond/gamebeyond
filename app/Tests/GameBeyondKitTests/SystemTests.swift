import Darwin
import Foundation
import GameBeyondSystem
import TestHarness

/// Run as `GameBeyondKitTests hold-lock FOLDER`: takes the lock, says so, waits to be killed.
func holdLockForever(_ path: String) -> Never {
    let lock = Folder.open(path).flatMap { try? FileLock.acquire("lock", in: $0, timeout: 1, busy: "busy") }
    FileManager.default.createFile(atPath: path + "/held", contents: nil)
    _ = withExtendedLifetime(lock) { sleep(3600) }
    exit(0)
}

func testSystem(_ t: inout Harness) {
    print("system primitives")
    let scratch = Scratch()
    defer { scratch.remove() }
    guard let folder = Folder.open(scratch.root) else {
        t.expect(false, "could not open the scratch folder")
        return
    }

    var child: pid_t = 0
    let arguments = [CommandLine.arguments[0], "hold-lock", scratch.root]
    var argv = arguments.map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    guard posix_spawn(&child, arguments[0], nil, nil, &argv, environ) == 0 else {
        t.expect(false, "could not start the lock holder")
        return
    }
    var waited = 0
    while !FileManager.default.fileExists(atPath: scratch.root + "/held") && waited < 100 {
        usleep(50_000)
        waited += 1
    }
    let whileHeld = try? FileLock.acquire("lock", in: folder, timeout: 0.3, busy: "busy")
    t.expect(whileHeld == nil, "a lock a live process holds is not taken")
    kill(child, SIGKILL)
    var status: Int32 = 0
    waitpid(child, &status, 0)
    let afterKill = try? FileLock.acquire("lock", in: folder, timeout: 0.1, busy: "busy")
    t.expect(afterKill != nil, "a lock whose holder was killed with SIGKILL is free at once")
    afterKill?.release()

    let vanishing = scratch.root + "/vanishing"
    try? FileManager.default.createDirectory(atPath: vanishing, withIntermediateDirectories: false)
    var holder: pid_t = 0
    var holderArgv = [CommandLine.arguments[0], "hold-lock", vanishing].map { strdup($0) } + [nil]
    defer { holderArgv.forEach { free($0) } }
    if posix_spawn(&holder, CommandLine.arguments[0], nil, nil, &holderArgv, environ) == 0, let held = Folder.open(vanishing) {
        waited = 0
        while !FileManager.default.fileExists(atPath: vanishing + "/held") && waited < 100 {
            usleep(50_000)
            waited += 1
        }
        try? FileManager.default.removeItem(atPath: vanishing)
        let started = Date()
        let gone = try? FileLock.acquire("lock", in: held, timeout: 5, busy: "busy")
        t.expect(gone == nil && Date().timeIntervalSince(started) < 1, "a folder deleted while waiting fails at once")
        kill(holder, SIGKILL)
        waitpid(holder, &status, 0)
    } else {
        t.expect(false, "could not start the second lock holder")
    }

    symlink(scratch.root + "/elsewhere", scratch.root + "/linked")
    t.expect((try? FileLock.acquire("linked", in: folder, timeout: 0.1, busy: "busy")) == nil, "a linked lock is refused")
    t.expect(!FileManager.default.fileExists(atPath: scratch.root + "/elsewhere"), "and nothing is created through it")
    mkfifo(scratch.root + "/fifo", 0o644)
    t.expect((try? FileLock.acquire("fifo", in: folder, timeout: 0.1, busy: "busy")) == nil, "a FIFO lock is refused")
    t.expect(folder.hash("fifo") == nil, "a FIFO is never hashed, and hashing it does not hang")
    t.expect(folder.folder("linked") == nil, "a folder link is never opened as a folder")

    scratch.write("original\n", scratch.root + "/target")
    TestHooks.configure(["GAMEBEYOND_TEST_FAIL_AT": "copy:1"])
    let failed = try? StagedFile.copy(from: scratch.root + "/target", to: folder, "staged", mode: 0o644)
    TestHooks.configure([:])
    t.expect(failed == nil && !folder.status("staged").exists, "an interrupted copy leaves no staged file")
    FileManager.default.createFile(atPath: scratch.root + "/staged", contents: Data("theirs".utf8))
    t.expect((try? StagedFile.write(Data("mine".utf8), to: folder, "staged", mode: 0o644)) == nil,
             "staging never writes over an existing file")
    t.expectEqual(try? String(contentsOfFile: scratch.root + "/staged", encoding: .utf8), "theirs", "which is left whole")
    t.expect((try? folder.rename("target", to: folder, "staged")) == nil, "an exclusive rename never replaces")
    t.expect((try? StagedFile.write(Data("x".utf8), to: folder, "linked", mode: 0o644)) == nil,
             "staging never writes through a link")
}
