import Foundation
import UniformTypeIdentifiers

/// Puts an action's result into the original file ("edit in place"), keeping
/// a private backup so the toast can offer Undo.
///
/// Backups are kept on the same disk as the file (so they're instant APFS
/// clones and never fill the startup disk with copies of external files):
/// ~/Library/Caches/Toolbelt/Undo for the startup disk, the volume's own
/// temporary-items folder otherwise. They're cleared after a day.
enum InPlace {
    /// One file's change, enough to reverse it.
    struct Change: Sendable {
        /// Where the original lived (and, after an in-place edit, still lives).
        let original: URL
        /// The original's bytes as they were before the edit.
        let backup: URL
        /// A file that was created alongside and should go away on Undo
        /// (e.g. `photo.jpg` when shrinking `photo.png` changed the format).
        let created: URL?
    }

    static var undoRoot: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("Toolbelt/Undo", isDirectory: true)
    }

    /// Whether two files are the same format (jpg and jpeg count as one).
    static func sameFormat(_ a: URL, _ b: URL) -> Bool {
        let ea = a.pathExtension.lowercased(), eb = b.pathExtension.lowercased()
        if ea == eb { return true }
        guard let ta = UTType(filenameExtension: ea), let tb = UTType(filenameExtension: eb) else { return false }
        return ta == tb
    }

    /// Makes `output` become the original file.
    /// - Same format: the original file's contents are swapped for the output's;
    ///   it keeps its name, place, Finder tags and creation date.
    /// - Different format (a shrink that had to switch PNG → JPEG, a .mov
    ///   downscaled to .mp4): the result takes the original's name with its own
    ///   extension, and the original is put aside for Undo.
    /// Returns the final URL and how to undo it.
    static func apply(original: URL, output: URL) throws -> (URL, Change) {
        let fm = FileManager.default
        let backup = try backupSlot(for: original)
        if sameFormat(original, output) {
            // copyItem clones on APFS, so this is cheap even for big videos.
            try fm.copyItem(at: original, to: backup)
            let final = try fm.replaceItemAt(original, withItemAt: output) ?? original
            return (final, Change(original: original, backup: backup, created: nil))
        }
        let plain = original.deletingPathExtension().appendingPathExtension(output.pathExtension)
        try fm.moveItem(at: original, to: backup)
        var final = output
        if !fm.fileExists(atPath: plain.path) {
            try fm.moveItem(at: output, to: plain)
            final = plain
        }
        return (final, Change(original: original, backup: backup, created: final))
    }

    /// Moves the original aside (after a conversion, when the user asked for
    /// originals to go). Kept in the Undo folder rather than the Trash so Undo
    /// works the same way.
    static func setAside(_ original: URL) throws -> Change {
        let backup = try backupSlot(for: original)
        try FileManager.default.moveItem(at: original, to: backup)
        return Change(original: original, backup: backup, created: nil)
    }

    /// Reverses changes, newest first.
    static func undo(_ changes: [Change]) throws {
        let fm = FileManager.default
        for change in changes.reversed() {
            if let created = change.created, created.standardizedFileURL != change.original.standardizedFileURL,
               fm.fileExists(atPath: created.path) {
                try fm.trashItem(at: created, resultingItemURL: nil)
            }
            if fm.fileExists(atPath: change.original.path) {
                _ = try fm.replaceItemAt(change.original, withItemAt: change.backup)
            } else {
                try fm.moveItem(at: change.backup, to: change.original)
            }
            try? fm.removeItem(at: change.backup.deletingLastPathComponent())
        }
    }

    /// Deletes backups older than `age` seconds, here and on other volumes.
    static func purge(olderThan age: TimeInterval = 24 * 3600) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-age)
        let items = (try? fm.contentsOfDirectory(at: undoRoot, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for item in items where item.lastPathComponent != registryName {
            let created = (try? item.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if created < cutoff { try? fm.removeItem(at: item) }
        }
        registryLock.lock()
        defer { registryLock.unlock() }
        var keep: [String] = []
        for line in readRegistry() {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, let stamp = TimeInterval(parts[0]) else { continue }
            let dir = URL(fileURLWithPath: parts[1])
            guard fm.fileExists(atPath: dir.path) else { continue }
            if Date(timeIntervalSince1970: stamp) < cutoff {
                try? fm.removeItem(at: dir)
            } else {
                keep.append(line)
            }
        }
        writeRegistry(keep)
    }

    private static func backupSlot(for original: URL) throws -> URL {
        let fm = FileManager.default
        if !sameVolume(original, undoRoot.deletingLastPathComponent()),
           let dir = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: original, create: true) {
            register(dir)
            return dir.appendingPathComponent(original.lastPathComponent)
        }
        let dir = undoRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(original.lastPathComponent)
    }

    private static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        func volume(_ url: URL) -> NSObject? {
            var dir = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
            // Walk up to something that exists (the Undo folder may not yet).
            while !FileManager.default.fileExists(atPath: dir.path), dir.path != "/" { dir = dir.deletingLastPathComponent() }
            return (try? dir.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier) as? NSObject
        }
        guard let va = volume(a), let vb = volume(b) else { return true }
        return va.isEqual(vb)
    }

    // Backups on other volumes are listed here so `purge` can find them.
    private static let registryName = "other-volumes.txt"
    private static let registryLock = NSLock()
    private static var registryURL: URL { undoRoot.appendingPathComponent(registryName) }

    private static func register(_ dir: URL) {
        registryLock.lock()
        defer { registryLock.unlock() }
        writeRegistry(readRegistry() + ["\(Date().timeIntervalSince1970)\t\(dir.path)"])
    }

    private static func readRegistry() -> [String] {
        ((try? String(contentsOf: registryURL, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private static func writeRegistry(_ lines: [String]) {
        try? FileManager.default.createDirectory(at: undoRoot, withIntermediateDirectories: true)
        try? lines.joined(separator: "\n").write(to: registryURL, atomically: true, encoding: .utf8)
    }
}
