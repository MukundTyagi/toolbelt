import AppKit
import Combine

/// One copy, move or compress shown in the Transfers window.
@MainActor
final class TransferJob: ObservableObject, Identifiable {
    enum Kind { case copy, move, compress }

    enum State: Equatable {
        case waiting, running, done, cancelled
        case failed(String)

        var isFinished: Bool {
            switch self {
            case .done, .cancelled, .failed: return true
            case .waiting, .running: return false
            }
        }
    }

    let id = UUID()
    let kind: Kind
    let sources: [URL]
    /// The destination folder, or the zip being made.
    let destination: URL
    let verify: Bool
    let conflicts: [String: ConflictChoice]
    let control = TransferControl()
    let box = SnapshotBox()

    @Published fileprivate(set) var state: State = .waiting
    @Published fileprivate(set) var snapshot = TransferSnapshot()
    @Published private(set) var isPaused = false
    /// Bytes per second, smoothed over the last few seconds.
    @Published fileprivate(set) var speed: Double = 0
    @Published fileprivate(set) var results: [URL] = []
    @Published fileprivate(set) var warnings: [String] = []

    fileprivate var samples: [(time: Date, bytes: Int64)] = []
    fileprivate var startedAt: Date?
    /// Volumes it reads or writes: jobs on different drives run side by side.
    let volumes: Set<String>

    init(kind: Kind, sources: [URL], destination: URL, verify: Bool, conflicts: [String: ConflictChoice] = [:]) {
        self.kind = kind
        self.sources = sources
        self.destination = destination
        self.verify = verify
        self.conflicts = conflicts
        let paths = sources + [destination.deletingLastPathComponent(), destination]
        volumes = Set(paths.compactMap { (try? $0.resourceValues(forKeys: [.volumeURLKey]).volume)?.path })
    }

    var title: String {
        let what = sources.count == 1 ? "“\(sources[0].lastPathComponent)”" : "\(sources.count) items"
        switch kind {
        case .copy: return "Copying \(what) to “\(destination.lastPathComponent)”"
        case .move: return "Moving \(what) to “\(destination.lastPathComponent)”"
        case .compress: return "Compressing \(what)"
        }
    }

    var doneTitle: String {
        let what = sources.count == 1 ? "“\(sources[0].lastPathComponent)”" : "\(sources.count) items"
        switch kind {
        case .copy: return "Copied \(what) to “\(destination.lastPathComponent)”"
        case .move: return "Moved \(what) to “\(destination.lastPathComponent)”"
        case .compress: return "Made “\(destination.lastPathComponent)”"
        }
    }

    var icon: NSImage { NSWorkspace.shared.icon(forFile: sources[0].path) }

    /// Seconds left at the current speed, once there's enough to go on.
    var timeLeft: TimeInterval? {
        guard state == .running, !isPaused, speed > 0, let startedAt, Date().timeIntervalSince(startedAt) > 2 else { return nil }
        let s = snapshot
        var left = Double(max(0, s.totalBytes - s.copiedBytes))
        // Checking reads everything back once more.
        if s.verifying { left += Double(max(0, s.totalBytes - s.verifiedBytes)) }
        return left / speed
    }

    func pause() { control.pause(); isPaused = true }
    func resume() { control.resume(); isPaused = false }
    func cancel() { control.resume(); control.cancel() }

    fileprivate func refresh() {
        let s = box.read()
        if s != snapshot { snapshot = s }
        let now = Date()
        let progress = s.copiedBytes + (s.verifying ? s.verifiedBytes : 0)
        samples.append((now, progress))
        samples.removeAll { now.timeIntervalSince($0.time) > 4 }
        if let first = samples.first, now.timeIntervalSince(first.time) > 0.5 {
            speed = isPaused ? 0 : Double(progress - first.bytes) / now.timeIntervalSince(first.time)
        }
    }
}

/// Runs transfers off the main thread, one per drive at a time, and keeps
/// the Transfers window's list up to date.
@MainActor
final class TransferQueue: ObservableObject {
    static let shared = TransferQueue()

    @Published private(set) var jobs: [TransferJob] = []
    private var timer: Timer?
    /// Called when a job finishes (for the toast).
    var onFinish: ((TransferJob) -> Void)?
    /// Called once a job has run long enough to deserve a window.
    var onLongRunning: (() -> Void)?

    var activeJobs: [TransferJob] { jobs.filter { !$0.state.isFinished } }

    @discardableResult
    func enqueue(_ job: TransferJob) -> TransferJob {
        jobs.append(job)
        startReady()
        return job
    }

    func remove(_ job: TransferJob) {
        jobs.removeAll { $0.id == job.id }
    }

    func clearFinished() {
        jobs.removeAll { $0.state.isFinished }
    }

    private func startReady() {
        var busy = Set(jobs.filter { $0.state == .running }.flatMap(\.volumes))
        for job in jobs where job.state == .waiting {
            guard busy.isDisjoint(with: job.volumes) else { continue }
            busy.formUnion(job.volumes)
            start(job)
        }
        updateTimer()
    }

    private func start(_ job: TransferJob) {
        job.state = .running
        job.startedAt = Date()
        let kind = job.kind
        let request = TransferRequest(kind: kind == .move ? .move : .copy, sources: job.sources,
                                      destination: job.destination, verify: job.verify, conflicts: job.conflicts)
        let control = job.control
        let box = job.box
        let sources = job.sources
        let destination = job.destination
        let thread = Thread {
            let result: Result<TransferOutcome, Error>
            do {
                if kind == .compress {
                    let zip = try CompressOperation(sources: sources, control: control, box: box).run(output: destination)
                    result = .success(TransferOutcome(created: [zip]))
                } else {
                    result = .success(try CopyOperation(request: request, control: control, box: box).run())
                }
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.finish(job, result) }
            }
        }
        thread.qualityOfService = .userInitiated
        thread.name = "Toolbelt transfer"
        thread.start()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            MainActor.assumeIsolated {
                if job.state == .running { self?.onLongRunning?() }
            }
        }
    }

    private func finish(_ job: TransferJob, _ result: Result<TransferOutcome, Error>) {
        job.refresh()
        switch result {
        case .success(let outcome):
            job.results = outcome.created
            job.warnings = outcome.warnings
            job.state = .done
        case .failure(let error):
            job.state = error is CancellationError ? .cancelled : .failed(error.localizedDescription)
        }
        onFinish?(job)
        // Finished rows linger briefly so a glance still shows what happened.
        if job.state == .done || job.state == .cancelled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                MainActor.assumeIsolated { self?.remove(job) }
            }
        }
        startReady()
    }

    private func updateTimer() {
        let running = jobs.contains { $0.state == .running }
        if running, timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for job in self.jobs where job.state == .running { job.refresh() }
                    self.updateTimer()
                }
            }
        } else if !running, let t = timer {
            t.invalidate()
            timer = nil
        }
    }
}
