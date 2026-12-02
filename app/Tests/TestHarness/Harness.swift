import Foundation

/// A minimal assertion harness. The Command Line Tools ship no test runtime,
/// so the suite is an ordinary executable that exits non-zero on failure.
public struct Harness {
    public private(set) var passed = 0
    public private(set) var failed = 0

    public init() {}

    public mutating func expect(
        _ condition: Bool,
        _ label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if condition {
            passed += 1
        } else {
            failed += 1
            let name = URL(fileURLWithPath: "\(file)").lastPathComponent
            print("  FAIL \(label)  (\(name):\(line))")
        }
    }

    public mutating func expectEqual<T: Equatable>(
        _ actual: T,
        _ expected: T,
        _ label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        if actual == expected {
            passed += 1
        } else {
            failed += 1
            let name = URL(fileURLWithPath: "\(file)").lastPathComponent
            print("  FAIL \(label): expected [\(expected)], got [\(actual)]  (\(name):\(line))")
        }
    }

    public func report() -> Never {
        print("\n\(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
