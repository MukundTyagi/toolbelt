import Foundation

/// Picks where results go: next to the source, never overwriting anything.
enum OutputNamer {
    /// `photo.jpg` → `photo.png` when the format changes and the name is free,
    /// otherwise `photo (suffix).png`, `photo (suffix 2).png`, …
    static func url(for source: URL, suffix: String, ext: String? = nil, preferPlainName: Bool = false) -> URL {
        let dir = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent
        let ext = (ext ?? source.pathExtension)

        func make(_ name: String) -> URL {
            ext.isEmpty ? dir.appendingPathComponent(name) : dir.appendingPathComponent(name).appendingPathExtension(ext)
        }

        if preferPlainName {
            let plain = make(base)
            if plain.standardizedFileURL != source.standardizedFileURL, !exists(plain) { return plain }
        }
        var candidate = make("\(base) (\(suffix))")
        var n = 2
        while exists(candidate) {
            candidate = make("\(base) (\(suffix) \(n))")
            n += 1
        }
        return candidate
    }

    /// A new folder next to `source`, e.g. `report pages/`.
    static func folder(for source: URL, suffix: String) throws -> URL {
        let dir = source.deletingLastPathComponent()
        let base = source.deletingPathExtension().lastPathComponent
        var candidate = dir.appendingPathComponent("\(base) \(suffix)", isDirectory: true)
        var n = 2
        while exists(candidate) {
            candidate = dir.appendingPathComponent("\(base) \(suffix) \(n)", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: true)
        return candidate
    }

    /// A file in `dir` named `name.ext`, numbered if taken.
    static func unique(in dir: URL, name: String, ext: String) -> URL {
        var candidate = dir.appendingPathComponent(name).appendingPathExtension(ext)
        var n = 2
        while exists(candidate) {
            candidate = dir.appendingPathComponent("\(name) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return candidate
    }

    /// `dir/name`, or `name 2`, `name 3`… (before the extension) if taken.
    static func uniqueItem(in dir: URL, named name: String) -> URL {
        let first = dir.appendingPathComponent(name)
        guard exists(first) else { return first }
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        var n = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            if !exists(candidate) { return candidate }
            n += 1
        }
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
}
