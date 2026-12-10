import XCTest
@testable import Toolbelt

final class WheelTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws { dir = try Fixtures.makeDir() }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testSliceIndexFromAngle() {
        XCTAssertEqual(WheelGeometry.index(forAngle: 0, count: 8), 0)
        XCTAssertEqual(WheelGeometry.index(forAngle: 350, count: 8), 0)
        XCTAssertEqual(WheelGeometry.index(forAngle: 23, count: 8), 1)
        XCTAssertEqual(WheelGeometry.index(forAngle: 90, count: 8), 2)
        XCTAssertEqual(WheelGeometry.index(forAngle: 180, count: 4), 2)
        XCTAssertEqual(WheelGeometry.angle(dx: 1, dy: 0), 90, accuracy: 0.001)
        XCTAssertEqual(WheelGeometry.angle(dx: 0, dy: -1), 180, accuracy: 0.001)
        XCTAssertEqual(WheelGeometry.angle(dx: -1, dy: 0), 270, accuracy: 0.001)
    }

    func testChildFanIsCentredOnParent() {
        let angles = WheelGeometry.childAngles(parentAngle: 90, count: 3)
        XCTAssertEqual(angles, [60, 90, 120])
    }

    func testRegistryPerKind() throws {
        let jpg = try Fixtures.taggedJPEG(in: dir)
        let pdf = try Fixtures.pdf(in: dir)
        let txt = dir.appendingPathComponent("notes.md")
        try "# Hi\nSome **text**".write(to: txt, atomically: true, encoding: .utf8)

        let image = ActionRegistry.actions(for: [jpg])
        XCTAssertEqual(image.map(\.id), ["convert", "shrink", "resize", "strip", "edit-meta", "remove-bg", "ocr", "more"])
        XCTAssertLessThanOrEqual(image.count, ActionRegistry.maxSlices)
        XCTAssertTrue(image[0].children.contains { $0.id == "convert.webp" })

        let pdfActions = ActionRegistry.actions(for: [pdf])
        XCTAssertTrue(pdfActions.contains { $0.id == "split" && $0.title == "Split Pages" })
        let two = ActionRegistry.actions(for: [pdf, pdf])
        XCTAssertTrue(two.contains { $0.id == "split" && $0.title == "Merge" })

        let doc = ActionRegistry.actions(for: [txt])
        XCTAssertEqual(doc.first?.id, "to-pdf")

        let hidden = ActionRegistry.actions(for: [jpg], hidden: ["remove-bg", "ocr"])
        XCTAssertFalse(hidden.contains { $0.id == "remove-bg" })
    }

    func testFileKinds() {
        XCTAssertEqual(FileKind.of(URL(fileURLWithPath: "/x/a.HEIC")), .image)
        XCTAssertEqual(FileKind.of(URL(fileURLWithPath: "/x/a.pdf")), .pdf)
        XCTAssertEqual(FileKind.of(URL(fileURLWithPath: "/x/a.mkv")), .video)
        XCTAssertEqual(FileKind.of(URL(fileURLWithPath: "/x/a.mp3")), .audio)
        XCTAssertEqual(FileKind.of(URL(fileURLWithPath: "/x/a.docx")), .document)
    }

    @MainActor
    func testMarkdownToPDF() throws {
        let md = dir.appendingPathComponent("notes.md")
        try String(repeating: "Line of **markdown** text.\n", count: 200).write(to: md, atomically: true, encoding: .utf8)
        let out = try DocEngine.makePDF(md)
        XCTAssertGreaterThanOrEqual(PDFEngineTests.pageCount(out), 2)
    }

    func testZipAndHash() async throws {
        let jpg = try Fixtures.taggedJPEG(in: dir)
        let png = try Fixtures.png(in: dir)
        let zip = try await MiscEngine.zip([jpg, png])
        XCTAssertEqual(zip.lastPathComponent, "Archive.zip")
        XCTAssertGreaterThan(OutputNamer.fileSize(zip), 1000)
        XCTAssertEqual(try MiscEngine.sha256(jpg).count, 64)
    }
}
