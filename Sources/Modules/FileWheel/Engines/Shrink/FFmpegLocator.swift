// Adapted from Compressaton, a target-size compressor by the same author.
import Foundation

enum FFmpegTool: String, Sendable {
    case ffmpeg
    case ffprobe
}

enum FFmpegLocatorError: LocalizedError {
    case notFound(FFmpegTool, searched: [String])

    var errorDescription: String? {
        switch self {
        case let .notFound(tool, searched):
            return """
            Couldn't find \(tool.rawValue). Looked in:
            \(searched.map { "  • \($0)" }.joined(separator: "\n"))

            If you're running from source, fetch the binaries first:
              Scripts/fetch-ffmpeg.sh
            """
        }
    }
}

/// Finds the ffmpeg/ffprobe binaries.
///
/// In a shipped build these live in `Compressaton.app/Contents/Helpers`. When
/// running from source (`swift run`) the executable sits deep inside `.build`,
/// so we walk up looking for the repo's `Vendor` directory. A system install is
/// the last resort — it works, but it's whatever version the user happens to
/// have, so we prefer our own known-good build.
enum FFmpegLocator {
    private static let cache = Cache()

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var resolved: [FFmpegTool: URL] = [:]

        func get(_ tool: FFmpegTool) -> URL? {
            lock.lock(); defer { lock.unlock() }
            return resolved[tool]
        }

        func set(_ tool: FFmpegTool, _ url: URL) {
            lock.lock(); defer { lock.unlock() }
            resolved[tool] = url
        }
    }

    static func url(for tool: FFmpegTool) throws -> URL {
        if let cached = cache.get(tool) { return cached }

        var searched: [String] = []
        for candidate in candidates(for: tool) {
            searched.append(candidate.path)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                cache.set(tool, candidate)
                return candidate
            }
        }
        throw FFmpegLocatorError.notFound(tool, searched: searched)
    }

    /// True when both tools resolve — used to show a clear error at launch
    /// rather than on the user's first drop.
    static func verifyAvailable() -> Result<Void, Error> {
        do {
            _ = try url(for: .ffmpeg)
            _ = try url(for: .ffprobe)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private static func candidates(for tool: FFmpegTool) -> [URL] {
        var result: [URL] = []
        let name = tool.rawValue

        // 1. Shipped location inside the .app bundle.
        result.append(
            Bundle.main.bundleURL
                .appendingPathComponent("Contents/Helpers", isDirectory: true)
                .appendingPathComponent(name)
        )
        if let aux = Bundle.main.url(forAuxiliaryExecutable: name) {
            result.append(aux)
        }

        // 2. Running from source: find the repo root by walking up from the
        //    executable, then look under Vendor/ffmpeg/<arch>/.
        let arch: String
        #if arch(arm64)
        arch = "arm64"
        #else
        arch = "x86_64"
        #endif

        var dir = URL(fileURLWithPath: CommandLine.arguments.first ?? "")
            .resolvingSymlinksInPath()
            .deletingLastPathComponent()
        for _ in 0..<8 {
            result.append(
                dir.appendingPathComponent("Vendor/ffmpeg/\(arch)", isDirectory: true)
                   .appendingPathComponent(name)
            )
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }

        // 3. A system install, if the user has one. The sandboxed build can't run it.
        #if APP_STORE
        return result
        #endif
        result.append(contentsOf: [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/opt/local/bin/\(name)",
            "/usr/bin/\(name)",
        ].map { URL(fileURLWithPath: $0) })

        return result
    }
}
