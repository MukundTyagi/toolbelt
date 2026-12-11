import CryptoKit
import Darwin
import Foundation

/// What to do when an item with the same name is already in the destination.
enum ConflictChoice: Sendable {
    case keepBoth, replace, skip
}

struct TransferRequest: Sendable {
    enum Kind: Sendable { case copy, move }

    var kind: Kind
    var sources: [URL]
    /// The folder the items go into.
    var destination: URL
    /// Re-read every copied file and compare checksums with the original.
    var verify: Bool
    /// Decisions for top-level name clashes, by source path. Missing means keep both.
    var conflicts: [String: ConflictChoice] = [:]
}

struct TransferOutcome: Sendable {
    /// The top-level items created in the destination.
    var created: [URL] = []
    var skipped = 0
    /// Things that went wrong without stopping the transfer.
    var warnings: [String] = []
}

enum TransferError: LocalizedError {
    case missing(String)
    case intoItself(String)
    case unreadable(String, String)
    case io(String, Int32)
    case verifyFailed(String)

    var errorDescription: String? {
        switch self {
        case .missing(let name): return "“\(name)” no longer exists."
        case .intoItself(let name): return "Can't put “\(name)” inside itself."
        case .unreadable(let name, let why): return "Couldn't read “\(name)”: \(why)"
        case .io(let name, let code): return "“\(name)”: \(String(cString: strerror(code)))."
        case .verifyFailed(let name): return "“\(name)” didn't match the original after copying twice. The drive may be failing."
        }
    }
}

/// Copies or moves items into a folder the way Finder does, plus:
/// - pause/resume/cancel between 8 MB chunks,
/// - an optional checksum pass over every copied file,
/// - survives a drive being unplugged: it waits for the volume to come back
///   (even under a new name) and carries on from the last flushed chunk.
///
/// Same-volume copies are APFS clones and same-volume moves are renames,
/// both instant. Runs synchronously on the caller's (background) thread.
final class CopyOperation {
    private struct Item {
        enum Kind { case file, directory, symlink }
        var source: URL
        var target: URL
        let kind: Kind
        let size: Int64
    }

    private struct Root {
        var source: URL
        var target: URL
        var replaceExisting: Bool
        var sameVolume: Bool
        var items: [Item]
        var bytes: Int64
        var sourceVolume: VolumeRef?
    }

    /// A mounted volume, remembered so a re-plugged drive can be found again.
    struct VolumeRef: Equatable {
        var root: URL
        let uuid: String?
        let name: String
        let isRoot: Bool

        init?(for url: URL) {
            guard let v = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey, .volumeLocalizedNameKey, .volumeIsRootFileSystemKey]),
                  let root = v.volume else { return nil }
            self.root = root
            uuid = v.volumeUUIDString
            name = v.volumeLocalizedName ?? root.lastPathComponent
            isRoot = v.volumeIsRootFileSystem ?? false
        }

        var isMounted: Bool { isRoot || FileManager.default.fileExists(atPath: root.path) }
    }

    static let chunkSize = 8 << 20
    /// Data is flushed to the drive this often; a resume restarts from the last flush.
    static let flushEvery: Int64 = 64 << 20

    private var request: TransferRequest
    private let control: TransferControl
    private let box: SnapshotBox
    private let opID = String(UUID().uuidString.prefix(8))
    private var partialCounter = 0
    private var currentPartial: URL?
    private var destinationVolume: VolumeRef?
    /// Bytes of files already finished (copied, and verified when asked).
    private var doneBytes: Int64 = 0
    private var verifiedBytes: Int64 = 0
    private var filesDone = 0
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: CopyOperation.chunkSize, alignment: 4096)

    init(request: TransferRequest, control: TransferControl, box: SnapshotBox) {
        self.request = request
        self.control = control
        self.box = box
    }

    deinit { buffer.deallocate() }

    func run() throws -> TransferOutcome {
        var outcome = TransferOutcome()
        do {
            var roots = try plan(&outcome)
            let total = roots.reduce(Int64(0)) { $0 + $1.bytes }
            let files = roots.reduce(0) { $0 + $1.items.filter { $0.kind == .file }.count }
            box.update {
                $0.totalBytes = total
                $0.fileCount = files
                $0.verifying = request.verify
                $0.phase = .copying
            }
            for i in roots.indices {
                try control.checkpoint()
                try transfer(&roots, at: i, outcome: &outcome)
            }
            box.update { $0.phase = .finishing }
            return outcome
        } catch {
            if let partial = currentPartial { try? FileManager.default.removeItem(at: partial) }
            throw error
        }
    }

    // MARK: - Planning

    private func plan(_ outcome: inout TransferOutcome) throws -> [Root] {
        let fm = FileManager.default
        let dest = request.destination.standardizedFileURL
        destinationVolume = VolumeRef(for: dest)
        let destID = try? dest.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        var roots: [Root] = []
        for raw in request.sources {
            try control.checkpoint()
            let source = raw.standardizedFileURL
            let name = source.lastPathComponent
            var st = stat()
            guard lstat(source.path, &st) == 0 else { throw TransferError.missing(name) }
            let isDir = (st.st_mode & S_IFMT) == S_IFDIR
            if isDir, dest.path == source.path || dest.path.hasPrefix(source.path + "/") {
                throw TransferError.intoItself(name)
            }
            // Moving an item into the folder it's already in does nothing.
            if request.kind == .move, source.deletingLastPathComponent().path == dest.path { continue }

            var target = dest.appendingPathComponent(name)
            var replace = false
            if fm.fileExists(atPath: target.path) || (try? fm.destinationOfSymbolicLink(atPath: target.path)) != nil {
                switch request.conflicts[source.path] ?? .keepBoth {
                case .keepBoth: target = Self.copyName(for: source, in: dest)
                case .replace: replace = true
                case .skip:
                    outcome.skipped += 1
                    continue
                }
            }
            let srcID = try? source.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
            let sameVolume = srcID != nil && srcID == destID
            var root = Root(source: source, target: target, replaceExisting: replace, sameVolume: sameVolume,
                            items: [], bytes: 0, sourceVolume: VolumeRef(for: source))
            // A same-volume move is a rename: nothing to walk.
            if !(request.kind == .move && sameVolume) {
                root.items = try enumerate(source, into: target)
                root.bytes = root.items.reduce(0) { $0 + $1.size }
            }
            roots.append(root)
        }
        return roots
    }

    /// Finder's naming for a copy beside an existing item: "Photo copy.jpg",
    /// "Photo copy 2.jpg", or "Photo 2.jpg" when copying into another folder.
    static func copyName(for source: URL, in dest: URL) -> URL {
        let name = source.lastPathComponent
        guard source.deletingLastPathComponent().standardizedFileURL.path == dest.standardizedFileURL.path else {
            return OutputNamer.uniqueItem(in: dest, named: name)
        }
        let ns = name as NSString
        // Folders and packages keep any dots in their name; files split off the extension.
        let isDir = (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let ext = isDir ? "" : ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        func make(_ suffix: String) -> URL {
            dest.appendingPathComponent(ext.isEmpty ? "\(stem) \(suffix)" : "\(stem) \(suffix).\(ext)")
        }
        var candidate = make("copy")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = make("copy \(n)")
            n += 1
        }
        return candidate
    }

    private func enumerate(_ root: URL, into target: URL) throws -> [Item] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        let v = try root.resourceValues(forKeys: Set(keys))
        if v.isSymbolicLink == true { return [Item(source: root, target: target, kind: .symlink, size: 0)] }
        if v.isDirectory != true { return [Item(source: root, target: target, kind: .file, size: Int64(v.fileSize ?? 0))] }

        var items = [Item(source: root, target: target, kind: .directory, size: 0)]
        var failure: (URL, Error)?
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [],
                                                          errorHandler: { url, error in failure = (url, error); return false })
        else { throw TransferError.unreadable(root.lastPathComponent, "the folder can't be opened") }
        for case let url as URL in walker {
            if items.count % 2000 == 0 { try control.checkpoint() }
            // The walker may report /private/var for /var and the like, so build the
            // relative path from its depth rather than by trimming the root's path.
            let rel = url.pathComponents.suffix(walker.level)
            let src = rel.reduce(root) { $0.appendingPathComponent($1) }
            let dst = rel.reduce(target) { $0.appendingPathComponent($1) }
            let r = try url.resourceValues(forKeys: Set(keys))
            if r.isSymbolicLink == true {
                items.append(Item(source: src, target: dst, kind: .symlink, size: 0))
            } else if r.isDirectory == true {
                items.append(Item(source: src, target: dst, kind: .directory, size: 0))
            } else {
                items.append(Item(source: src, target: dst, kind: .file, size: Int64(r.fileSize ?? 0)))
            }
        }
        if let (url, error) = failure {
            throw TransferError.unreadable(url.lastPathComponent, (error as NSError).localizedFailureReason ?? error.localizedDescription)
        }
        return items
    }

    // MARK: - Transfer

    private func transfer(_ roots: inout [Root], at index: Int, outcome: inout TransferOutcome) throws {
        let fm = FileManager.default
        let root = roots[index]
        box.update { $0.currentName = root.source.lastPathComponent }

        if root.replaceExisting, fm.fileExists(atPath: root.target.path) || (try? fm.destinationOfSymbolicLink(atPath: root.target.path)) != nil {
            do { try fm.trashItem(at: root.target, resultingItemURL: nil) } catch { try fm.removeItem(at: root.target) }
        }

        if request.kind == .move && root.sameVolume {
            try fm.moveItem(at: root.source, to: root.target)
            outcome.created.append(root.target)
            return
        }

        if request.kind == .copy && root.sameVolume {
            if clonefile(root.source.path, root.target.path, UInt32(CLONE_NOFOLLOW)) == 0 {
                finish(bytes: root.bytes, files: root.items.filter { $0.kind == .file }.count, verified: true)
                outcome.created.append(root.target)
                return
            }
            // Not APFS (or a cross-device clone): leave nothing half-made and copy normally.
            if fm.fileExists(atPath: root.target.path) { try? fm.removeItem(at: root.target) }
        }

        var i = 0
        while i < roots[index].items.count {
            try control.checkpoint()
            try copyWithRetry(&roots, root: index, item: i)
            i += 1
        }
        // Folder dates and permissions last, deepest first, so adding children didn't change them
        // and a read-only folder didn't block its own contents.
        for item in roots[index].items.reversed() where item.kind == .directory {
            applyMetadata(from: item.source, to: item.target)
        }
        outcome.created.append(roots[index].target)

        if request.kind == .move {
            do { try fm.removeItem(at: roots[index].source) } catch {
                outcome.warnings.append("Copied “\(root.source.lastPathComponent)” but couldn't remove the original: \(error.localizedDescription)")
            }
        }
    }

    private func finish(bytes: Int64, files: Int, verified: Bool) {
        doneBytes += bytes
        if verified { verifiedBytes += bytes }
        filesDone += files
        let (d, v, f) = (doneBytes, verifiedBytes, filesDone)
        box.update {
            $0.copiedBytes = d
            $0.verifiedBytes = v
            $0.fileIndex = f
        }
    }

    /// Copies one item, waiting out an unplugged drive and retrying a failed checksum once.
    private func copyWithRetry(_ roots: inout [Root], root r: Int, item i: Int) throws {
        var resumeAt: Int64 = 0
        var verifyFailures = 0
        while true {
            let item = roots[r].items[i]
            do {
                switch item.kind {
                case .directory:
                    if mkdir(item.target.path, 0o755) != 0, errno != EEXIST { throw IOFailure(code: errno, durable: 0) }
                case .symlink:
                    let dest = try FileManager.default.destinationOfSymbolicLink(atPath: item.source.path)
                    if symlink(dest, item.target.path) != 0, errno != EEXIST { throw IOFailure(code: errno, durable: 0) }
                    applyMetadata(from: item.source, to: item.target, noFollow: true)
                case .file:
                    try copyFile(item, from: resumeAt)
                    finish(bytes: item.size, files: 1, verified: request.verify)
                }
                return
            } catch let failure as IOFailure {
                guard try waitIfVolumeGone(&roots, root: r) else {
                    throw TransferError.io(item.source.lastPathComponent, failure.code)
                }
                resumeAt = failure.durable
            } catch is VerifyMismatch {
                verifyFailures += 1
                if verifyFailures >= 2 { throw TransferError.verifyFailed(item.source.lastPathComponent) }
                resumeAt = 0
            }
        }
    }

    private struct IOFailure: Error {
        let code: Int32
        /// Bytes of the current file known to be safely on the destination.
        let durable: Int64
    }

    private struct VerifyMismatch: Error {}

    private func partialURL(for item: Item) -> URL {
        item.target.deletingLastPathComponent().appendingPathComponent(".toolbelt-partial-\(opID)-\(partialCounter)")
    }

    private func copyFile(_ item: Item, from resumeAt: Int64) throws {
        let partial = partialURL(for: item)
        if currentPartial != partial {
            currentPartial = partial
            StagingRegistry.add(partial)
        }
        var offset = resumeAt

        let src = Darwin.open(item.source.path, O_RDONLY)
        guard src >= 0 else { throw IOFailure(code: errno, durable: offset) }
        defer { close(src) }
        _ = fcntl(src, F_NOCACHE, 1)

        var dst = offset > 0 ? Darwin.open(partial.path, O_WRONLY) : -1
        if dst < 0 {
            // Fresh start (or the half-made file vanished with the drive).
            offset = 0
            dst = Darwin.open(partial.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        }
        guard dst >= 0 else { throw IOFailure(code: errno, durable: 0) }
        defer { close(dst) }
        _ = fcntl(dst, F_NOCACHE, 1)

        var hasher = SHA256()
        if offset > 0 {
            // Drop whatever was written after the last flush, then line both files up.
            guard ftruncate(dst, off_t(offset)) == 0, lseek(dst, off_t(offset), SEEK_SET) >= 0 else {
                throw IOFailure(code: errno, durable: 0)
            }
            if request.verify { try hashPrefix(src, length: offset, into: &hasher) }
            guard lseek(src, off_t(offset), SEEK_SET) >= 0 else { throw IOFailure(code: errno, durable: 0) }
        }

        var written = offset
        var durable = offset
        let base = doneBytes
        box.update { $0.copiedBytes = base + written }
        while true {
            try control.checkpoint()
            let n = read(src, buffer, Self.chunkSize)
            if n < 0 {
                if errno == EINTR { continue }
                throw IOFailure(code: errno, durable: durable)
            }
            if n == 0 { break }
            var sent = 0
            while sent < n {
                let w = write(dst, buffer + sent, n - sent)
                if w < 0 {
                    if errno == EINTR { continue }
                    throw IOFailure(code: errno, durable: durable)
                }
                sent += w
            }
            if request.verify { hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n)) }
            written += Int64(n)
            if written - durable >= Self.flushEvery {
                guard fsync(dst) == 0 else { throw IOFailure(code: errno, durable: durable) }
                durable = written
            }
            let now = written
            box.update { $0.copiedBytes = base + now }
        }
        guard fsync(dst) == 0 else { throw IOFailure(code: errno, durable: durable) }
        durable = written

        if request.verify {
            let expected = hasher.finalize()
            let actual = try hashFile(partial, durable: durable)
            if expected != actual {
                try? FileManager.default.removeItem(at: partial)
                throw VerifyMismatch()
            }
        }

        // Into place under its real name, then the original's dates, permissions, tags and extended attributes.
        var final = item.target
        if FileManager.default.fileExists(atPath: final.path) {
            final = OutputNamer.uniqueItem(in: final.deletingLastPathComponent(), named: final.lastPathComponent)
        }
        guard rename(partial.path, final.path) == 0 else { throw IOFailure(code: errno, durable: durable) }
        currentPartial = nil
        partialCounter += 1
        applyMetadata(from: item.source, to: final)
    }

    private func hashPrefix(_ fd: Int32, length: Int64, into hasher: inout SHA256) throws {
        guard lseek(fd, 0, SEEK_SET) >= 0 else { throw IOFailure(code: errno, durable: 0) }
        var left = length
        while left > 0 {
            try control.checkpoint()
            let n = read(fd, buffer, Int(min(Int64(Self.chunkSize), left)))
            if n < 0 { if errno == EINTR { continue }; throw IOFailure(code: errno, durable: length) }
            if n == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
            left -= Int64(n)
        }
    }

    /// Reads the copy back from the drive (bypassing the cache) and hashes it.
    private func hashFile(_ url: URL, durable: Int64) throws -> SHA256.Digest {
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else { throw IOFailure(code: errno, durable: durable) }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        var hasher = SHA256()
        var checked: Int64 = 0
        let base = verifiedBytes
        box.update { $0.phase = .verifying }
        defer { box.update { $0.phase = .copying } }
        while true {
            try control.checkpoint()
            let n = read(fd, buffer, Self.chunkSize)
            if n < 0 { if errno == EINTR { continue }; throw IOFailure(code: errno, durable: durable) }
            if n == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
            checked += Int64(n)
            let now = checked
            box.update { $0.verifiedBytes = base + now }
        }
        return hasher.finalize()
    }

    private func applyMetadata(from source: URL, to target: URL, noFollow: Bool = false) {
        // COPYFILE_METADATA = ACL | STAT | XATTR; NOFOLLOW = NOFOLLOW_SRC | NOFOLLOW_DST.
        var flags: copyfile_flags_t = 1 | 2 | 4
        if noFollow { flags |= (1 << 18) | (1 << 19) }
        _ = copyfile(source.path, target.path, nil, flags)
        if !noFollow, let created = try? source.resourceValues(forKeys: [.creationDateKey]).creationDate {
            var values = URLResourceValues()
            values.creationDate = created
            var t = target
            try? t.setResourceValues(values)
        }
    }

    // MARK: - Unplugged drives

    /// After an I/O error: if a drive this transfer uses has gone, waits for it
    /// to come back (re-pointing paths if it remounts under a new name) and
    /// returns true. Returns false when the error is a real one.
    private func waitIfVolumeGone(_ roots: inout [Root], root r: Int) throws -> Bool {
        let volumes = [roots[r].sourceVolume, destinationVolume].compactMap { $0 }
        // A yanked drive can take a moment to disappear from /Volumes.
        var missing = volumes.filter { !$0.isMounted }
        if missing.isEmpty {
            try control.sleep(2)
            missing = volumes.filter { !$0.isMounted }
        }
        guard let gone = missing.first else { return false }
        Log.action.notice("transfer waiting for volume \(gone.name, privacy: .public)")
        box.update { $0.phase = .waitingForVolume(gone.name) }
        while true {
            try control.sleep(1)
            var allBack = true
            for volume in missing {
                if volume.isMounted { continue }
                if let moved = remounted(volume) {
                    rebase(&roots, from: volume.root, to: moved)
                    continue
                }
                allBack = false
            }
            if allBack { break }
        }
        // Let the drive settle before writing again.
        try control.sleep(1)
        box.update { $0.phase = .copying }
        return true
    }

    /// Where a volume is mounted now, if it came back at a different path.
    private func remounted(_ volume: VolumeRef) -> URL? {
        guard let uuid = volume.uuid else { return nil }
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey], options: []) ?? []
        return mounted.first { (try? $0.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) == uuid }
    }

    private func rebase(_ roots: inout [Root], from old: URL, to new: URL) {
        let oldPath = old.path.hasSuffix("/") ? String(old.path.dropLast()) : old.path
        let newPath = new.path.hasSuffix("/") ? String(new.path.dropLast()) : new.path
        func move(_ url: URL) -> URL {
            guard url.path == oldPath || url.path.hasPrefix(oldPath + "/") else { return url }
            return URL(fileURLWithPath: newPath + url.path.dropFirst(oldPath.count))
        }
        request.destination = move(request.destination)
        if destinationVolume?.root.path == old.path { destinationVolume?.root = new }
        for r in roots.indices {
            roots[r].source = move(roots[r].source)
            roots[r].target = move(roots[r].target)
            if roots[r].sourceVolume?.root.path == old.path { roots[r].sourceVolume?.root = new }
            for i in roots[r].items.indices {
                roots[r].items[i].source = move(roots[r].items[i].source)
                roots[r].items[i].target = move(roots[r].items[i].target)
            }
        }
        if let partial = currentPartial { currentPartial = move(partial) }
        Log.action.notice("volume came back at \(newPath, privacy: .public)")
    }
}
