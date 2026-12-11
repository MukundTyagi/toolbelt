import AppKit
import SwiftUI

/// The Transfers window: every copy, move and zip with its progress, speed,
/// time left, and pause / cancel buttons. Opens when a transfer takes more
/// than a moment and closes itself once the list is empty.
@MainActor
final class TransfersWindow: NSObject, NSWindowDelegate {
    static let shared = TransfersWindow()

    private var window: NSWindow?
    private let queue = TransferQueue.shared
    private var closeWork: DispatchWorkItem?

    func show(activate: Bool = false) {
        closeWork?.cancel()
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 120),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Transfers"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.moveToActiveSpace]
            w.level = .floating
            w.minSize = NSSize(width: 380, height: 110)
            let host = NSHostingController(rootView: TransfersView(queue: queue, onEmpty: { [weak self] in self?.closeSoon() }))
            host.sizingOptions = [.minSize, .preferredContentSize]
            w.contentViewController = host
            w.delegate = self
            w.setFrameAutosaveName("ToolbeltTransfers")
            if !w.setFrameUsingName("ToolbeltTransfers") { w.center() }
            window = w
        }
        if activate { NSApp.activate(ignoringOtherApps: true) }
        window?.orderFrontRegardless()
    }

    var isVisible: Bool { window?.isVisible == true }

    private func closeSoon() {
        closeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.queue.jobs.isEmpty else { return }
                self.window?.orderOut(nil)
            }
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }
}

private struct TransfersView: View {
    @ObservedObject var queue: TransferQueue
    var onEmpty: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if queue.jobs.isEmpty {
                Text("No transfers")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(queue.jobs) { job in
                            TransferRow(job: job, position: position(of: job))
                            if job.id != queue.jobs.last?.id { Divider().padding(.leading, 60) }
                        }
                    }
                    .padding(.top, 28)
                }
                footer
            }
        }
        .frame(minWidth: 380, idealWidth: 460, minHeight: 110, idealHeight: CGFloat(min(queue.jobs.count, 5)) * 88 + 64)
        .onChange(of: queue.jobs.isEmpty) { _, empty in if empty { onEmpty() } }
    }

    private func position(of job: TransferJob) -> (Int, Int)? {
        let waiting = queue.jobs.filter { !$0.state.isFinished }
        guard job.state == .waiting, let i = waiting.firstIndex(where: { $0.id == job.id }) else { return nil }
        return (i + 1, waiting.count)
    }

    @ViewBuilder private var footer: some View {
        let active = queue.activeJobs
        if !active.isEmpty || queue.jobs.contains(where: { $0.state.isFinished }) {
            Divider()
            HStack {
                let bytes = active.reduce(Int64(0)) { $0 + max(0, $1.snapshot.totalBytes - $1.snapshot.copiedBytes) }
                Text(active.isEmpty ? "All done" : "\(active.count) \(active.count == 1 ? "job" : "jobs") · \(ByteSize.format(Int(bytes))) to go")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if queue.jobs.contains(where: { $0.state.isFinished }) {
                    Button("Clear") { queue.clearFinished() }
                        .buttonStyle(.borderless).font(.caption)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
    }
}

private struct TransferRow: View {
    @ObservedObject var job: TransferJob
    let position: (Int, Int)?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(nsImage: job.icon)
                .resizable()
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(headline)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                if showsBar {
                    TwoToneBar(total: job.snapshot.totalBytes, copied: job.snapshot.copiedBytes,
                               verified: job.snapshot.verifying ? job.snapshot.verifiedBytes : nil,
                               dimmed: job.isPaused || isWaitingForDrive)
                }
                HStack {
                    Text(leftDetail).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(rightDetail).lineLimit(1)
                }
                .font(.system(size: 11))
                .foregroundStyle(detailColor)
            }
            buttons
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var isWaitingForDrive: Bool {
        if case .waitingForVolume = job.snapshot.phase { return true }
        return false
    }

    private var showsBar: Bool {
        switch job.state {
        case .running, .waiting: return true
        default: return false
        }
    }

    private var headline: String {
        switch job.state {
        case .done: return job.doneTitle
        case .cancelled: return "Stopped: " + job.title.lowercasedFirst
        case .failed: return "Couldn't finish " + job.title.lowercasedFirst
        case .waiting, .running:
            if job.isPaused { return "Paused: " + job.title.lowercasedFirst }
            if case .waitingForVolume(let name) = job.snapshot.phase { return "Waiting for “\(name)”" }
            return job.title
        }
    }

    private var leftDetail: String {
        let s = job.snapshot
        switch job.state {
        case .failed(let why): return why
        case .done:
            if let w = job.warnings.first { return w }
            return job.verify && job.kind != .compress ? "\(ByteSize.format(Int(s.totalBytes))), checked" : ByteSize.format(Int(s.totalBytes))
        case .cancelled: return "Items already finished were kept."
        case .waiting:
            if let (n, of) = position { return "Waiting · \(n) of \(of)" }
            return "Waiting"
        case .running:
            if case .waitingForVolume = s.phase { return "Plug the drive back in to carry on from where it stopped." }
            if s.phase == .preparing { return "Preparing…" }
            var text = "\(ByteSize.format(Int(s.copiedBytes))) of \(ByteSize.format(Int(s.totalBytes)))"
            if s.verifying, s.verifiedBytes > 0 { text += " · \(ByteSize.format(Int(s.verifiedBytes))) checked" }
            if !job.isPaused, job.speed > 0 { text += " · \(ByteSize.format(Int(job.speed)))/s" }
            return text
        }
    }

    private var rightDetail: String {
        guard job.state == .running, !job.isPaused else { return "" }
        if job.snapshot.fileCount > 1 { return "\(job.snapshot.fileIndex) of \(job.snapshot.fileCount) files" }
        guard let left = job.timeLeft else { return "" }
        return Self.describe(left)
    }

    private var detailColor: Color {
        if case .failed = job.state { return .red }
        if isWaitingForDrive { return .orange }
        return .secondary
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 6) {
            switch job.state {
            case .running, .waiting:
                Button {
                    job.isPaused ? job.resume() : job.pause()
                } label: {
                    Image(systemName: job.isPaused ? "play.circle.fill" : "pause.circle.fill")
                }
                .help(job.isPaused ? "Resume" : "Pause")
                Button { job.cancel() } label: { Image(systemName: "xmark.circle.fill") }
                    .help("Stop")
            case .done:
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting(job.results.isEmpty ? [job.destination] : job.results)
                } label: { Image(systemName: "magnifyingglass.circle.fill") }
                    .help("Show in Finder")
            case .failed, .cancelled:
                Button { TransferQueue.shared.remove(job) } label: { Image(systemName: "xmark.circle.fill") }
                    .help("Remove from list")
            }
        }
        .buttonStyle(.borderless)
        .font(.system(size: 17))
        .foregroundStyle(.secondary)
    }

    static func describe(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<10: return "A few seconds left"
        case ..<60: return "About \(Int((seconds / 5).rounded()) * 5) seconds left"
        case ..<90: return "About a minute left"
        case ..<3600: return "About \(Int((seconds / 60).rounded())) minutes left"
        default:
            let h = seconds / 3600
            return h < 1.5 ? "About an hour left" : "About \(Int(h.rounded())) hours left"
        }
    }
}

/// Blue for copied, green for the part already checked against the original.
private struct TwoToneBar: View {
    let total: Int64
    let copied: Int64
    let verified: Int64?
    let dimmed: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let frac = { (v: Int64) in total > 0 ? CGFloat(min(1, max(0, Double(v) / Double(total)))) : 0 }
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(Color.accentColor).frame(width: max(0, w * frac(copied)))
                if let verified {
                    Capsule().fill(Color.green).frame(width: max(0, w * frac(verified)))
                }
            }
            .opacity(dimmed ? 0.45 : 1)
        }
        .frame(height: 6)
        .animation(.linear(duration: 0.25), value: copied)
    }
}

private extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
