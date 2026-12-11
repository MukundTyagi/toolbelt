import AppKit
import CryptoKit
import UniformTypeIdentifiers

enum MiscEngine {
    @MainActor
    static func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    static func base64DataURI(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        guard data.count <= 20_000_000 else { throw ActionError.unsupported("That file is too big to copy as Base64 (over 20 MB).") }
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }

    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Zips with ditto, the same as Finder's Compress.
    static func zip(_ urls: [URL]) async throws -> URL {
        let dir = urls[0].deletingLastPathComponent()
        let ditto = URL(fileURLWithPath: "/usr/bin/ditto")
        if urls.count == 1 {
            let out = OutputNamer.unique(in: dir, name: urls[0].lastPathComponent, ext: "zip")
            let isDir = (try? urls[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            // --keepParent on a file would store it under its folder's name, unlike Finder.
            try await ProcessRunner.runChecked(ditto, ["-c", "-k", "--sequesterRsrc"] + (isDir ? ["--keepParent"] : []) + [urls[0].path, out.path])
            return out
        }
        // Several files: stage hard links in a temp folder so the archive is flat.
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("toolbelt-zip-\(UUID().uuidString)/Archive")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging.deletingLastPathComponent()) }
        for url in urls {
            let dest = staging.appendingPathComponent(url.lastPathComponent)
            do { try FileManager.default.linkItem(at: url, to: dest) } catch { try FileManager.default.copyItem(at: url, to: dest) }
        }
        let out = OutputNamer.unique(in: dir, name: "Archive", ext: "zip")
        try await ProcessRunner.runChecked(ditto, ["-c", "-k", "--sequesterRsrc", staging.path, out.path])
        return out
    }

    @MainActor
    static func airDrop(_ urls: [URL]) {
        NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls)
    }
}
