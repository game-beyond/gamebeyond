import AppKit
import GameBeyondCore
import SwiftUI

struct CommandResult: Sendable {
    let code: Int32
    let output: String
}

/// Holds the process a command is running in, so it can be cancelled.
final class RunningCommand: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    /// Called once the process has started. False when Cancel came first; the
    /// process has then been stopped.
    func adopt(_ process: Process) -> Bool {
        lock.lock()
        self.process = process
        let cancelled = self.cancelled
        lock.unlock()
        if cancelled { Self.stop(process) }
        return !cancelled
    }

    func cancel() {
        lock.lock()
        let target = process
        cancelled = true
        lock.unlock()
        if let target { Self.stop(target) }
    }

    /// The whole process group, not only bash: a copy runs in a child `ditto`
    /// that ignored bash's TERM and kept copying for as long as it took.
    /// Process starts each command as the leader of its own group.
    static func stop(_ process: Process, signal: Int32 = SIGTERM) {
        let pid = process.processIdentifier
        guard pid > 0, process.isRunning else { return }
        if kill(-pid, signal) != 0 { process.terminate() }
    }

    /// Kills a reading's command that has not finished in time, so one that
    /// hangs cannot keep its thread and pipe for good.
    static func stop(_ process: Process, after seconds: Double) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
            stop(process, signal: SIGKILL)
        }
    }

    /// Whether its process is still going, as quitting waits for it.
    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return process?.isRunning ?? false
    }

    var wasCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

enum CommandRunner {
    static func run(
        _ executable: String,
        _ arguments: [String],
        environment: String? = nil
    ) async -> CommandResult {
        await run(executable, arguments, onProgress: nil, environment: environment)
    }

    /// Runs a command, reporting each line it prints.
    ///
    /// `create` and `install` download hundreds of megabytes and take minutes,
    /// so their output is the only progress there is. curl draws its bar with
    /// carriage returns rather than newlines, hence splitting on both.
    ///
    /// Waiting on the process blocks its thread for as long as the command
    /// runs, minutes for an install, so it is not one of the shared pool's.
    ///
    /// - Parameter timeout: for readings: the command is killed past it.
    static func run(
        _ executable: String,
        _ arguments: [String],
        onProgress: (@Sendable (String) -> Void)?,
        handle: RunningCommand? = nil,
        environment: String? = nil,
        timeout: Double? = nil
    ) async -> CommandResult {
        await BlockingWork.value { () -> CommandResult in
            if handle?.wasCancelled == true { return CommandResult(code: 1, output: "Cancelled") }
            // A raw pipe read with read(2): a FileHandle raises an Objective-C
            // exception, which crashes the app, when it is closed while being
            // read, and a child that outlives the command still holds it.
            var descriptors: [Int32] = [0, 0]
            guard pipe(&descriptors) == 0 else {
                return CommandResult(code: 1, output: "Could not start the command")
            }
            let (readEnd, writeEnd) = (descriptors[0], descriptors[1])
            // Neither end may leak into another command started meanwhile,
            // which would keep this one's output open after it exits.
            _ = fcntl(readEnd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(writeEnd, F_SETFD, FD_CLOEXEC)
            let writer = FileHandle(fileDescriptor: writeEnd, closeOnDealloc: true)

            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            // Which client's Wine environment the command acts on.
            if let environment {
                var variables = ProcessInfo.processInfo.environment
                variables["GAMEBEYOND_ENV"] = environment
                process.environment = variables
            }
            process.standardOutput = writer
            process.standardError = writer

            // Read as it arrives: the pipe buffer is finite, so waiting for
            // exit before draining would deadlock a chatty command. The reader
            // alone closes its end, once every writer has gone.
            let output = Output(onProgress: onProgress)
            do {
                try process.run()
            } catch {
                try? writer.close()
                close(readEnd)
                return CommandResult(code: 1, output: error.localizedDescription)
            }
            try? writer.close()
            Thread.detachNewThread { output.read(readEnd) }
            _ = handle?.adopt(process)
            if let timeout { RunningCommand.stop(process, after: timeout) }
            process.waitUntilExit()
            // The end of the output is the end of every writer, and a child
            // that outlives the command (one that ignored Cancel, or a server
            // it started) can hold the pipe open indefinitely. Past the
            // command's own exit, wait only briefly for the rest.
            output.waitForEnd(seconds: handle?.wasCancelled == true ? 1 : 5)

            return CommandResult(code: process.terminationStatus, output: output.text)
        }
    }
}

/// A command's output as its reading thread receives it.
private final class Output: @unchecked Sendable {
    private let lock = NSLock()
    private let ended = DispatchSemaphore(value: 0)
    private var collected = Data()
    private var finished = false
    private let onProgress: (@Sendable (String) -> Void)?

    init(onProgress: (@Sendable (String) -> Void)?) {
        self.onProgress = onProgress
    }

    func append(_ chunk: Data) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        collected.append(chunk)
        lock.unlock()
        guard let onProgress else { return }
        let pieces = String(decoding: chunk, as: UTF8.self)
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
        if let last = pieces.last {
            let line = last.trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { onProgress(line) }
        }
    }

    /// Reads until every writer has closed the pipe, then closes it.
    func read(_ descriptor: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                append(Data(buffer[0..<count]))
            } else if count < 0, errno == EINTR {
                continue
            } else {
                break
            }
        }
        close(descriptor)
        ended.signal()
    }

    func waitForEnd(seconds: Double) {
        _ = ended.wait(timeout: .now() + seconds)
        lock.lock()
        finished = true
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: collected, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
