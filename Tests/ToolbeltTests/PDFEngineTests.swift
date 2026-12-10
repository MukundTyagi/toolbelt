import PDFKit
import XCTest
@testable import Toolbelt

final class PDFEngineTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws { dir = try Fixtures.makeDir() }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    static func pageCount(_ url: URL) -> Int { PDFDocument(url: url)?.pageCount ?? -1 }

    func testImagesToPDF() throws {
        let a = try Fixtures.taggedJPEG(in: dir, name: "a.jpg")
        let b = try Fixtures.png(in: dir, name: "b.png")
        let out = dir.appendingPathComponent("Combined.pdf")
        try PDFEngine.makePDF(fromImages: [a, b], to: out)
        XCTAssertEqual(Self.pageCount(out), 2)
    }

    func testStripMetadata() throws {
        let pdf = try Fixtures.pdf(in: dir)
        XCTAssertEqual(PDFDocument(url: pdf)?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Quarterly Secrets")
        let out = try PDFEngine.stripMetadata(pdf)
        let attrs = PDFDocument(url: out)?.documentAttributes ?? [:]
        for key in [PDFDocumentAttribute.titleAttribute, .authorAttribute, .keywordsAttribute, .subjectAttribute] {
            XCTAssertNil(attrs[key], "\(key.rawValue) survived")
        }
        let creator = attrs[PDFDocumentAttribute.creatorAttribute] as? String
        XCTAssertNotEqual(creator, "Pages")
        XCTAssertEqual(Self.pageCount(out), 2)
    }

    func testWriteMetadata() throws {
        let pdf = try Fixtures.pdf(in: dir)
        var f = MetadataFields()
        f.title = "Public Report"
        f.author = "Toolbelt"
        f.keywords = ["a", "b"]
        f.copyright = "ACME"
        let out = try PDFEngine.writeMetadata(pdf, fields: f, stripFirst: true)
        let read = PDFEngine.readFields(out)
        XCTAssertEqual(read.title, "Public Report")
        XCTAssertEqual(read.author, "Toolbelt")
        XCTAssertEqual(Set(read.keywords), ["a", "b"])
        XCTAssertTrue(read.description.contains("ACME"))
    }

    func testMergeSplitRender() throws {
        let a = try Fixtures.pdf(in: dir, name: "a.pdf", pages: 2)
        let b = try Fixtures.pdf(in: dir, name: "b.pdf", pages: 3)
        let merged = try PDFEngine.merge([b, a])
        XCTAssertEqual(Self.pageCount(merged), 5)
        XCTAssertEqual(merged.lastPathComponent, "Merged.pdf")

        let folder = try PDFEngine.split(merged)
        let parts = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".pdf") }
        XCTAssertEqual(parts.count, 5)

        let pages = try PDFEngine.renderPages(a, format: .png)
        let pngs = try FileManager.default.contentsOfDirectory(atPath: pages.path).filter { $0.hasSuffix(".png") }
        XCTAssertEqual(pngs.count, 2)
        let size = ImageEngine.pixelSize(pages.appendingPathComponent(pngs.sorted()[0]))
        XCTAssertEqual(size?.width ?? 0, 595 * 150 / 72, accuracy: 2)
    }

    func testShrinkMakesImageHeavyPDFSmaller() throws {
        let pdf = try Fixtures.pdf(in: dir, pages: 3)
        let out = try PDFEngine.shrink(pdf, level: .small)
        XCTAssertEqual(Self.pageCount(out), 3)
        XCTAssertLessThan(OutputNamer.fileSize(out), OutputNamer.fileSize(pdf))
    }
}
