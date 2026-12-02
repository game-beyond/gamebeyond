import Foundation

/// Test-only faults, off unless a GAMEBEYOND_TEST_* variable asks:
/// - PAUSE_COPY=n / PAUSE_RENAME=n: before the nth copy or rename, touch
///   $GAMEBEYOND_TEST_STATE/mark and wait two seconds, so a test can signal or kill there
/// - FAIL_AT=copy:n / rename:n / write:n: the nth copy, rename or state write fails
/// - CRASH_AT=point: the process kills itself there, and CRASH_PID with it, as
///   a power loss would stop both; only with GAMEBEYOND_DATA set
/// - HASH_FAILS=1: no file can be hashed
/// - IGNORE_SPACE=1: skip the free-space check, so a full disk is met mid-copy
public enum TestHooks {
    nonisolated(unsafe) private static var environment = ProcessInfo.processInfo.environment
    nonisolated(unsafe) private static var counts: [String: Int] = [:]

    nonisolated(unsafe) private static var observer: ((String, Int) -> Void)?

    /// replaces the variables read, for tests running in-process; `observer`
    /// runs before each counted step, so a test can change the disk there
    public static func configure(_ variables: [String: String], observer: ((String, Int) -> Void)? = nil) {
        environment = variables
        counts = [:]
        self.observer = observer
    }

    public static var hashFails: Bool { environment["GAMEBEYOND_TEST_HASH_FAILS"] == "1" }
    public static var ignoresSpace: Bool { environment["GAMEBEYOND_TEST_IGNORE_SPACE"] == "1" }

    /// dies at once, with no cleanup, when the test asks for a crash at point
    public static func crash(at point: String) {
        guard environment["GAMEBEYOND_DATA"] != nil, environment["GAMEBEYOND_TEST_CRASH_AT"] == point else { return }
        // the runtime that ran this dies with it, so nothing cleans up after
        if let caller = environment["GAMEBEYOND_TEST_CRASH_PID"].flatMap(Int32.init), caller > 1 { kill(caller, SIGKILL) }
        kill(getpid(), SIGKILL)
    }

    /// counts one step of a kind ("copy", "rename"), pausing or failing there if asked
    public static func step(_ kind: String) throws {
        let number = (counts[kind] ?? 0) + 1
        counts[kind] = number
        observer?(kind, number)
        if environment["GAMEBEYOND_TEST_PAUSE_\(kind.uppercased())"] == String(number) {
            if let state = environment["GAMEBEYOND_TEST_STATE"] {
                FileManager.default.createFile(atPath: state + "/mark", contents: nil)
            }
            sleep(2)
        }
        if environment["GAMEBEYOND_TEST_FAIL_AT"] == "\(kind):\(number)" {
            throw RuntimeError("injected failure at \(kind) \(number)", code: 2)
        }
    }
}
