import Darwin

/// The one error the runtime reports: a message for stderr and the exit code.
public struct RuntimeError: Error, CustomStringConvertible, Equatable {
    public let message: String
    public let code: Int32

    public init(_ message: String, code: Int32 = 1) {
        self.message = message
        self.code = code
    }

    public var description: String { message }

    /// "<what>: <strerror(errno)>", read at once so nothing clobbers errno first
    public static func system(_ what: String, code: Int32 = 2) -> RuntimeError {
        RuntimeError("\(what): \(String(cString: strerror(errno)))", code: code)
    }
}
