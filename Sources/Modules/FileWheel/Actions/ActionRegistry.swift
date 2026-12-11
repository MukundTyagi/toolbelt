import AppKit

/// Builds the wheel for a set of files. The top ring holds at most 8 slices;
/// slices with children open a sub-ring.
enum ActionRegistry {
    static let maxSlices = 8

    static func actions(for urls: [URL], hidden: Set<String> = []) -> [WheelAction] {
        guard !urls.isEmpty else { return [] }
        let kinds = Set(urls.map(FileKind.of))
        let kind = kinds.count == 1 ? kinds.first! : .other
        var list: [WheelAction]
        switch kind {
        case .image: list = imageActions(urls)
        case .pdf: list = pdfActions(urls)
        case .video: list = videoActions(urls)
        case .audio: list = audioActions(urls)
        case .document: list = documentActions(urls)
        case .archive: list = archiveActions(urls)
        case .folder, .other: list = genericActions(urls)
        }
        list = list.filter { !hidden.contains($0.id) }
        return Array(list.prefix(maxSlices))
    }

    /// Every top-level action id, for the "show in wheel" settings list.
    static let catalogue: [(id: String, title: String)] = [
        ("convert", "Convert"), ("shrink", "Shrink"), ("resize", "Resize"), ("strip", "Strip metadata"),
        ("edit-meta", "Edit metadata"), ("remove-bg", "Remove background"), ("ocr", "Copy text"),
        ("split", "Split / Merge PDF"), ("extract-audio", "Extract audio"), ("frame", "Grab frame"),
        ("to-pdf", "Document to PDF"), ("unzip", "Unzip"), ("more", "More"),
    ]

    // MARK: - Helpers

    /// Runs `body` on each file, collecting outputs.
    private static func perFile(_ urls: [URL], mode: OutputMode = .edit,
                                _ body: @escaping @Sendable (URL) async throws -> URL) -> WheelAction.Runner {
        { urls in
            var outputs: [URL] = []
            var sources: [URL] = []
            var failures: [String] = []
            var lastError: Error?
            for (i, url) in urls.enumerated() {
                try Task.checkCancellation()
                if urls.count > 1 { ActionProgress.report?(i, urls.count, url.lastPathComponent) }
                do {
                    outputs.append(try await body(url))
                    sources.append(url)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Keep going: one bad file shouldn't sink a batch.
                    lastError = error
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            if outputs.isEmpty, let lastError { throw lastError }
            return .files(outputs, mode: mode, sources: sources, failures: failures)
        }
    }

    private static func copyText(_ produce: @escaping @Sendable ([URL]) async throws -> String) -> WheelAction.Runner {
        { urls in
            let text = try await produce(urls)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ActionError.failed("No text found.")
            }
            await MainActor.run { MiscEngine.copy(text) }
            return .copied(text)
        }
    }

    private static var ffmpeg: Bool { FFmpegBridge.isAvailable }

    private static func editMetadata(_ urls: [URL]) -> WheelAction {
        .leaf("edit-meta", "Edit Metadata…", "tag", detail: "Write your own title, author, copyright, date, location", main: true) { urls in
            await MainActor.run { MetadataEditorWindow.open(urls) }
            return .handled
        }
    }

    private static func more(_ urls: [URL], extra: [WheelAction] = []) -> WheelAction {
        .group("more", "More", "ellipsis.circle", detail: "Copy to, move to, copy path, compress, AirDrop", extra + finderTools(urls) + [
            .leaf("airdrop", "AirDrop", "airplayaudio", main: true) { urls in
                await MainActor.run { MiscEngine.airDrop(urls) }
                return .handled
            },
            .leaf("hash", "SHA-256", "number", detail: "Copy the file's SHA-256 checksum", progress: "Hashing") { urls in
                var lines: [String] = []
                for url in urls { lines.append(urls.count == 1 ? try MiscEngine.sha256(url) : "\(try MiscEngine.sha256(url))  \(url.lastPathComponent)") }
                let s = lines.joined(separator: "\n")
                await MainActor.run { MiscEngine.copy(s) }
                return .copied(s)
            },
        ])
    }

    /// Finder Tools' actions: copies and moves go through the Transfers window,
    /// Compress makes the same zip as Finder's.
    private static func finderTools(_ urls: [URL]) -> [WheelAction] {
        var list: [WheelAction] = [
            .leaf("copy-to", "Copy To…", "doc.on.doc", detail: "Copy to a folder you pick, with progress you can pause", main: true) { urls in
                await MainActor.run { FinderToolsModule.copyOrMove(urls, kind: .copy) }
                return .handled
            },
            .leaf("move-to", "Move To…", "folder", detail: "Move to a folder you pick", main: true) { urls in
                await MainActor.run { FinderToolsModule.copyOrMove(urls, kind: .move) }
                return .handled
            },
            .leaf("copy-path", "Copy Path", "link", main: true) { urls in
                let s = urls.map(\.path).joined(separator: "\n")
                await MainActor.run { MiscEngine.copy(s) }
                return .copied(s)
            },
            .leaf("zip", "Compress", "archivebox", detail: urls.count == 1 ? "Zip it, like Finder's Compress" : "Zip them into Archive.zip",
                  main: true) { urls in
                await MainActor.run { FinderToolsModule.compress(urls) }
                return .handled
            },
        ]
        if urls.count == 1, FileKind.of(urls[0]) == .folder {
            let folder = urls[0]
            list.append(.leaf("terminal", "Terminal", "terminal", detail: "Open this folder in your terminal app", main: true) { _ in
                await MainActor.run { FinderToolsModule.openTerminal(at: folder) }
                return .handled
            })
            list.append(.group("new", "New", "plus.circle", detail: "New file or folder inside", [
                .leaf("new-file", "New File", "doc.badge.plus", detail: "An empty file inside this folder", main: true) { _ in
                    await MainActor.run { FinderToolsModule.create(in: folder, directory: false) }
                    return .handled
                },
                .leaf("new-folder", "New Folder", "folder.badge.plus", detail: "A folder inside this folder", main: true) { _ in
                    await MainActor.run { FinderToolsModule.create(in: folder, directory: true) }
                    return .handled
                },
            ]))
        }
        return list
    }

    // MARK: - Images

    private static func imageActions(_ urls: [URL]) -> [WheelAction] {
        // GIF/BMP are left out: single-frame GIF and BMP are rarely what anyone wants.
        let convertTargets = ImageTarget.allCases.filter { $0.isAvailable && $0 != .bmp && $0 != .gif }
            // Converting a JPEG to JPEG is pointless: leave out the files' own format.
            .filter { t in !urls.allSatisfy { InPlace.sameFormat($0, URL(fileURLWithPath: "x.\(t.ext)")) } }
        let convert = WheelAction.group("convert", "Convert", "arrow.triangle.2.circlepath", detail: "Change the image format",
            convertTargets.map { target in
                if target == .pdf, urls.count > 1 {
                    return .leaf("convert.pdf", "PDF", "doc.richtext", detail: "Combine \(urls.count) images into one PDF",
                                 progress: "Making PDF") { urls in
                        let out = OutputNamer.unique(in: urls[0].deletingLastPathComponent(), name: "Combined", ext: "pdf")
                        try PDFEngine.makePDF(fromImages: urls, to: out)
                        return .files([out], mode: .new)
                    }
                }
                return .leaf("convert.\(target.rawValue)", target.title, symbol(for: target),
                             detail: "Save as \(target.title)", progress: "Converting to \(target.title)",
                             perFile(urls, mode: .convert) { try ImageEngine.convert($0, to: target) })
            })

        let sizes: [(String, TargetMode)] = [
            ("200 KB", .absolute(bytes: 200_000)), ("500 KB", .absolute(bytes: 500_000)),
            ("1 MB", .absolute(bytes: 1_000_000)), ("2 MB", .absolute(bytes: 2_000_000)),
            ("50%", .percentage(0.5)), ("25%", .percentage(0.25)),
        ]
        let shrink = WheelAction.group("shrink", "Shrink", "arrow.down.right.and.arrow.up.left", detail: "Compress to a file size",
            sizes.map { label, mode in
                .leaf("shrink.\(label)", label, "scalemass", detail: "Best quality that fits in \(label)", progress: "Shrinking to \(label)",
                      perFile(urls) { try await ShrinkEngine.shrinkImage($0, target: mode).url })
            })

        let resizes: [(String, ImageEngine.ResizeSpec, String)] = [
            ("50%", .scale(0.5), "Half the width and height"),
            ("25%", .scale(0.25), "A quarter of the width and height"),
            ("3840 px", .longEdge(3840), "Long edge 3840 px (4K)"),
            ("1920 px", .longEdge(1920), "Long edge 1920 px"),
            ("1080 px", .longEdge(1080), "Long edge 1080 px"),
            ("512 px", .longEdge(512), "Long edge 512 px"),
        ]
        let resize = WheelAction.group("resize", "Resize", "aspectratio", detail: "Change the pixel dimensions",
            resizes.map { label, spec, detail in
                .leaf("resize.\(label)", label, "arrow.up.left.and.arrow.down.right", detail: detail, progress: "Resizing",
                      perFile(urls) { try ImageEngine.resize($0, spec) })
            })

        let strip = WheelAction.leaf("strip", "Strip Metadata", "eye.slash", detail: "Remove EXIF, GPS, camera and editing data",
                                     progress: "Removing metadata", perFile(urls) { try ImageEngine.stripMetadata($0) })

        let removeBG = WheelAction.leaf("remove-bg", "Remove BG", "person.crop.rectangle", detail: "Cut out the subject to a transparent PNG",
                                        progress: "Lifting subject", perFile(urls, mode: .new) { try VisionEngine.removeBackground($0) })

        let ocr = WheelAction.leaf("ocr", "Copy Text", "text.viewfinder", detail: "Recognise text in the image and copy it",
                                   progress: "Reading text", copyText { urls in
            try urls.map { try VisionEngine.recognizeText(in: $0) }.joined(separator: "\n\n")
        })

        let rotate: [WheelAction] = [
            .leaf("rotate.cw", "Rotate ↻", "rotate.right", progress: "Rotating", perFile(urls) { try ImageEngine.rotate($0, clockwise: true) }),
            .leaf("rotate.ccw", "Rotate ↺", "rotate.left", progress: "Rotating", perFile(urls) { try ImageEngine.rotate($0, clockwise: false) }),
            .leaf("base64", "Base64", "chevron.left.forwardslash.chevron.right", detail: "Copy as a data: URI", copyText { urls in
                try MiscEngine.base64DataURI(urls[0])
            }),
        ]
        return [convert, shrink, resize, strip, editMetadata(urls), removeBG, ocr, more(urls, extra: rotate)]
    }

    private static func symbol(for target: ImageTarget) -> String {
        switch target {
        case .pdf: return "doc.richtext"
        case .icns: return "app.dashed"
        case .gif: return "photo.stack"
        default: return "photo"
        }
    }

    // MARK: - PDF

    private static func pdfActions(_ urls: [URL]) -> [WheelAction] {
        let convert = WheelAction.group("convert", "Convert", "arrow.triangle.2.circlepath", detail: "Pages to images or text", [
            .leaf("pdf.png", "PNG Pages", "photo.on.rectangle", detail: "Every page as a PNG at 150 dpi", progress: "Rendering pages",
                  perFile(urls, mode: .new) { try PDFEngine.renderPages($0, format: .png) }),
            .leaf("pdf.jpg", "JPEG Pages", "photo.on.rectangle.angled", detail: "Every page as a JPEG at 150 dpi", progress: "Rendering pages",
                  perFile(urls, mode: .new) { try PDFEngine.renderPages($0, format: .jpeg) }),
            .leaf("pdf.txt", "Text File", "doc.plaintext", detail: "Save the PDF's text as .txt", progress: "Extracting text",
                  perFile(urls, mode: .new) { url in
                      let out = OutputNamer.url(for: url, suffix: "text", ext: "txt", preferPlainName: true)
                      try PDFEngine.text(url).write(to: out, atomically: true, encoding: .utf8)
                      return out
                  }),
        ])
        let shrink = WheelAction.group("shrink", "Shrink", "arrow.down.right.and.arrow.up.left", detail: "Compress embedded images", [
            .leaf("pdf.shrink.balanced", "Balanced", "scalemass", detail: "150 dpi images, good quality", progress: "Shrinking PDF",
                  perFile(urls) { try PDFEngine.shrink($0, level: .balanced) }),
            .leaf("pdf.shrink.small", "Smallest", "scalemass.fill", detail: "96 dpi images, for email", progress: "Shrinking PDF",
                  perFile(urls) { try PDFEngine.shrink($0, level: .small) }),
        ])
        let strip = WheelAction.leaf("strip", "Strip Metadata", "eye.slash", detail: "Remove title, author, creator app and dates",
                                     progress: "Removing metadata", perFile(urls) { try PDFEngine.stripMetadata($0) })
        let splitMerge: WheelAction = urls.count > 1
            ? .leaf("split", "Merge", "doc.on.doc", detail: "Join \(urls.count) PDFs (by name order)", progress: "Merging") { urls in
                .files([try PDFEngine.merge(urls)], mode: .new)
              }
            : .leaf("split", "Split Pages", "square.split.2x1", detail: "One PDF per page", progress: "Splitting",
                    perFile(urls, mode: .new) { try PDFEngine.split($0) })
        let ocr = WheelAction.leaf("ocr", "Copy Text", "text.quote", detail: "Copy all the PDF's text", progress: "Reading text",
                                   copyText { urls in try urls.map { try PDFEngine.text($0) }.joined(separator: "\n\n") })
        return [convert, shrink, strip, editMetadata(urls), splitMerge, ocr, more(urls)]
    }

    // MARK: - Video

    private static func videoActions(_ urls: [URL]) -> [WheelAction] {
        let targets = MediaEngine.VideoTarget.allCases.filter { $0 != .webm || ffmpeg }
        let convert = WheelAction.group("convert", "Convert", "arrow.triangle.2.circlepath", detail: "Change the video format",
            targets.map { t in
                .leaf("video.\(t.rawValue)", t.title, t == .gif ? "photo.stack" : "film", detail: videoDetail(t),
                      progress: "Converting to \(t.title)", perFile(urls, mode: .convert) { try await MediaEngine.convertVideo($0, to: t) })
            })

        var shrinkItems: [WheelAction] = MediaEngine.VideoSize.allCases.map { s in
            .leaf("video.\(s.rawValue)", s.title, "rectangle.compress.vertical", detail: "Re-encode at \(s.title)",
                  progress: "Encoding \(s.title)", perFile(urls) { try await MediaEngine.downscale($0, to: s) })
        }
        if ShrinkEngine.canShrinkVideoToSize {
            let sizes: [(String, TargetMode)] = [("10 MB", .absolute(bytes: 10_000_000)), ("25 MB", .absolute(bytes: 25_000_000)),
                                                 ("100 MB", .absolute(bytes: 100_000_000)), ("50%", .percentage(0.5))]
            shrinkItems += sizes.map { label, mode in
                .leaf("video.size.\(label)", label, "scalemass", detail: "Two-pass encode to fit \(label)",
                      progress: "Shrinking to \(label)", perFile(urls) { try await ShrinkEngine.shrinkVideo($0, target: mode).url })
            }
        }
        let shrink = WheelAction.group("shrink", "Shrink", "arrow.down.right.and.arrow.up.left", detail: "Smaller resolution or file size", shrinkItems)

        let strip = WheelAction.leaf("strip", "Strip Metadata", "eye.slash", detail: "Remove location, device and dates (no re-encode)",
                                     progress: "Removing metadata", perFile(urls) { try await MediaEngine.stripMetadata($0) })
        let audio = WheelAction.leaf("extract-audio", "Extract Audio", "waveform", detail: "Save the soundtrack as M4A",
                                     progress: "Extracting audio", perFile(urls, mode: .new) { try await MediaEngine.extractAudio($0) })
        let frame = WheelAction.leaf("frame", "Grab Frame", "camera.viewfinder", detail: "Save the middle frame as PNG",
                                     progress: "Grabbing frame", perFile(urls, mode: .new) { try await MediaEngine.grabFrame($0) })
        var list = [convert, shrink, strip]
        if urls.allSatisfy(MediaEngine.isAVContainer) { list.append(editMetadata(urls)) }
        list += [audio, frame, more(urls)]
        return list
    }

    private static func videoDetail(_ t: MediaEngine.VideoTarget) -> String {
        switch t {
        case .mp4: return "H.264 MP4, plays everywhere"
        case .hevc: return "H.265 MP4, smaller for camera footage"
        case .mov: return "QuickTime movie"
        case .gif: return "Animated GIF (first 30 s)"
        case .webm: return "VP9 WebM (ffmpeg)"
        }
    }

    // MARK: - Audio

    private static func audioActions(_ urls: [URL]) -> [WheelAction] {
        let targets = MediaEngine.AudioTarget.allCases.filter { $0 != .mp3 || ffmpeg }
        let convert = WheelAction.group("convert", "Convert", "arrow.triangle.2.circlepath", detail: "Change the audio format",
            targets.map { t in
                .leaf("audio.\(t.rawValue)", t.title, "music.note", detail: "Save as \(t.title)", progress: "Converting to \(t.title)",
                      perFile(urls, mode: .convert) { try await MediaEngine.convertAudio($0, to: t) })
            })
        let shrink = WheelAction.group("shrink", "Shrink", "arrow.down.right.and.arrow.up.left", detail: "Smaller AAC file", [
            .leaf("audio.192", "192 kbps", "scalemass", detail: "AAC, transparent quality", progress: "Encoding",
                  perFile(urls) { try await MediaEngine.convertAudio($0, to: .m4a, bitrate: 192_000) }),
            .leaf("audio.128", "128 kbps", "scalemass", detail: "AAC, good quality", progress: "Encoding",
                  perFile(urls) { try await MediaEngine.convertAudio($0, to: .m4a, bitrate: 128_000) }),
            .leaf("audio.64", "64 kbps", "scalemass.fill", detail: "AAC, voice notes", progress: "Encoding",
                  perFile(urls) { try await MediaEngine.convertAudio($0, to: .m4a, bitrate: 64_000) }),
        ])
        let strip = WheelAction.leaf("strip", "Strip Metadata", "eye.slash", detail: "Remove tags and artwork",
                                     progress: "Removing metadata", perFile(urls) { try await MediaEngine.stripMetadata($0) })
        var list = [convert, shrink, strip]
        if urls.allSatisfy(MediaEngine.isAVContainer) { list.append(editMetadata(urls)) }
        list.append(more(urls))
        return list
    }

    // MARK: - Archives

    private static func archiveActions(_ urls: [URL]) -> [WheelAction] {
        let many = urls.count > 1
        let here = WheelAction.leaf("unzip", "Unzip", "archivebox", detail: "Extract here, like double-clicking it",
                                    progress: "Unzipping", perFile(urls, mode: .new) { try await ArchiveEngine.extractAsking($0) })
        let andTrash = WheelAction.leaf("unzip-trash", "Unzip & Trash", "trash",
                                        detail: many ? "Extract, then move the archives to the Trash" : "Extract, then move the archive to the Trash",
                                        progress: "Unzipping", perFile(urls, mode: .new) { url in
            let out = try await ArchiveEngine.extractAsking(url)
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return out
        })
        let to = WheelAction.leaf("unzip-to", "Unzip To…", "folder.badge.plus", detail: "Pick a folder to extract into",
                                  progress: "Unzipping") { urls in
            let folder: URL? = await MainActor.run {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.prompt = "Unzip Here"
                panel.directoryURL = urls[0].deletingLastPathComponent()
                NSApp.activate(ignoringOtherApps: true)
                return panel.runModal() == .OK ? panel.url : nil
            }
            guard let folder else { throw CancellationError() }
            var outs: [URL] = []
            for url in urls { outs.append(try await ArchiveEngine.extractAsking(url, into: folder)) }
            return .files(outs, mode: .new)
        }
        let list = WheelAction.leaf("unzip-list", "Copy File List", "list.bullet", detail: "Copy the names of everything inside",
                                    progress: "Reading archive", copyText { urls in
            var parts: [String] = []
            for url in urls {
                let listing = try await ArchiveEngine.list(url)
                parts.append(urls.count == 1 ? listing : "\(url.lastPathComponent)\n\(listing)")
            }
            return parts.joined(separator: "\n\n")
        })
        return [here, andTrash, to, list, more(urls)]
    }

    // MARK: - Documents & everything else

    private static func documentActions(_ urls: [URL]) -> [WheelAction] {
        var list: [WheelAction] = []
        if urls.allSatisfy({ FileKind.convertibleDocumentExtensions.contains($0.pathExtension.lowercased()) }) {
            list.append(.leaf("to-pdf", "To PDF", "doc.richtext", detail: "Typeset as an A4 PDF", progress: "Making PDF", main: true) { urls in
                var outs: [URL] = []
                for url in urls { outs.append(try await MainActor.run { try DocEngine.makePDF(url) }) }
                return .files(outs, mode: .new)
            })
            list.append(.leaf("ocr", "Copy Text", "text.quote", detail: "Copy the document's plain text", progress: "Reading",
                              copyText { urls in try urls.map { try DocEngine.text($0) }.joined(separator: "\n\n") }))
        }
        list.append(contentsOf: genericActions(urls))
        return list
    }

    private static func genericActions(_ urls: [URL]) -> [WheelAction] {
        more(urls).children
    }
}
