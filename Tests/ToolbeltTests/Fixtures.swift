import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import Toolbelt

/// Builds test files at runtime so the repo carries no binary fixtures.
enum Fixtures {
    static func makeDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("toolbelt-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func image(width: Int = 1200, height: Int = 800, alpha: Bool = false) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)!
        if alpha { ctx.clear(CGRect(x: 0, y: 0, width: width, height: height)) }
        // Noisy gradient so lossy encoders have real work to do.
        for y in stride(from: 0, to: height, by: 8) {
            for x in stride(from: 0, to: width, by: 8) {
                let r = CGFloat(x) / CGFloat(width), g = CGFloat(y) / CGFloat(height)
                let n = CGFloat((x * 7919 + y * 104729) % 97) / 97
                ctx.setFillColor(CGColor(red: r, green: g, blue: n, alpha: alpha && x < width / 2 ? 0 : 1))
                ctx.fill(CGRect(x: x, y: y, width: 8, height: 8))
            }
        }
        return ctx.makeImage()!
    }

    /// A JPEG carrying camera, date, GPS and IPTC metadata.
    static func taggedJPEG(in dir: URL, name: String = "photo.jpg") throws -> URL {
        let url = dir.appendingPathComponent(name)
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.95,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Apple",
                kCGImagePropertyTIFFModel: "iPhone 17 Pro",
                kCGImagePropertyTIFFSoftware: "26.1",
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2025:06:01 12:34:56",
                kCGImagePropertyExifLensModel: "Main camera",
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 37.7749, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 122.4194, kCGImagePropertyGPSLongitudeRef: "W",
            ],
            kCGImagePropertyIPTCDictionary: [
                kCGImagePropertyIPTCKeywords: ["secret", "home"],
            ],
        ]
        CGImageDestinationAddImage(dest, image(), props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    static func png(in dir: URL, name: String = "alpha.png", alpha: Bool = true) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try ImageEngine.write(image(width: 600, height: 400, alpha: alpha), properties: [:], type: UTType.png.identifier, to: url)
        return url
    }

    static func pdf(in dir: URL, name: String = "doc.pdf", pages: Int = 2) throws -> URL {
        let doc = PDFDocument()
        for i in 0..<pages {
            let img = NSImage(cgImage: image(width: 1240, height: 1754), size: NSSize(width: 595, height: 842))
            let page = PDFPage(image: img)!
            doc.insert(page, at: i)
        }
        doc.documentAttributes = [
            PDFDocumentAttribute.titleAttribute: "Quarterly Secrets",
            PDFDocumentAttribute.authorAttribute: "Someone",
            PDFDocumentAttribute.creatorAttribute: "Pages",
            PDFDocumentAttribute.keywordsAttribute: ["confidential"],
        ]
        let url = dir.appendingPathComponent(name)
        XCTAssertTrue(doc.write(to: url))
        return url
    }

    static var ffmpeg: URL? { try? FFmpegLocator.url(for: .ffmpeg) }

    /// A 2-second 640×360 H.264 + AAC movie made by ffmpeg.
    static func movie(in dir: URL, name: String = "clip.mov") throws -> URL {
        guard let ffmpeg else { throw XCTSkip("ffmpeg not installed") }
        let url = dir.appendingPathComponent(name)
        let p = Process()
        p.executableURL = ffmpeg
        p.arguments = ["-hide_banner", "-loglevel", "error", "-y",
                       "-f", "lavfi", "-i", "testsrc=size=640x360:rate=30:duration=2",
                       "-f", "lavfi", "-i", "sine=frequency=440:duration=2",
                       "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest",
                       "-metadata", "title=Holiday", url.path]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        return url
    }

    static func audio(in dir: URL, name: String = "tone.m4a") throws -> URL {
        guard let ffmpeg else { throw XCTSkip("ffmpeg not installed") }
        let url = dir.appendingPathComponent(name)
        let p = Process()
        p.executableURL = ffmpeg
        p.arguments = ["-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=330:duration=3",
                       "-c:a", "aac", "-b:a", "256k", "-metadata", "artist=Band", url.path]
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        return url
    }

    static func props(_ url: URL) -> [CFString: Any] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [:] }
        return CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
    }

    static func uti(_ url: URL) -> String? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceGetType(src) as String?
    }
}
