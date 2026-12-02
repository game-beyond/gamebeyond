import Darwin
import Foundation
import GameBeyondSystem
import TestHarness

/// Run as `GameBeyondKitTests hold-lock PATH`: takes the lock, says so, waits to be killed.
func holdLockForever(_ path: String) -> Never {
    let lock = try? FileLock.acquire(path, timeout: 1, busy: "busy")
    FileManager.default.createFile(atPath: path + ".held", contents: nil)
    _ = withExtendedLifetime(lock) { sleep(3600) }
    exit(0)
}

func testSystem(_ t: inout Harness) {
    print("system primitives")
    let scratch = Scratch()
    defer { scratch.remove() }
    let lockPath = scratch.root + "/lock"

    var child: pid_t = 0
    let arguments = [CommandLine.arguments[0], "hold-lock", lockPath]
    var argv = arguments.map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    guard posix_spawn(&child, arguments[0], nil, nil, &argv, environ) == 0 else {
        t.expect(false, "could not start the lock holder")
        return
    }
    var waited = 0
    while !FileManager.default.fileExists(atPath: lockPath + ".held") && waited < 100 {
        usleep(50_000)
        waited += 1
    }
    let whileHeld = try? FileLock.acquire(lockPath, timeout: 0.3, busy: "busy")
    t.expect(whileHeld == nil, "a lock a live process holds is not taken")
    kill(child, SIGKILL)
    var status: Int32 = 0
    waitpid(child, &status, 0)
    let afterKill = try? FileLock.acquire(lockPath, timeout: 0.1, busy: "busy")
    t.expect(afterKill != nil, "a lock whose holder was killed with SIGKILL is free at once")
    afterKill?.release()

    symlink(scratch.root + "/elsewhere", scratch.root + "/linked")
    t.expect((try? FileLock.acquire(scratch.root + "/linked", timeout: 0.1, busy: "busy")) == nil, "a linked lock is refused")
    t.expect(!FileManager.default.fileExists(atPath: scratch.root + "/elsewhere"), "and nothing is created through it")
    mkfifo(scratch.root + "/fifo", 0o644)
    t.expect((try? FileLock.acquire(scratch.root + "/fifo", timeout: 0.1, busy: "busy")) == nil, "a FIFO lock is refused")
    t.expect(SHA256File.hash(scratch.root + "/fifo") == nil, "a FIFO is never hashed, and hashing it does not hang")

    scratch.write("original\n", scratch.root + "/target")
    TestHooks.configure(["GAMEBEYOND_TEST_FAIL_AT": "copy:1"])
    let failed = try? StagedFile.copy(from: scratch.root + "/target", to: scratch.root + "/staged", mode: 0o644)
    TestHooks.configure([:])
    t.expect(failed == nil && !FileManager.default.fileExists(atPath: scratch.root + "/staged"),
             "an interrupted copy leaves no staged file")
    FileManager.default.createFile(atPath: scratch.root + "/staged", contents: Data("theirs".utf8))
    t.expect((try? StagedFile.write(Data("mine".utf8), to: scratch.root + "/staged", mode: 0o644)) == nil,
             "staging never writes over an existing file")
    t.expectEqual(try? String(contentsOfFile: scratch.root + "/staged", encoding: .utf8), "theirs", "which is left whole")
    t.expect((try? Rename.exclusive(scratch.root + "/target", scratch.root + "/staged")) == nil,
             "an exclusive rename never replaces")
}
