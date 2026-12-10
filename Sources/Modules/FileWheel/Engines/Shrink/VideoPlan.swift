// Adapted from Compressaton, a target-size compressor by the same author.
import Foundation

/// The concrete encode decided on for one video: exact output dimensions,
/// frame rate, and the bitrate split between video and audio.
///
/// Kept separate from the encoder so the arithmetic — which is where
/// target-size accuracy actually comes from — can be reasoned about and
/// tested without spawning ffmpeg.
struct VideoPlan: Sendable, Equatable {
    var width: Int
    var height: Int
    /// Nil means "leave the source frame rate alone".
    var frameRate: Double?
    var videoBitrate: Int          // bits per second
    var audioBitrate: Int?         // nil when there's no audio track in the output
    var codec: VideoCodec
    var container: VideoContainer
    var useHardware: Bool
    var tonemapHDR: Bool
    var sourceDisplayWidth: Int
    var sourceDisplayHeight: Int
    var warnings: [String]

    var isResized: Bool { width != sourceDisplayWidth || height != sourceDisplayHeight }

    var resolutionLabel: String { "\(width)×\(height)" }

    var bitsPerPixel: Double {
        let fps = frameRate ?? 30
        let pixels = Double(width * height) * fps
        guard pixels > 0 else { return 0 }
        return Double(videoBitrate) / pixels
    }

    var summary: String {
        var parts = [resolutionLabel, codec.displayName]
        parts.append(String(format: "%.1f Mbps", Double(videoBitrate) / 1_000_000))
        if let fps = frameRate {
            parts.append(String(format: "%.0f fps", fps))
        }
        if audioBitrate == nil {
            parts.append("no audio")
        }
        return parts.joined(separator: " · ")
    }
}

enum VideoPlanner {

    /// Fraction of the byte budget we actually hand to the codecs.
    ///
    /// The rest covers container overhead: the moov atom, per-packet headers,
    /// and interleaving slack. MP4 runs about 0.5–1% on typical content; 1.5%
    /// of headroom keeps us under budget without throwing away visible quality.
    private static let containerOverheadAllowance = 0.985

    /// Below this, H.264 stops resembling the source at any resolution.
    private static let minimumVideoBitrate = 40_000

    static func plan(
        info: MediaInfo,
        targetBytes: Int,
        settings: VideoSettings
    ) throws -> VideoPlan {
        guard let duration = info.duration, duration > 0 else {
            throw CompressionError.durationUnknown(info.url)
        }
        guard let video = info.video else {
            throw MediaInspector.InspectionError.noVideoStream(info.url)
        }

        var warnings: [String] = []
        let settings = settings.reconciled()

        // ---------------------------------------------------------- budget --
        let totalBits = Double(targetBytes) * 8 * containerOverheadAllowance
        let totalBitrate = totalBits / duration

        // ----------------------------------------------------------- audio --
        let audioBitrate = resolveAudioBitrate(
            mode: settings.audio,
            source: info.audio,
            totalBitrate: totalBitrate,
            warnings: &warnings
        )

        var videoBitrate = Int(totalBitrate - Double(audioBitrate ?? 0))

        guard videoBitrate >= minimumVideoBitrate else {
            let floorBytes = Int(
                (Double(minimumVideoBitrate) + Double(audioBitrate ?? 0))
                * duration / 8 / containerOverheadAllowance
            )
            throw CompressionError.targetTooSmall(
                target: targetBytes,
                floor: floorBytes,
                advice: audioBitrate == nil
                    ? "Try a shorter clip or a larger target."
                    : "Removing the audio track or switching to HEVC would help."
            )
        }

        // ------------------------------------------------------ frame rate --
        let sourceFPS = video.frameRate > 0 ? video.frameRate : 30
        var frameRate: Double? = settings.frameRate.fps.map { min($0, sourceFPS) }

        // ------------------------------------------------------ resolution --
        let sourceW = video.displayWidth
        let sourceH = video.displayHeight

        var (width, height): (Int, Int)

        switch settings.resolution {
        case .original:
            (width, height) = evenDimensions(sourceW, sourceH)

        case .auto:
            let chosen = chooseAutoResolution(
                sourceWidth: sourceW,
                sourceHeight: sourceH,
                videoBitrate: videoBitrate,
                fps: frameRate ?? sourceFPS,
                codec: settings.codec
            )
            (width, height) = chosen.dimensions

            // If even the bottom of the ladder is starved and the source is
            // high frame rate, halving the frame rate buys back more detail
            // per frame than dropping another resolution step would.
            if chosen.starved, settings.frameRate == .auto, sourceFPS > 32 {
                frameRate = 30
                let retry = chooseAutoResolution(
                    sourceWidth: sourceW,
                    sourceHeight: sourceH,
                    videoBitrate: videoBitrate,
                    fps: 30,
                    codec: settings.codec
                )
                (width, height) = retry.dimensions
                warnings.append("Dropped to 30 fps so there were enough bits per frame.")
            }

        default:
            let cap = settings.resolution.shortEdge ?? min(sourceW, sourceH)
            (width, height) = fitToShortEdge(sourceW, sourceH, cap: cap)
            if cap > min(sourceW, sourceH) {
                warnings.append(
                    "Source is only \(min(sourceW, sourceH))p — kept as-is rather than upscaling."
                )
            }
        }

        // -------------------------------------------------------- hardware --
        var useHardware = settings.encodeMode == .fast
        if useHardware, settings.codec.hardwareEncoder == nil {
            useHardware = false
            warnings.append("No hardware AV1 encoder on this Mac — used software encoding.")
        }

        // ------------------------------------------------------------ HDR ---
        let tonemap = info.videoIsHDR

        // Guard against a pathological case: a tiny target on a long video can
        // compute a bitrate so low that even 360p is unusable.
        let bpp = Double(videoBitrate) / (Double(width * height) * (frameRate ?? sourceFPS))
        if bpp < settings.codec.acceptableBitsPerPixel * 0.6 {
            warnings.append(
                "This target is very tight for the running time — expect visible artefacts."
            )
        }

        videoBitrate = max(minimumVideoBitrate, videoBitrate)

        return VideoPlan(
            width: width,
            height: height,
            frameRate: frameRate,
            videoBitrate: videoBitrate,
            audioBitrate: audioBitrate,
            codec: settings.codec,
            container: settings.container,
            useHardware: useHardware,
            tonemapHDR: tonemap,
            sourceDisplayWidth: sourceW,
            sourceDisplayHeight: sourceH,
            warnings: warnings
        )
    }

    // MARK: - Audio

    private static func resolveAudioBitrate(
        mode: AudioMode,
        source: AudioStreamInfo?,
        totalBitrate: Double,
        warnings: inout [String]
    ) -> Int? {
        guard source != nil else { return nil }
        if mode == .removed { return nil }

        if let explicit = mode.bitrate {
            return explicit
        }

        // Auto: audio shouldn't eat more than a fifth of a tight budget, and
        // there's no point encoding above what the source actually carries.
        let ceiling = totalBitrate * 0.20
        let ladder = [192_000, 128_000, 96_000, 64_000, 48_000, 32_000]

        let sourceCeiling = source?.bitrate ?? Int.max
        let usable = ladder.filter { Double($0) <= ceiling && $0 <= sourceCeiling }

        if let best = usable.first {
            return best
        }

        // Even 32k doesn't fit the 20% rule. Keep speech intelligible if we can
        // still afford it outright, otherwise drop the track and say so.
        if totalBitrate > 80_000 {
            return 32_000
        }
        warnings.append("Dropped the audio track — the target left no room for it.")
        return nil
    }

    // MARK: - Resolution

    private static func chooseAutoResolution(
        sourceWidth: Int,
        sourceHeight: Int,
        videoBitrate: Int,
        fps: Double,
        codec: VideoCodec
    ) -> (dimensions: (Int, Int), starved: Bool) {
        let sourceShort = min(sourceWidth, sourceHeight)

        func bitsPerPixel(shortEdge: Int) -> Double {
            let (w, h) = fitToShortEdge(sourceWidth, sourceHeight, cap: shortEdge)
            let pixels = Double(w * h) * max(1, fps)
            guard pixels > 0 else { return 0 }
            return Double(videoBitrate) / pixels
        }

        // Only consider rungs at or below the source — never upscale.
        let rungs = ([sourceShort] + ResolutionCap.ladder.compactMap(\.shortEdge))
            .filter { $0 <= sourceShort }
            .sorted(by: >)

        // Prefer the largest resolution that still looks good.
        for rung in rungs where bitsPerPixel(shortEdge: rung) >= codec.goodBitsPerPixel {
            return (fitToShortEdge(sourceWidth, sourceHeight, cap: rung), false)
        }
        // Then the largest that's merely acceptable.
        for rung in rungs where bitsPerPixel(shortEdge: rung) >= codec.acceptableBitsPerPixel {
            return (fitToShortEdge(sourceWidth, sourceHeight, cap: rung), false)
        }
        // Nothing clears the bar: take the smallest rung and flag it.
        let smallest = rungs.last ?? sourceShort
        return (fitToShortEdge(sourceWidth, sourceHeight, cap: smallest), true)
    }

    /// Scales so the *short* edge is at most `cap`, preserving aspect ratio.
    /// The short edge is what "1080p" refers to for both landscape (1920×1080)
    /// and portrait (1080×1920) footage.
    static func fitToShortEdge(_ width: Int, _ height: Int, cap: Int) -> (Int, Int) {
        let shortEdge = min(width, height)
        guard shortEdge > cap, shortEdge > 0 else {
            return evenDimensions(width, height)
        }
        let scale = Double(cap) / Double(shortEdge)
        return evenDimensions(
            Int((Double(width) * scale).rounded()),
            Int((Double(height) * scale).rounded())
        )
    }

    /// H.264 and HEVC need even dimensions in 4:2:0; odd values make ffmpeg
    /// either fail outright or silently pad.
    static func evenDimensions(_ width: Int, _ height: Int) -> (Int, Int) {
        (max(2, width - width % 2), max(2, height - height % 2))
    }
}

extension MediaInfo {
    /// HDR detection from the transfer characteristics: PQ (HDR10) or HLG.
    var videoIsHDR: Bool {
        guard let transfer = video?.colorTransfer?.lowercased() else { return false }
        return transfer.contains("2084")      // SMPTE ST 2084 / PQ
            || transfer.contains("arib")      // ARIB STD-B67 / HLG
            || transfer.contains("hlg")
    }
}
