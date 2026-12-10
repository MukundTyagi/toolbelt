import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Output formats the image "Convert" ring offers.
enum ImageTarget: String, CaseIterable {
    case png, jpeg, heic, webp, avif, tiff, gif, bmp, pdf, icns

    var title: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .webp: return "WebP"
        case .avif: return "AVIF"
        case .tiff: return "TIFF"
        case .gif: return "GIF"
        case .bmp: return "BMP"
        case .pdf: return "PDF"
        case .icns: return "Icon"
        }
    }

    var ext: String {
        switch self {
        case .jpeg: return "jpg"
        default: return rawValue
        }
    }

    var uti: String {
        switch self {
        case .png: return UTType.png.identifier
        case .jpeg: return UTType.jpeg.identifier
        case .heic: return "public.heic"
        case .webp: return "org.webmproject.webp"
        case .avif: return "public.avif"
        case .tiff: return UTType.tiff.identifier
        case .gif: return UTType.gif.identifier
        case .bmp: return UTType.bmp.identifier
        case .pdf: return UTType.pdf.identifier
        case .icns: return UTType.icns.identifier
        }
    }

    var keepsAlpha: Bool { !(self == .jpeg || self == .bmp) }

    /// Whether this Mac can write the format (WebP goes through libwebp).
    var isAvailable: Bool {
        switch self {
        case .webp, .pdf: return true
        default: return ImageEngine.writableTypes.contains(uti)
        }
    }

    static func matching(_ url: URL) -> ImageTarget? {
        let ext = url.pathExtension.lowercased()
        if ext == "jpeg" || ext == "jpg" { return .jpeg }
        if ext == "tif" { return .tiff }
        if ext == "heif" { return .heic }
        return ImageTarget(rawValue: ext)
    }
}

enum ImageEngine {
    static let writableTypes: Set<String> = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])

    enum Failure: LocalizedError {
        case unreadable(URL)
        case cannotWrite(String)

        var errorDescription: String? {
            switch self {
            case let .unreadable(url): return "Couldn't read \(url.lastPathComponent) as an image."
            case let .cannotWrite(what): return "Couldn't write \(what)."
            }
        }
    }

    // MARK: - Reading

    static func source(_ url: URL) throws -> CGImageSource {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) > 0 else { throw Failure.unreadable(url) }
        return src
    }

    static func properties(_ src: CGImageSource) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
    }

    static func pixelSize(_ url: URL) -> CGSize? {
        guard let src = try? source(url) else { return nil }
        let p = properties(src)
        guard let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let o = p[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(o) ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// The image with EXIF orientation applied, optionally capped in size.
    static func orientedImage(_ src: CGImageSource, maxPixel: Int? = nil) throws -> CGImage {
        let p = properties(src)
        let w = p[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = p[kCGImagePropertyPixelHeight] as? Int ?? 0
        let limit = maxPixel ?? max(w, h)
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, limit),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            throw Failure.cannotWrite("the resized image")
        }
        return image
    }

    // MARK: - Convert

    static func convert(_ url: URL, to target: ImageTarget, quality: Double = 0.9) throws -> URL {
        let out = OutputNamer.url(for: url, suffix: "converted", ext: target.ext, preferPlainName: true)
        switch target {
        case .pdf:
            try PDFEngine.makePDF(fromImages: [url], to: out)
            return out
        case .webp:
            let image = try orientedImage(try source(url))
            try WebPEncoder.write(image, to: out, quality: quality)
            return out
        case .icns:
            try writeICNS(from: url, to: out)
            return out
        default:
            break
        }

        let src = try source(url)
        var props = properties(src)
        var image: CGImage
        guard let first = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw Failure.unreadable(url) }
        image = first
        if !target.keepsAlpha, hasAlpha(image) {
            image = try flatten(image)
        }
        // Keep the original's metadata (that's what "convert" means); quality applies to lossy targets.
        props[kCGImageDestinationLossyCompressionQuality] = quality
        try write(image, properties: props, type: target.uti, to: out)
        return out
    }

    /// Images joined into one animated/static file isn't needed; this writes one frame.
    static func write(_ image: CGImage, properties: [CFString: Any], type: String, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil) else {
            throw Failure.cannotWrite(url.lastPathComponent)
        }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure.cannotWrite(url.lastPathComponent) }
    }

    static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    /// Composites onto white so transparent areas don't turn black in JPEG/BMP.
    static func flatten(_ image: CGImage) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw Failure.cannotWrite("a flattened image")
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let out = ctx.makeImage() else { throw Failure.cannotWrite("a flattened image") }
        return out
    }

    private static func writeICNS(from url: URL, to out: URL) throws {
        let src = try source(url)
        let base = try orientedImage(src, maxPixel: 1024)
        let square = try squared(base, side: 1024)
        let sizes = [16, 32, 64, 128, 256, 512, 1024]
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.icns.identifier as CFString, sizes.count, nil) else {
            throw Failure.cannotWrite("an icon")
        }
        for s in sizes {
            CGImageDestinationAddImage(dest, try squared(square, side: s), nil)
        }
        guard CGImageDestinationFinalize(dest) else { throw Failure.cannotWrite("an icon") }
    }

    /// Fits the image inside a transparent square canvas.
    private static func squared(_ image: CGImage, side: Int) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Failure.cannotWrite("an icon")
        }
        ctx.interpolationQuality = .high
        let scale = min(CGFloat(side) / CGFloat(image.width), CGFloat(side) / CGFloat(image.height))
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        ctx.draw(image, in: CGRect(x: (CGFloat(side) - w) / 2, y: (CGFloat(side) - h) / 2, width: w, height: h))
        guard let out = ctx.makeImage() else { throw Failure.cannotWrite("an icon") }
        return out
    }

    // MARK: - Resize / rotate

    enum ResizeSpec {
        case scale(Double)
        case longEdge(Int)
    }

    static func resize(_ url: URL, _ spec: ResizeSpec) throws -> URL {
        let src = try source(url)
        guard let size = pixelSize(url) else { throw Failure.unreadable(url) }
        let currentLong = Int(max(size.width, size.height))
        let target: Int
        switch spec {
        case let .scale(f): target = max(1, Int((Double(currentLong) * f).rounded()))
        case let .longEdge(n): target = min(n, currentLong)
        }
        let image = try orientedImage(src, maxPixel: target)
        let out = OutputNamer.url(for: url, suffix: "\(image.width)×\(image.height)")
        try writeSameFormat(image, like: url, source: src, to: out)
        return out
    }

    static func rotate(_ url: URL, clockwise: Bool) throws -> URL {
        let src = try source(url)
        let image = try orientedImage(src)
        let w = image.width, h = image.height
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: h, height: w, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Failure.cannotWrite("the rotated image")
        }
        if clockwise {
            ctx.translateBy(x: 0, y: CGFloat(w))
            ctx.rotate(by: -.pi / 2)
        } else {
            ctx.translateBy(x: CGFloat(h), y: 0)
            ctx.rotate(by: .pi / 2)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let rotated = ctx.makeImage() else { throw Failure.cannotWrite("the rotated image") }
        let out = OutputNamer.url(for: url, suffix: "rotated")
        try writeSameFormat(rotated, like: url, source: src, to: out)
        return out
    }

    /// Writes pixels that already have orientation applied, keeping the
    /// source's metadata but resetting orientation and dimensions.
    private static func writeSameFormat(_ image: CGImage, like url: URL, source src: CGImageSource, to out: URL) throws {
        if ImageTarget.matching(url) == .webp {
            try WebPEncoder.write(image, to: out, quality: 0.9)
            return
        }
        var props = properties(src)
        props[kCGImagePropertyOrientation] = 1
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            props[kCGImagePropertyTIFFDictionary] = tiff
        }
        props.removeValue(forKey: kCGImagePropertyPixelWidth)
        props.removeValue(forKey: kCGImagePropertyPixelHeight)
        if var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = image.width
            exif[kCGImagePropertyExifPixelYDimension] = image.height
            props[kCGImagePropertyExifDictionary] = exif
        }
        props[kCGImageDestinationLossyCompressionQuality] = 0.92
        var type = CGImageSourceGetType(src) as String? ?? UTType.png.identifier
        if !writableTypes.contains(type) { type = UTType.png.identifier }
        var pixels = image
        if (type == UTType.jpeg.identifier || type == UTType.bmp.identifier), hasAlpha(image) {
            pixels = try flatten(image)
        }
        try write(pixels, properties: props, type: type, to: out)
    }

    // MARK: - Metadata

    /// Metadata containing only the orientation tag, so stripping everything
    /// else doesn't make photos appear sideways.
    private static func orientationOnlyMetadata(_ src: CGImageSource) -> CGMutableImageMetadata {
        let meta = CGImageMetadataCreateMutable()
        let o = properties(src)[kCGImagePropertyOrientation] as? Int ?? 1
        if o != 1 {
            CGImageMetadataSetValueMatchingImageProperty(meta, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, o as CFNumber)
        }
        return meta
    }

    /// Removes EXIF, GPS, IPTC, XMP, maker notes and comments. Lossless for
    /// JPEG/PNG/TIFF/HEIC (the image data is copied, not re-encoded).
    static func stripMetadata(_ url: URL) throws -> URL {
        let out = OutputNamer.url(for: url, suffix: "clean")
        let src = try source(url)
        if ImageTarget.matching(url) == .webp {
            try WebPEncoder.write(try orientedImage(src), to: out, quality: 0.95)
            return out
        }
        try writeMetadata(src: src, meta: orientationOnlyMetadata(src), excludeGPS: true, to: out)
        return out
    }

    /// Writes `fields` on top of either the existing metadata or a clean slate.
    static func writeMetadata(_ url: URL, fields: MetadataFields, stripFirst: Bool, to out: URL? = nil) throws -> URL {
        let out = out ?? OutputNamer.url(for: url, suffix: "tagged")
        let src = try source(url)
        let meta: CGMutableImageMetadata
        if stripFirst {
            meta = orientationOnlyMetadata(src)
        } else if let existing = CGImageSourceCopyMetadataAtIndex(src, 0, nil),
                  let copy = CGImageMetadataCreateMutableCopy(existing) {
            meta = copy
        } else {
            meta = CGImageMetadataCreateMutable()
        }

        func set(_ dict: CFString, _ key: CFString, _ value: CFTypeRef) {
            CGImageMetadataSetValueMatchingImageProperty(meta, dict, key, value)
        }
        if !fields.title.isEmpty {
            set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCObjectName, fields.title as CFString)
        }
        if !fields.author.isEmpty {
            // TIFF Artist and IPTC By-line both map to XMP dc:creator; setting both
            // makes ImageIO drop one, so write the IPTC form (it round-trips).
            set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCByline, [fields.author] as CFArray)
        }
        if !fields.copyright.isEmpty {
            set(kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFCopyright, fields.copyright as CFString)
            set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCCopyrightNotice, fields.copyright as CFString)
        }
        if !fields.description.isEmpty {
            set(kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFImageDescription, fields.description as CFString)
            set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCCaptionAbstract, fields.description as CFString)
        }
        if !fields.keywords.isEmpty {
            set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCKeywords, fields.keywords as CFArray)
        }
        if let date = fields.date {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy:MM:dd HH:mm:ss"
            let s = f.string(from: date) as CFString
            set(kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal, s)
            set(kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeDigitized, s)
            set(kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFDateTime, s)
        }
        var excludeGPS = false
        switch fields.location {
        case .keep: break
        case .clear: excludeGPS = true
        case let .set(lat, lon):
            set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLatitude, abs(lat) as CFNumber)
            set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLatitudeRef, (lat >= 0 ? "N" : "S") as CFString)
            set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLongitude, abs(lon) as CFNumber)
            set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLongitudeRef, (lon >= 0 ? "E" : "W") as CFString)
        }
        try writeMetadata(src: src, meta: meta, excludeGPS: excludeGPS, to: out)
        return out
    }

    /// Copies the image data with `meta` as its complete metadata. Falls back to
    /// a high-quality re-encode for formats ImageIO can't copy losslessly.
    private static func writeMetadata(src: CGImageSource, meta: CGImageMetadata, excludeGPS: Bool, to out: URL) throws {
        let type = (CGImageSourceGetType(src) as String?) ?? UTType.png.identifier
        let writeType = writableTypes.contains(type) ? type : UTType.png.identifier
        let count = CGImageSourceGetCount(src)

        if writeType == type, let dest = CGImageDestinationCreateWithURL(out as CFURL, type as CFString, count, nil) {
            var opts: [CFString: Any] = [
                kCGImageDestinationMetadata: meta,
                kCGImageDestinationMergeMetadata: false,
            ]
            if excludeGPS { opts[kCGImageMetadataShouldExcludeGPS] = true }
            var error: Unmanaged<CFError>?
            if CGImageDestinationCopyImageSource(dest, src, opts as CFDictionary, &error) {
                return
            }
            try? FileManager.default.removeItem(at: out)
        }

        // Re-encode path: write pixels with only the metadata we were given.
        guard let dest = CGImageDestinationCreateWithURL(out as CFURL, writeType as CFString, 1, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw Failure.cannotWrite(out.lastPathComponent)
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
        CGImageDestinationAddImageAndMetadata(dest, image, meta, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure.cannotWrite(out.lastPathComponent) }
    }

    /// Current values, to pre-fill the metadata editor.
    static func readFields(_ url: URL) -> MetadataFields {
        guard let src = try? source(url) else { return MetadataFields() }
        let p = properties(src)
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let iptc = p[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let gps = p[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
        var f = MetadataFields()
        f.title = iptc[kCGImagePropertyIPTCObjectName] as? String ?? ""
        f.author = tiff[kCGImagePropertyTIFFArtist] as? String ?? (iptc[kCGImagePropertyIPTCByline] as? [String])?.first ?? ""
        f.copyright = tiff[kCGImagePropertyTIFFCopyright] as? String ?? iptc[kCGImagePropertyIPTCCopyrightNotice] as? String ?? ""
        f.description = tiff[kCGImagePropertyTIFFImageDescription] as? String ?? iptc[kCGImagePropertyIPTCCaptionAbstract] as? String ?? ""
        f.keywords = iptc[kCGImagePropertyIPTCKeywords] as? [String] ?? []
        if let s = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy:MM:dd HH:mm:ss"
            f.date = df.date(from: s)
        }
        if let lat = gps[kCGImagePropertyGPSLatitude] as? Double, let lon = gps[kCGImagePropertyGPSLongitude] as? Double {
            let la = (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -lat : lat
            let lo = (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -lon : lon
            f.location = .set(latitude: la, longitude: lo)
        }
        return f
    }

    /// A short "what's in here" summary for the wheel centre / editor.
    static func metadataSummary(_ url: URL) -> [String] {
        guard let src = try? source(url) else { return [] }
        let p = properties(src)
        var lines: [String] = []
        if p[kCGImagePropertyGPSDictionary] != nil { lines.append("GPS location") }
        if let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any], !exif.isEmpty { lines.append("EXIF") }
        if let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any], tiff[kCGImagePropertyTIFFModel] != nil {
            lines.append("Camera model")
        }
        if p[kCGImagePropertyIPTCDictionary] != nil { lines.append("IPTC") }
        return lines
    }
}
