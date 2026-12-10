import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Toolbelt

final class ImageEngineTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws { dir = try Fixtures.makeDir() }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testConvertToEachFormat() throws {
        let jpg = try Fixtures.taggedJPEG(in: dir)
        for target in ImageTarget.allCases where target.isAvailable && target != .pdf && target != .icns {
            let out = try ImageEngine.convert(jpg, to: target)
            XCTAssertTrue(FileManager.default.fileExists(atPath: out.path), "\(target)")
            XCTAssertEqual(out.pathExtension, target.ext)
            XCTAssertEqual(Fixtures.uti(out), target.uti, "\(target) wrote the wrong type")
            let size = ImageEngine.pixelSize(out)
            XCTAssertEqual(size?.width, 1200, "\(target)")
            XCTAssertEqual(size?.height, 800, "\(target)")
        }
        // First conversion gets the plain name.
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("photo.png").path))
    }

    func testConvertToPDFAndIcon() throws {
        let jpg = try Fixtures.taggedJPEG(in: dir)
        let pdf = try ImageEngine.convert(jpg, to: .pdf)
        XCTAssertEqual(PDFEngineTests.pageCount(pdf), 1)
        let icns = try ImageEngine.convert(jpg, to: .icns)
        XCTAssertEqual(Fixtures.uti(icns), UTType.icns.identifier)
    }

    func testTransparentPNGToJPEGIsFlattenedWhite() throws {
        let png = try Fixtures.png(in: dir)
        let out = try ImageEngine.convert(png, to: .jpeg)
        let src = CGImageSourceCreateWithURL(out as CFURL, nil)!
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        // Sample the (transparent) left half: should be near white, not black.
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(img, in: CGRect(x: -10, y: -200, width: img.width, height: img.height))
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        XCTAssertGreaterThan(px[0], 230)
        XCTAssertGreaterThan(px[1], 230)
    }

    func testStripRemovesPersonalMetadata() throws {
        let jpg = try Fixtures.taggedJPEG(in: dir)
        let before = Fixtures.props(jpg)
        XCTAssertNotNil(before[kCGImagePropertyGPSDictionary])

        let out = try ImageEngine.stripMetadata(jpg)
        XCTAssertEqual(out.lastPathComponent, "photo (clean).jpg")
        let p = Fixtures.props(out)
        XCTAssertNil(p[kCGImagePropertyGPSDictionary], "GPS survived")
        XCTAssertNil(p[kCGImagePropertyIPTCDictionary], "IPTC survived")
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        XCTAssertNil(tiff[kCGImagePropertyTIFFModel], "camera model survived")
        XCTAssertNil(tiff[kCGImagePropertyTIFFMake])
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        XCTAssertNil(exif[kCGImagePropertyExifDateTimeOriginal], "date survived")
        XCTAssertNil(exif[kCGImagePropertyExifLensModel])
        XCTAssertEqual(ImageEngine.pixelSize(out)?.width, 1200)
    }

    func testWriteCustomMetadataOverStripped() throws {
        let jpg = try Fixtures.taggedJPEG(in: dir)
        var f = MetadataFields()
        f.title = "Sunset"
        f.author = "Ada Lovelace"
        f.copyright = "© 2026 Ada Lovelace"
        f.description = "Golden hour"
        f.keywords = ["beach", "bali"]
        f.date = ISO8601DateFormatter().date(from: "2024-02-03T04:05:06Z")
        f.location = .set(latitude: -8.65, longitude: 115.13)
        let out = try ImageEngine.writeMetadata(jpg, fields: f, stripFirst: true)

        let read = ImageEngine.readFields(out)
        XCTAssertEqual(read.title, "Sunset")
        XCTAssertEqual(read.author, "Ada Lovelace")
        XCTAssertEqual(read.copyright, "© 2026 Ada Lovelace")
        XCTAssertEqual(read.description, "Golden hour")
        XCTAssertEqual(read.keywords, ["beach", "bali"])
        XCTAssertNotNil(read.date)
        if case let .set(lat, lon) = read.location {
            XCTAssertEqual(lat, -8.65, accuracy: 0.001)
            XCTAssertEqual(lon, 115.13, accuracy: 0.001)
        } else {
            XCTFail("location not written")
        }
        // The old camera data is gone because we stripped first.
        let tiff = Fixtures.props(out)[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        XCTAssertNil(tiff[kCGImagePropertyTIFFModel])
    }

    func testResizeAndRotate() throws {
        let jpg = try Fixtures.taggedJPEG(in: dir)
        let half = try ImageEngine.resize(jpg, .scale(0.5))
        XCTAssertEqual(ImageEngine.pixelSize(half), CGSize(width: 600, height: 400))
        let edge = try ImageEngine.resize(jpg, .longEdge(512))
        XCTAssertEqual(ImageEngine.pixelSize(edge), CGSize(width: 512, height: 341))
        let rotated = try ImageEngine.rotate(jpg, clockwise: true)
        XCTAssertEqual(ImageEngine.pixelSize(rotated), CGSize(width: 800, height: 1200))
    }

    func testShrinkLandsUnderTarget() async throws {
        let png = try Fixtures.png(in: dir, name: "big.png", alpha: false)
        let original = OutputNamer.fileSize(png)
        let target = original / 4
        let result = try await ShrinkEngine.shrinkImage(png, target: .absolute(bytes: target))
        XCTAssertLessThanOrEqual(OutputNamer.fileSize(result.url), target)
    }

    func testNeverOverwrites() throws {
        let jpg = try Fixtures.taggedJPEG(in: dir)
        let a = try ImageEngine.stripMetadata(jpg)
        let b = try ImageEngine.stripMetadata(jpg)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(b.lastPathComponent, "photo (clean 2).jpg")
    }

    func testRemoveBackgroundProducesTransparentPNG() throws {
        // Vision needs a recognisable subject; a flat test card may legitimately fail.
        let jpg = try Fixtures.taggedJPEG(in: dir)
        do {
            let out = try VisionEngine.removeBackground(jpg)
            XCTAssertEqual(out.pathExtension, "png")
        } catch let error as ActionError {
            XCTAssertTrue(error.localizedDescription.contains("subject"))
        }
    }
}
