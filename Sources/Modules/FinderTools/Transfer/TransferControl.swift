import Foundation

/// Pause / resume / cancel for one transfer, shared between the UI and the
/// worker thread. The worker calls `checkpoint()` between chunks: it blocks
/// while paused and throws once cancelled.
final class TransferControl: @unchecked Sendable {
    private let cond = NSCondition()
    private var paused = false
    private var cancelled = false

    var isPaused: Bool { cond.lock(); defer { cond.unlock() }; return paused }
    var isCancelled: Bool { cond.lock(); defer { cond.unlock() }; return cancelled }

    func pause() { cond.lock(); paused = true; cond.unlock() }

    func resume() {
        cond.lock()
        paused = false
        cond.broadcast()
        cond.unlock()
    }

    func cancel() {
        cond.lock()
        cancelled = true
        cond.broadcast()
        cond.unlock()
    }

    /// Waits while paused; throws `CancellationError` once cancelled.
    func checkpoint() throws {
        cond.lock()
        while paused && !cancelled { cond.wait() }
        let stop = cancelled
        cond.unlock()
        if stop { throw CancellationError() }
    }

    /// Sleeps up to `seconds`, waking early (and throwing) on cancel.
    func sleep(_ seconds: TimeInterval) throws {
        cond.lock()
        if !cancelled { _ = cond.wait(until: Date().addingTimeInterval(seconds)) }
        let stop = cancelled
        cond.unlock()
        if stop { throw CancellationError() }
    }
}

/// Where a transfer is, written by the worker and read by the UI a few times a second.
struct TransferSnapshot: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case preparing
        case copying
        case verifying
        /// A drive went away mid-copy; carries the volume's name.
        case waitingForVolume(String)
        case finishing
    }

    var phase: Phase = .preparing
    var totalBytes: Int64 = 0
    var copiedBytes: Int64 = 0
    var verifiedBytes: Int64 = 0
    var verifying = false
    var currentName = ""
    var fileIndex = 0
    var fileCount = 0
}

/// Lock-protected snapshot the worker updates on every chunk.
final class SnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = TransferSnapshot()

    func read() -> TransferSnapshot { lock.lock(); defer { lock.unlock() }; return value }

    func update(_ change: (inout TransferSnapshot) -> Void) {
        lock.lock()
        change(&value)
        lock.unlock()
    }
}
