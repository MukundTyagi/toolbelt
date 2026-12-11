import AppKit

/// Unpacks archives with tools that ship with macOS: ditto for zip (same as
/// Archive Utility, keeps resource forks and odd filenames), bsdtar (libarchive)
/// for tar/7z/rar/xar/cpio and password-protected zips, gzip/bzip2/xz for
/// single compressed files.
enum ArchiveEngine {
    enum Failure: LocalizedError {
        case needsPassword
        case wrongPassword
        case empty

        var errorDescription: String? {
            switch self {
            case .needsPassword: return "This archive is password protected."
            case .wrongPassword: return "Wrong password."
            case .empty: return "The archive is empty."
            }
        }
    }

    static let extensions: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz", "lzma", "7z", "rar", "cpio", "xar", "cbz", "cbr",
    ]

    static func isArchive(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    private static let tar = URL(fileURLWithPath: "/usr/bin/tar")
    private static let ditto = URL(fileURLWithPath: "/usr/bin/ditto")

    /// The name the archive's contents should get: `site.tar.gz` → `site`.
    static func baseName(_ url: URL) -> String {
        var name = url.deletingPathExtension().lastPathComponent
        if name.lowercased().hasSuffix(".tar") { name = String(name.dropLast(4)) }
        return name.isEmpty ? "Archive" : name
    }

    private static func isZip(_ url: URL) -> Bool { ["zip", "cbz"].contains(url.pathExtension.lowercased()) }

    /// A lone compressed file (`notes.txt.gz`), not a compressed tar.
    private static func singleFileDecompressor(_ url: URL) -> URL? {
        let ext = url.pathExtension.lowercased()
        let inner = url.deletingPathExtension().pathExtension.lowercased()
        guard inner != "tar" else { return nil }
        switch ext {
        case "gz": return URL(fileURLWithPath: "/usr/bin/gzip")
        case "bz2": return URL(fileURLWithPath: "/usr/bin/bzip2")
        case "xz", "lzma":
            return ["/opt/homebrew/bin/xz", "/usr/local/bin/xz", "/usr/bin/xz"]
                .map(URL.init(fileURLWithPath:))
                .first { FileManager.default.isExecutableFile(atPath: $0.path) }
        default: return nil
        }
    }

    /// Whether any entry in a zip is encrypted (zipinfo shows its type letter in capitals).
    static func isEncryptedZip(_ url: URL) async -> Bool {
        guard let result = try? await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/zipinfo"), [url.path]) else { return false }
        for line in result.stdout.split(separator: "\n") {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 9, fields[0].count == 10, let flag = fields[4].first else { continue }
            if flag == "T" || flag == "B" { return true }
        }
        return false
    }

    /// Extracts `archive` next to itself (or into `destination`) the way
    /// Archive Utility does: a single top-level item lands as-is, several are
    /// put in a folder named after the archive. Never overwrites anything.
    static func extract(_ archive: URL, into destination: URL? = nil, password: String? = nil) async throws -> URL {
        let fm = FileManager.default
        let parent = destination ?? archive.deletingLastPathComponent()
        // Unpack into a hidden folder beside the result so the final move is a rename.
        let staging = parent.appendingPathComponent(".toolbelt-unzip-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        StagingRegistry.add(staging)
        defer { try? fm.removeItem(at: staging) }

        if let tool = singleFileDecompressor(archive) {
            let out = staging.appendingPathComponent(archive.deletingPathExtension().lastPathComponent)
            try await ProcessRunner.runChecked(URL(fileURLWithPath: "/bin/sh"),
                                               ["-c", "exec \"$0\" -dc -- \"$1\" > \"$2\"", tool.path, archive.path, out.path])
        } else if isZip(archive), password == nil {
            if await isEncryptedZip(archive) { throw Failure.needsPassword }
            do {
                try await ProcessRunner.runChecked(ditto, ["-x", "-k", archive.path, staging.path])
            } catch {
                // ditto chokes on a few zips libarchive reads fine (some zip64, odd headers).
                try? fm.removeItem(at: staging)
                try fm.createDirectory(at: staging, withIntermediateDirectories: true)
                try await ProcessRunner.runChecked(tar, ["-x", "-f", archive.path, "-C", staging.path])
            }
        } else {
            var args = ["-x", "-f", archive.path, "-C", staging.path]
            if let password { args.insert(contentsOf: ["--passphrase", password], at: 1) }
            let result = try await ProcessRunner.run(tar, args)
            if !result.succeeded {
                if result.stderr.localizedCaseInsensitiveContains("Incorrect passphrase") { throw Failure.wrongPassword }
                if result.stderr.localizedCaseInsensitiveContains("passphrase") { throw Failure.needsPassword }
                throw ProcessError.failed(tool: "tar", exitCode: result.exitCode, stderr: result.stderr)
            }
        }

        // Archive Utility leftovers nobody wants.
        for junk in ["__MACOSX", ".DS_Store"] { try? fm.removeItem(at: staging.appendingPathComponent(junk)) }
        let items = try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
        guard !items.isEmpty else { throw Failure.empty }

        if items.count == 1 {
            let dest = OutputNamer.uniqueItem(in: parent, named: items[0].lastPathComponent)
            try fm.moveItem(at: items[0], to: dest)
            return dest
        }
        let folder = OutputNamer.uniqueItem(in: parent, named: baseName(archive))
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        for item in items {
            try fm.moveItem(at: item, to: folder.appendingPathComponent(item.lastPathComponent))
        }
        return folder
    }

    /// The archive's file list, one path per line.
    static func list(_ archive: URL) async throws -> String {
        if singleFileDecompressor(archive) != nil {
            return archive.deletingPathExtension().lastPathComponent
        }
        let result = try await ProcessRunner.runChecked(tar, ["-t", "-f", archive.path])
        return result.stdout
            .split(separator: "\n")
            .filter { !$0.hasPrefix("__MACOSX") && !$0.hasSuffix(".DS_Store") }
            .joined(separator: "\n")
    }

    /// Asks for a zip's password. Returns nil if the user cancels.
    @MainActor
    static func askPassword(for archive: URL, retry: Bool) -> String? {
        let alert = NSAlert()
        alert.messageText = retry ? "Wrong password, try again" : "“\(archive.lastPathComponent)” is password protected"
        alert.informativeText = "Enter the password to unzip it."
        alert.addButton(withTitle: "Unzip")
        alert.addButton(withTitle: "Cancel")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    /// `extract`, asking for a password when the archive needs one.
    static func extractAsking(_ archive: URL, into destination: URL? = nil) async throws -> URL {
        do {
            return try await extract(archive, into: destination)
        } catch Failure.needsPassword {
            var retry = false
            while true {
                guard let password = await askPassword(for: archive, retry: retry) else { throw CancellationError() }
                do {
                    return try await extract(archive, into: destination, password: password)
                } catch Failure.wrongPassword {
                    retry = true
                }
            }
        }
    }
}

/// Remembers the hidden unzip folders, so any left behind by a crash or quit
/// mid-extract are removed at the next launch.
enum StagingRegistry {
    private static let lock = NSLock()
    private static var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Toolbelt/unzip-staging.txt")
    }

    static func add(_ dir: URL) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let line = dir.path + "\n"
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    /// Deletes leftovers (unzip staging folders, half-copied transfer files).
    /// Only items with Toolbelt's own staging names are touched.
    static func sweep() {
        lock.lock(); defer { lock.unlock() }
        let lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n")
        for line in lines {
            let dir = URL(fileURLWithPath: String(line))
            let name = dir.lastPathComponent
            if name.hasPrefix(".toolbelt-unzip-") || name.hasPrefix(".toolbelt-partial-"),
               FileManager.default.fileExists(atPath: dir.path) {
                try? FileManager.default.removeItem(at: dir)
            }
        }
        try? FileManager.default.removeItem(at: file)
    }
}
