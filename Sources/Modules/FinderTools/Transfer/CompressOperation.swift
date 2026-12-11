import Darwin
import Foundation

/// Finder's Compress: `ditto -c -k --sequesterRsrc` gives the same zip as
/// Archive Utility (resource forks and extended attributes in __MACOSX).
/// One item becomes "Name.zip"; several become "Archive.zip" holding them all.
/// Progress comes from ditto's verbose log; pausing stops the ditto process.
final class CompressOperation {
    private let sources: [URL]
    private let control: TransferControl
    private let box: SnapshotBox

    init(sources: [URL], control: TransferControl, box: SnapshotBox) {
        self.sources = sources.map(\.standardizedFileURL)
        self.control = control
        self.box = box
    }

    /// Where the zip will land, decided up front so the UI can name it.
    static func outputURL(for sources: [URL]) -> URL {
        let dir = sources[0].deletingLastPathComponent()
        let name = sources.count == 1 ? sources[0].lastPathComponent : "Archive"
        return OutputNamer.unique(in: dir, name: name, ext: "zip")
    }

    func run(output: URL) throws -> URL {
        let fm = FileManager.default
        for s in sources where !fm.fileExists(atPath: s.path) { throw TransferError.missing(s.lastPathComponent) }
        let total = sources.reduce(Int64(0)) { $0 + Self.size(of: $1) }
        box.update {
            $0.totalBytes = total
            $0.phase = .copying
            $0.currentName = output.lastPathComponent
        }

        var input = sources[0]
        var staging: URL?
        if sources.count > 1 {
            // Several items: hard-link them into one folder beside them so the zip is flat.
            let dir = sources[0].deletingLastPathComponent()
                .appendingPathComponent(".toolbelt-partial-zip-\(UUID().uuidString.prefix(8))")
            StagingRegistry.add(dir)
            let folder = dir.appendingPathComponent("Archive")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            staging = dir
            for s in sources {
                let link = folder.appendingPathComponent(s.lastPathComponent)
                do { try fm.linkItem(at: s, to: link) } catch { try fm.copyItem(at: s, to: link) }
            }
            input = folder
        }
        defer { if let staging { try? fm.removeItem(at: staging) } }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        var args = ["-c", "-k", "--sequesterRsrc", "-V"]
        // A lone folder is stored under its own name; a lone file sits at the top of the zip.
        if sources.count == 1, (try? sources[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            args.append("--keepParent")
        }
        process.arguments = args + [input.path, output.path]
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = FileHandle.nullDevice
        try process.run()

        // Pause by stopping the process; cancel by ending it.
        let pid = process.processIdentifier
        let watcher = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        let stopped = LockedFlag()
        watcher.schedule(deadline: .now(), repeating: .milliseconds(200))
        watcher.setEventHandler { [control] in
            if control.isCancelled {
                if stopped.value { kill(pid, SIGCONT); stopped.value = false }
                kill(pid, SIGTERM)
            } else if control.isPaused, !stopped.value {
                kill(pid, SIGSTOP); stopped.value = true
            } else if !control.isPaused, stopped.value {
                kill(pid, SIGCONT); stopped.value = false
            }
        }
        watcher.resume()
        defer { watcher.cancel() }

        // "12345 bytes for ./Folder/file.txt" after each file.
        var done: Int64 = 0
        var pending = Data()
        let handle = pipe.fileHandleForReading
        var lastLine = ""
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            pending.append(chunk)
            while let nl = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[pending.startIndex..<nl], as: UTF8.self)
                pending.removeSubrange(pending.startIndex...nl)
                if let r = line.range(of: " bytes for "), let n = Int64(line[..<r.lowerBound].trimmingCharacters(in: .whitespaces)) {
                    done += n
                    let now = min(done, total)
                    let name = (String(line[r.upperBound...]) as NSString).lastPathComponent
                    box.update {
                        $0.copiedBytes = now
                        $0.currentName = name
                    }
                } else if !line.isEmpty, !line.hasPrefix(">>>"), !line.hasPrefix("copying file") {
                    lastLine = line
                }
            }
        }
        process.waitUntilExit()

        if control.isCancelled {
            try? fm.removeItem(at: output)
            throw CancellationError()
        }
        guard process.terminationStatus == 0 else {
            try? fm.removeItem(at: output)
            throw TransferError.unreadable(output.lastPathComponent, lastLine.isEmpty ? "ditto failed" : lastLine)
        }
        box.update { $0.copiedBytes = total; $0.phase = .finishing }
        return output
    }

    static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey]
        guard let v = try? url.resourceValues(forKeys: keys) else { return 0 }
        if v.isSymbolicLink == true { return 0 }
        guard v.isDirectory == true else { return Int64(v.fileSize ?? 0) }
        var total: Int64 = 0
        let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
        while let item = walker?.nextObject() as? URL {
            total += Int64((try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
