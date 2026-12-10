// Adapted from Compressaton, a target-size compressor by the same author.
import Foundation

struct ProcessResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var succeeded: Bool { exitCode == 0 }
}

enum ProcessError: LocalizedError {
    case launchFailed(tool: String, underlying: String)
    case failed(tool: String, exitCode: Int32, stderr: String)

    var errorDescription: String? {
        switch self {
        case let .launchFailed(tool, underlying):
            return "Couldn't start \(tool): \(underlying)"
        case let .failed(tool, code, stderr):
            let detail = ProcessError.meaningfulLine(from: stderr) ?? "exit code \(code)"
            return "\(tool) failed: \(detail)"
        }
    }

    /// ffmpeg puts the actual problem in the last few stderr lines, under a
    /// wall of banner text. Pull out something a human can act on.
    static func meaningfulLine(from stderr: String) -> String? {
        let lines = stderr
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // Prefer an explicit error line, else fall back to the last line.
        let markers = ["Error", "error", "Invalid", "No such file", "Unable", "Unknown", "not supported"]
        if let hit = lines.last(where: { line in markers.contains(where: line.contains) }) {
            return hit
        }
        return lines.last
    }
}

/// Accumulates a pipe's output, emitting complete lines as they arrive.
///
/// ffmpeg separates progress lines with `\n` on stdout but uses `\r` to
/// overwrite the status line on stderr, so both count as terminators.
private final class LineAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private var retained = Data()
    private let onLine: (@Sendable (String) -> Void)?

    /// Long encodes produce a lot of stderr; only the tail is ever useful.
    private let retainLimit = 64 * 1024

    init(onLine: (@Sendable (String) -> Void)?) {
        self.onLine = onLine
    }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }

        lock.lock()
        retained.append(data)
        if retained.count > retainLimit {
            retained.removeFirst(retained.count - retainLimit)
        }
        pending.append(data)

        var lines: [String] = []
        while let idx = pending.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let slice = pending[pending.startIndex..<idx]
            if !slice.isEmpty, let text = String(data: slice, encoding: .utf8) {
                lines.append(text)
            }
            pending.removeSubrange(pending.startIndex...idx)
        }
        lock.unlock()

        for line in lines { onLine?(line) }
    }

    /// Flushes any trailing partial line and returns everything retained.
    func finish() -> String {
        lock.lock()
        let tail = pending
        pending = Data()
        let all = retained
        lock.unlock()

        if !tail.isEmpty, let text = String(data: tail, encoding: .utf8) {
            onLine?(text)
        }
        return String(data: all, encoding: .utf8) ?? ""
    }
}

/// Thread-safe handle to a running process, so the cancellation handler can
/// reach it without racing the launch.
private final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    /// Returns false if cancellation already happened, meaning: don't launch.
    func adopt(_ proc: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return false }
        process = proc
        return true
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let proc = process
        lock.unlock()

        guard let proc, proc.isRunning else { return }
        proc.terminate() // SIGTERM: ffmpeg finalises and exits promptly
    }

    var wasCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
}

enum ProcessRunner {
    /// Runs `executable` to completion, streaming stdout/stderr line by line.
    ///
    /// Both pipes are drained continuously via readability handlers — reading
    /// them only after `waitUntilExit()` deadlocks as soon as a child fills
    /// the 64 KB pipe buffer, which ffmpeg does within seconds.
    ///
    /// Cooperates with task cancellation: cancelling the surrounding Task
    /// sends SIGTERM and throws `CancellationError`.
    @discardableResult
    static func run(
        _ executable: URL,
        _ arguments: [String],
        currentDirectory: URL? = nil,
        onStdoutLine: (@Sendable (String) -> Void)? = nil,
        onStderrLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        let toolName = executable.lastPathComponent
        let box = ProcessBox()

        let result: ProcessResult = try await withTaskCancellationHandler {
            try Task.checkCancellation()

            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessResult, Error>) in
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                if let currentDirectory {
                    process.currentDirectoryURL = currentDirectory
                }

                // Never let a child block waiting on a terminal we don't have.
                process.standardInput = FileHandle.nullDevice

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                let outAcc = LineAccumulator(onLine: onStdoutLine)
                let errAcc = LineAccumulator(onLine: onStderrLine)

                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    outAcc.append(handle.availableData)
                }
                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    errAcc.append(handle.availableData)
                }

                process.terminationHandler = { proc in
                    // Detach the handlers, then drain whatever landed between
                    // the last callback and exit.
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil

                    outAcc.append(((try? outPipe.fileHandleForReading.readToEnd()) ?? nil) ?? Data())
                    errAcc.append(((try? errPipe.fileHandleForReading.readToEnd()) ?? nil) ?? Data())

                    let stdout = outAcc.finish()
                    let stderr = errAcc.finish()

                    try? outPipe.fileHandleForReading.close()
                    try? errPipe.fileHandleForReading.close()

                    if box.wasCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(returning: ProcessResult(
                            exitCode: proc.terminationStatus,
                            stdout: stdout,
                            stderr: stderr
                        ))
                    }
                }

                guard box.adopt(process) else {
                    continuation.resume(throwing: CancellationError())
                    return
                }

                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: ProcessError.launchFailed(
                        tool: toolName,
                        underlying: error.localizedDescription
                    ))
                }
            }
        } onCancel: {
            box.cancel()
        }

        return result
    }

    /// Convenience wrapper that turns a non-zero exit into a thrown error.
    @discardableResult
    static func runChecked(
        _ executable: URL,
        _ arguments: [String],
        onStdoutLine: (@Sendable (String) -> Void)? = nil,
        onStderrLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        let result = try await run(
            executable, arguments,
            onStdoutLine: onStdoutLine,
            onStderrLine: onStderrLine
        )
        guard result.succeeded else {
            throw ProcessError.failed(
                tool: executable.lastPathComponent,
                exitCode: result.exitCode,
                stderr: result.stderr
            )
        }
        return result
    }
}
