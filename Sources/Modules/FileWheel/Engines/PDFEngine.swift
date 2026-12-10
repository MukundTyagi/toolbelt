import AppKit
import PDFKit
import Quartz

enum PDFEngine {
    enum Failure: LocalizedError {
        case unreadable(URL)
        case cannotWrite(String)
        case noImages

        var errorDescription: String? {
            switch self {
            case let .unreadable(url): return "Couldn't open \(url.lastPathComponent) as a PDF."
            case let .cannotWrite(what): return "Couldn't write \(what)."
            case .noImages: return "None of the selected files could be read as images."
            }
        }
    }

    static func open(_ url: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: url) else { throw Failure.unreadable(url) }
        return doc
    }

    // MARK: - Images ↔ PDF

    /// One page per image, each page the image's own size.
    static func makePDF(fromImages urls: [URL], to out: URL) throws {
        let doc = PDFDocument()
        for url in urls {
            // Orientation-correct pixels, then a page sized at 72 dpi.
            guard let src = try? ImageEngine.source(url), let cg = try? ImageEngine.orientedImage(src) else { continue }
            let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            if let page = PDFPage(image: image) {
                doc.insert(page, at: doc.pageCount)
            }
        }
        guard doc.pageCount > 0 else { throw Failure.noImages }
        guard doc.write(to: out) else { throw Failure.cannotWrite(out.lastPathComponent) }
    }

    enum PageFormat { case png, jpeg }

    /// Renders every page to an image in a new folder next to the PDF.
    static func renderPages(_ url: URL, format: PageFormat, dpi: CGFloat = 150) throws -> URL {
        let doc = try open(url)
        let folder = try OutputNamer.folder(for: url, suffix: "pages")
        let base = url.deletingPathExtension().lastPathComponent
        let digits = String(doc.pageCount).count
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let box = page.bounds(for: .mediaBox)
            let scale = dpi / 72
            let rotated = page.rotation % 180 != 0
            let w = Int((rotated ? box.height : box.width) * scale)
            let h = Int((rotated ? box.width : box.height) * scale)
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            page.draw(with: .mediaBox, to: ctx)
            NSGraphicsContext.restoreGraphicsState()
            guard let image = ctx.makeImage() else { continue }
            let number = String(format: "%0\(digits)d", i + 1)
            let ext = format == .png ? "png" : "jpg"
            let type = format == .png ? "public.png" : "public.jpeg"
            let out = folder.appendingPathComponent("\(base) – \(number)").appendingPathExtension(ext)
            try ImageEngine.write(image, properties: [kCGImageDestinationLossyCompressionQuality: 0.9,
                                                      kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi],
                                  type: type, to: out)
        }
        return folder
    }

    // MARK: - Merge / split

    static func merge(_ urls: [URL]) throws -> URL {
        let sorted = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let merged = PDFDocument()
        for url in sorted {
            let doc = try open(url)
            for i in 0..<doc.pageCount {
                if let page = doc.page(at: i)?.copy() as? PDFPage {
                    merged.insert(page, at: merged.pageCount)
                }
            }
        }
        let out = OutputNamer.unique(in: sorted[0].deletingLastPathComponent(), name: "Merged", ext: "pdf")
        guard merged.write(to: out) else { throw Failure.cannotWrite("the merged PDF") }
        return out
    }

    static func split(_ url: URL) throws -> URL {
        let doc = try open(url)
        let folder = try OutputNamer.folder(for: url, suffix: "pages")
        let base = url.deletingPathExtension().lastPathComponent
        let digits = String(doc.pageCount).count
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i)?.copy() as? PDFPage else { continue }
            let single = PDFDocument()
            single.insert(page, at: 0)
            let number = String(format: "%0\(digits)d", i + 1)
            single.write(to: folder.appendingPathComponent("\(base) – \(number).pdf"))
        }
        return folder
    }

    static func text(_ url: URL) throws -> String {
        try open(url).string ?? ""
    }

    // MARK: - Metadata

    private static let infoKeys: [PDFDocumentAttribute] = [
        .titleAttribute, .authorAttribute, .subjectAttribute, .keywordsAttribute,
        .creatorAttribute, .producerAttribute, .creationDateAttribute, .modificationDateAttribute,
    ]

    static func stripMetadata(_ url: URL) throws -> URL {
        let doc = try open(url)
        doc.documentAttributes = [:]
        let out = OutputNamer.url(for: url, suffix: "clean")
        guard doc.write(to: out) else { throw Failure.cannotWrite(out.lastPathComponent) }
        return out
    }

    static func writeMetadata(_ url: URL, fields: MetadataFields, stripFirst: Bool, to out: URL? = nil) throws -> URL {
        let doc = try open(url)
        var attrs: [AnyHashable: Any] = stripFirst ? [:] : (doc.documentAttributes ?? [:])
        if !fields.title.isEmpty { attrs[PDFDocumentAttribute.titleAttribute] = fields.title }
        if !fields.author.isEmpty { attrs[PDFDocumentAttribute.authorAttribute] = fields.author }
        var subject = fields.description
        if !fields.copyright.isEmpty {
            subject = subject.isEmpty ? "© \(fields.copyright)" : "\(subject) — © \(fields.copyright)"
        }
        if !subject.isEmpty { attrs[PDFDocumentAttribute.subjectAttribute] = subject }
        if !fields.keywords.isEmpty { attrs[PDFDocumentAttribute.keywordsAttribute] = fields.keywords }
        if let date = fields.date { attrs[PDFDocumentAttribute.creationDateAttribute] = date }
        doc.documentAttributes = attrs
        let out = out ?? OutputNamer.url(for: url, suffix: "tagged")
        guard doc.write(to: out) else { throw Failure.cannotWrite(out.lastPathComponent) }
        return out
    }

    static func readFields(_ url: URL) -> MetadataFields {
        guard let attrs = PDFDocument(url: url)?.documentAttributes else { return MetadataFields() }
        var f = MetadataFields()
        f.title = attrs[PDFDocumentAttribute.titleAttribute] as? String ?? ""
        f.author = attrs[PDFDocumentAttribute.authorAttribute] as? String ?? ""
        f.description = attrs[PDFDocumentAttribute.subjectAttribute] as? String ?? ""
        if let kw = attrs[PDFDocumentAttribute.keywordsAttribute] as? [String] {
            f.keywords = kw
        } else if let kw = attrs[PDFDocumentAttribute.keywordsAttribute] as? String {
            f.keywords = MetadataFields.keywordList(kw)
        }
        f.date = attrs[PDFDocumentAttribute.creationDateAttribute] as? Date
        return f
    }

    // MARK: - Shrink

    enum ShrinkLevel {
        case balanced, small

        var resolution: Int { self == .balanced ? 150 : 96 }
        var quality: Double { self == .balanced ? 0.7 : 0.5 }
    }

    /// Re-saves through a Quartz filter that downsamples and JPEG-compresses
    /// embedded images (the same mechanism as Preview's "Reduce File Size",
    /// with gentler settings). Text and vectors are untouched.
    static func shrink(_ url: URL, level: ShrinkLevel) throws -> URL {
        let doc = try open(url)
        let filterURL = FileManager.default.temporaryDirectory.appendingPathComponent("toolbelt-\(UUID().uuidString).qfilter")
        defer { try? FileManager.default.removeItem(at: filterURL) }
        let plist: [String: Any] = [
            "Domains": ["Applications": true, "Printing": true],
            "FilterType": 1,
            "Name": "Toolbelt Shrink",
            "FilterData": [
                "ColorSettings": [
                    "ImageSettings": [
                        "Compression Quality": level.quality,
                        "ImageCompression": "ImageJPEGCompress",
                        "ImageScaleSettings": [
                            "ImageResolution": level.resolution,
                            "ImageScaleInterpolate": true,
                            "ImageSizeMax": level == .balanced ? 2400 : 1600,
                            "ImageSizeMin": 0,
                        ],
                    ],
                ],
            ],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: filterURL)
        guard let filter = QuartzFilter(url: filterURL) else { throw Failure.cannotWrite("the shrink filter") }

        let out = OutputNamer.url(for: url, suffix: "small")
        let options: [PDFDocumentWriteOption: Any] = [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter]
        guard doc.write(to: out, withOptions: options) else { throw Failure.cannotWrite(out.lastPathComponent) }
        return out
    }
}
