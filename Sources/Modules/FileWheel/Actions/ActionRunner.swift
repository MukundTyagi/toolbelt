import AppKit

/// Runs a chosen wheel action, drives the toast, and applies the
/// "edit in place" / "remove originals after converting" settings.
@MainActor
enum ActionRunner {
    /// - Parameter inPlace: overrides the "Edit files in place" setting
    ///   (the metadata editor has its own switch).
    /// The most recent in-place change, for "Undo Last File Change".
    private(set) static var lastChanges: [InPlace.Change] = []
    private(set) static var lastChangeTitle = ""
    private static var running: [UUID: Task<Void, Never>] = [:]
    /// The last job queued for each file path: a new job on the same file
    /// waits for it, so two edits can't read the same original and overwrite
    /// each other.
    private static var lastJobForPath: [String: Task<Void, Never>] = [:]

    static func run(_ action: WheelAction, on urls: [URL], inPlace: Bool? = nil) {
        guard let runner = action.run else { return }
        let settings = FileWheelSettings.shared
        let inPlace = inPlace ?? settings.editInPlace
        let removeConverted = settings.removeOriginalsAfterConvert
        let started = Date()
        let id = UUID()
        let title = action.progressTitle
        let cancel: () -> Void = { running[id]?.cancel() }
        HUD.shared.working(title, detail: urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) files", cancel: cancel)
        // Sizes now, before an in-place edit changes them.
        let sizesBefore = Dictionary(urls.map { ($0, OutputNamer.fileSize($0)) }, uniquingKeysWith: { a, _ in a })
        let report: @Sendable (Int, Int, String) -> Void = { done, total, current in
            Task { @MainActor in HUD.shared.updateWorking(title, detail: "\(done + 1) of \(total) · \(current)") }
        }

        let earlier = urls.compactMap { lastJobForPath[$0.standardizedFileURL.path] }
        let task = Task {
            defer { running[id] = nil }
            for job in earlier { await job.value }
            do {
                try Task.checkCancellation()
                let outcome: ActionOutcome
                if action.runsOnMain {
                    outcome = try await ActionProgress.$report.withValue(report) { try await runner(urls) }
                } else {
                    let work = Task.detached(priority: .userInitiated) {
                        try await ActionProgress.$report.withValue(report) { try await runner(urls) }
                    }
                    outcome = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                }
                try Task.checkCancellation()
                Log.action.info("\(action.id, privacy: .public) finished in \(Date().timeIntervalSince(started), privacy: .public)s")
                switch outcome {
                case .handled:
                    HUD.shared.hide()
                case let .copied(text):
                    let preview = text.count > 80 ? String(text.prefix(80)) + "…" : text
                    HUD.shared.success("Copied to clipboard", detail: preview.replacingOccurrences(of: "\n", with: " "))
                case let .files(outputs, mode, sources, failures):
                    let inputs = sources ?? urls
                    let (finals, changes, placeFailures) = await Task.detached(priority: .userInitiated) {
                        place(outputs, for: inputs, mode: mode, inPlace: inPlace, removeConverted: removeConverted)
                    }.value
                    let failures = failures + placeFailures
                    if !changes.isEmpty {
                        lastChanges = changes
                        lastChangeTitle = action.title
                    }
                    let before = inputs.reduce(0) { $0 + (sizesBefore[$1] ?? 0) }
                    finish(action, finals: finals, changes: changes, beforeBytes: before, failures: failures, total: urls.count)
                }
            } catch is CancellationError {
                Log.action.notice("\(action.id, privacy: .public) cancelled")
                HUD.shared.success("Cancelled", detail: action.title)
            } catch {
                Log.action.error("\(action.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                HUD.shared.failure("\(action.title) failed", detail: error.localizedDescription)
            }
        }
        running[id] = task
        for url in urls {
            let path = url.standardizedFileURL.path
            lastJobForPath[path] = task
            Task {
                await task.value
                if lastJobForPath[path] == task { lastJobForPath[path] = nil }
            }
        }
    }

    /// Restores the files the last in-place edit changed.
    static func undoLast() {
        let changes = lastChanges
        guard !changes.isEmpty else { return }
        lastChanges = []
        Task {
            do {
                try await Task.detached { try InPlace.undo(changes) }.value
                HUD.shared.success("Undone: \(lastChangeTitle)",
                                   detail: changes.count == 1 ? changes[0].original.lastPathComponent : "\(changes.count) files restored",
                                   reveal: changes.map(\.original))
            } catch {
                HUD.shared.failure("Couldn't undo", detail: error.localizedDescription)
            }
        }
    }

    /// Applies the in-place / remove-originals settings to fresh outputs.
    /// Never throws part-way: a file that can't be placed keeps its output
    /// beside the original and is reported in `failures`, while the changes
    /// already made stay undoable.
    nonisolated static func place(_ outputs: [URL], for urls: [URL], mode: OutputMode,
                                  inPlace: Bool, removeConverted: Bool) -> (finals: [URL], changes: [InPlace.Change], failures: [String]) {
        guard outputs.count == urls.count else { return (outputs, [], []) }
        var finals = outputs
        var changes: [InPlace.Change] = []
        var failures: [String] = []
        for (i, (original, output)) in zip(urls, outputs).enumerated() {
            do {
                switch mode {
                case .edit where inPlace:
                    let (final, change) = try InPlace.apply(original: original, output: output)
                    finals[i] = final
                    changes.append(change)
                case .convert where removeConverted:
                    changes.append(try InPlace.setAside(original))
                default:
                    break
                }
            } catch {
                failures.append("\(original.lastPathComponent): couldn't replace the original (\(error.localizedDescription)); the result was saved beside it")
            }
        }
        return (finals, changes, failures)
    }

    private static func finish(_ action: WheelAction, finals: [URL], changes: [InPlace.Change], beforeBytes: Int,
                               failures: [String], total: Int) {
        let after = finals.reduce(0) { $0 + size(of: $1) }
        let what = finals.count == 1 ? finals[0].lastPathComponent : "\(finals.count) files"
        var detail = "\(what) · \(sizeChange(beforeBytes, after))"
        let undo: (() -> Void)? = changes.isEmpty ? nil : { undoLast() }
        if !failures.isEmpty {
            detail = "\(failures.count) of \(total) failed. \(failures[0])"
            HUD.shared.partial("\(action.title): \(finals.count) of \(total) done", detail: detail, reveal: finals, undo: undo)
            return
        }
        HUD.shared.success(doneTitle(action), detail: detail, reveal: finals, undo: undo)
    }

    private static func doneTitle(_ action: WheelAction) -> String {
        "Done: \(action.title)"
    }

    private static func size(of url: URL) -> Int {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue { return OutputNamer.fileSize(url) }
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return items.reduce(0) { $0 + OutputNamer.fileSize($1) }
    }

    private static func sizeChange(_ before: Int, _ after: Int) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return "\(f.string(fromByteCount: Int64(before))) → \(f.string(fromByteCount: Int64(after)))"
    }
}
