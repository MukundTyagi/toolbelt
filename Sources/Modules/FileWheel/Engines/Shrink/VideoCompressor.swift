// Adapted from Compressaton, a target-size compressor by the same author.
import Foundation

/// Encodes video to a byte budget.
///
/// Size targeting works by arithmetic rather than search: pick a bitrate from
/// `target_bytes × 8 / duration`, then let two-pass rate control hit it. The
/// first pass measures the content's complexity, the second spends the budget
/// where it matters. That normally lands within a couple of percent; anything
/// further off gets one corrective re-encode scaled by how far we missed.
enum VideoCompressor {

    static func compress(
        info: MediaInfo,
        targetBytes: Int,
        settings: VideoSettings,
        destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> CompressionOutcome {

        let ffmpeg = try FFmpegLocator.url(for: .ffmpeg)
        let plan = try VideoPlanner.plan(info: info, targetBytes: targetBytes, settings: settings)
        guard let duration = info.duration, duration > 0 else {
            throw CompressionError.durationUnknown(info.url)
        }

        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("compressaton-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDir) }

        let passLogPrefix = workDir.appendingPathComponent("passlog").path
        let useTwoPass = !plan.useHardware

        // Hardware ABR drifts more than two-pass software does, so give it an
        // extra corrective round to converge.
        let maxCorrections = plan.useHardware ? 2 : 1

        // Progress budget: pass 1 is cheaper than pass 2 (no entropy coding,
        // no output muxing), so it gets a smaller slice of the bar.
        let analysisSpan = 0.32

        // ------------------------------------------------------------ pass 1 --
        if useTwoPass {
            let reporter = ProgressReporter(duration: duration) { fraction in
                progress(fraction * analysisSpan)
            }

            _ = try await ProcessRunner.runChecked(
                ffmpeg,
                arguments(
                    input: info.url,
                    output: nil,
                    plan: plan,
                    videoBitrate: plan.videoBitrate,
                    pass: 1,
                    passLogPrefix: passLogPrefix
                ),
                onStdoutLine: { reporter.feed($0) }
            )
        }

        // -------------------------------------- pass 2 (+ size corrections) --
        let encodeSpan = useTwoPass ? 0.66 : 0.98
        var bitrate = plan.videoBitrate
        var accepted: (url: URL, size: Int)?
        var rounds = 0

        for round in 0...maxCorrections {
            try Task.checkCancellation()
            rounds = round + 1

            let roundOutput = workDir.appendingPathComponent(
                "out-\(round).\(plan.container.fileExtension)"
            )

            // Split the encode slice across however many rounds we might run,
            // so the bar never jumps backwards when a correction kicks in.
            let span = encodeSpan / Double(maxCorrections + 1)
            let base = (useTwoPass ? analysisSpan : 0.0) + Double(round) * span

            let reporter = ProgressReporter(duration: duration) { fraction in
                progress(base + fraction * span)
            }

            _ = try await ProcessRunner.runChecked(
                ffmpeg,
                arguments(
                    input: info.url,
                    output: roundOutput,
                    plan: plan,
                    videoBitrate: bitrate,
                    pass: useTwoPass ? 2 : nil,
                    passLogPrefix: passLogPrefix
                ),
                onStdoutLine: { reporter.feed($0) }
            )

            guard FileManager.default.fileExists(atPath: roundOutput.path) else {
                throw CompressionError.outputMissing
            }
            let size = fileSize(roundOutput)

            if size <= targetBytes {
                // Among results that fit, the biggest one used the most of the
                // budget, which means it's the best looking.
                if accepted == nil || size > accepted!.size {
                    accepted = (roundOutput, size)
                }
                // Close enough to the budget, or out of rounds: ship it.
                if Double(size) / Double(targetBytes) >= 0.88 || round == maxCorrections {
                    break
                }
            } else if round == maxCorrections {
                // Never managed to fit — keep the closest attempt so the user
                // gets something, and the outcome will say it missed.
                if accepted == nil { accepted = (roundOutput, size) }
                break
            }

            // Rescale the bitrate by how far off we landed. Aiming at 97% of
            // the target leaves room for container overhead to vary between
            // runs without tipping back over.
            let correction = Double(targetBytes) * 0.97 / Double(size)
            bitrate = max(1, Int(Double(bitrate) * correction))
        }

        guard let final = accepted else { throw CompressionError.outputMissing }

        try moveIntoPlace(from: final.url, to: destination)
        progress(1.0)

        var warnings = plan.warnings
        if final.size > targetBytes {
            warnings.insert(
                "Landed \(ByteSize.format(final.size - targetBytes)) over target after "
                + "\(rounds) attempt\(rounds == 1 ? "" : "s").",
                at: 0
            )
        }

        return CompressionOutcome(
            outputURL: destination,
            outputBytes: final.size,
            targetBytes: targetBytes,
            originalBytes: info.fileSize,
            hitTarget: final.size <= targetBytes,
            detail: plan.summary,
            warning: warnings.isEmpty ? nil : warnings.joined(separator: " ")
        )
    }

    // MARK: - Argument construction

    /// Builds one ffmpeg invocation. `output == nil` means this is the analysis
    /// pass, which decodes and measures but writes nothing.
    static func arguments(
        input: URL,
        output: URL?,
        plan: VideoPlan,
        videoBitrate: Int,
        pass: Int?,
        passLogPrefix: String
    ) -> [String] {
        var args = [
            "-hide_banner",
            "-nostdin",
            "-y",
            "-progress", "pipe:1",   // machine-readable progress on stdout
            "-nostats",              // ...so drop the human status line
            "-i", input.path,
            "-map", "0:v:0",
        ]

        // ------------------------------------------------------- filters ----
        var filters: [String] = []

        if plan.tonemapHDR {
            // HDR to SDR. Without this, PQ footage converted to 8-bit comes out
            // grey and washed out. Linearise, tone map, then land in bt709.
            filters += [
                "zscale=t=linear:npl=100",
                "format=gbrpf32le",
                "zscale=p=bt709",
                "tonemap=tonemap=hable:desat=0",
                "zscale=t=bt709:m=bt709:r=tv",
            ]
        }
        if plan.isResized {
            filters.append("scale=\(plan.width):\(plan.height):flags=lanczos")
        }
        // 4:2:0 8-bit is the only combination that plays everywhere.
        filters.append("format=yuv420p")

        args += ["-vf", filters.joined(separator: ",")]

        if let fps = plan.frameRate {
            args += ["-r", String(format: "%.5f", fps)]
        }

        // ------------------------------------------------------- encoder ----
        let encoder = plan.useHardware
            ? (plan.codec.hardwareEncoder ?? plan.codec.softwareEncoder)
            : plan.codec.softwareEncoder

        args += ["-c:v", encoder, "-b:v", "\(videoBitrate)"]

        if plan.useHardware {
            // VideoToolbox tracks the average loosely; constraining the peak
            // keeps it from banking bits it never repays.
            args += [
                "-maxrate", "\(Int(Double(videoBitrate) * 1.5))",
                "-bufsize", "\(videoBitrate * 3)",
            ]
        } else {
            switch plan.codec {
            case .h264:
                args += ["-preset", "medium", "-profile:v", "high"]
            case .hevc:
                args += ["-preset", "medium", "-x265-params", "log-level=error"]
            case .av1:
                args += ["-preset", "6"]
            }
        }

        if let pass {
            args += ["-pass", "\(pass)", "-passlogfile", passLogPrefix]
        }

        // --------------------------------------------------------- output ---
        guard let output else {
            // Analysis pass: decode everything, write nothing, skip audio.
            return args + ["-an", "-f", "null", "/dev/null"]
        }

        if let audioBitrate = plan.audioBitrate {
            args += [
                "-map", "0:a:0?",                       // '?' so a silent source still works
                "-c:a", plan.container.audioEncoder,
                "-b:a", "\(audioBitrate)",
                "-ac", "2",
            ]
        } else {
            args += ["-an"]
        }

        // Keep creation date and similar so the file still sorts correctly.
        args += ["-map_metadata", "0"]

        if plan.container == .mp4 || plan.container == .mov {
            // QuickTime only recognises HEVC under the hvc1 tag; without it the
            // file plays in VLC but not Finder's preview.
            if plan.codec == .hevc { args += ["-tag:v", "hvc1"] }
            args += ["-movflags", "+faststart"]
        }

        return args + [output.path]
    }

    // MARK: - Helpers

    private static func moveIntoPlace(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        // Toolbelt: never delete a file that appeared under this name meanwhile.
        if fm.fileExists(atPath: destination.path) {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination.path])
        }
        // Across volumes (temp dir vs. an external drive) a move fails, so fall
        // back to copy.
        do {
            try fm.moveItem(at: source, to: destination)
        } catch {
            try fm.copyItem(at: source, to: destination)
        }
    }

    private static func fileSize(_ url: URL) -> Int {
        (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    }
}

/// Turns ffmpeg's `-progress` key/value stream into a 0…1 fraction.
private final class ProgressReporter: @unchecked Sendable {
    private let duration: Double
    private let emit: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var lastReported = -1.0

    init(duration: Double, emit: @escaping @Sendable (Double) -> Void) {
        self.duration = max(0.001, duration)
        self.emit = emit
    }

    func feed(_ line: String) {
        guard let separator = line.firstIndex(of: "=") else { return }
        let key = String(line[line.startIndex..<separator]).trimmingCharacters(in: .whitespaces)
        let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)

        let seconds: Double?
        switch key {
        case "out_time_us":
            seconds = Double(value).map { $0 / 1_000_000 }
        case "out_time_ms":
            // Misnamed upstream: this field is microseconds too.
            seconds = Double(value).map { $0 / 1_000_000 }
        case "out_time":
            seconds = Self.parseTimestamp(value)
        case "progress" where value == "end":
            emitIfChanged(1.0)
            return
        default:
            return
        }

        guard let seconds, seconds.isFinite, seconds >= 0 else { return }
        emitIfChanged((seconds / duration).clamped(to: 0...1))
    }

    private func emitIfChanged(_ fraction: Double) {
        lock.lock()
        // Redrawing for sub-percent changes just burns main-thread time.
        guard fraction > lastReported + 0.002 || fraction >= 1.0 else {
            lock.unlock()
            return
        }
        lastReported = fraction
        lock.unlock()
        emit(fraction)
    }

    /// "00:01:23.456789" → 83.456789
    private static func parseTimestamp(_ text: String) -> Double? {
        let parts = text.split(separator: ":")
        guard parts.count == 3,
              let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2])
        else { return nil }
        return h * 3600 + m * 60 + s
    }
}
