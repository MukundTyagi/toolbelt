import ImageIO
import XCTest
@testable import Toolbelt

final class InPlaceArchiveTests: XCTestCase {
    // MARK: - In place

    func testStripEditsTheSameFileAndUndoRestores() throws {
        let dir = try Fixtures.makeDir()
        let original = try Fixtures.taggedJPEG(in: dir)
        let originalBytes = try Data(contentsOf: original)

        let output = try ImageEngine.stripMetadata(original)
        let (finals, changes, _) = ActionRunner.place([output], for: [original], mode: .edit, inPlace: true, removeConverted: false)

        XCTAssertEqual(finals.map(\.standardizedFileURL), [original.standardizedFileURL])
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path), "no copy left beside the original")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names, ["photo.jpg"])
        let props = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(original as CFURL, nil)!, 0, nil) as? [CFString: Any]
        let gps = props?[kCGImagePropertyGPSDictionary]
        XCTAssertNil(gps)

        try InPlace.undo(changes)
        let restored = try Data(contentsOf: original)
        XCTAssertEqual(restored, originalBytes)
    }

    func testCopyModeKeepsOriginal() throws {
        let dir = try Fixtures.makeDir()
        let original = try Fixtures.taggedJPEG(in: dir)
        let output = try ImageEngine.stripMetadata(original)
        let (finals, changes, _) = ActionRunner.place([output], for: [original], mode: .edit, inPlace: false, removeConverted: false)
        XCTAssertEqual(finals, [output])
        XCTAssertTrue(changes.isEmpty)
        let count = try FileManager.default.contentsOfDirectory(atPath: dir.path).count
        XCTAssertEqual(count, 2)
    }

    func testFormatChangingEditTakesOriginalName() throws {
        let dir = try Fixtures.makeDir()
        let original = try Fixtures.taggedJPEG(in: dir)
        let png = try ImageEngine.convert(original, to: .png)
        // Pretend an edit had to switch format (as shrink can).
        let (finals, changes, _) = ActionRunner.place([png], for: [original], mode: .edit, inPlace: true, removeConverted: false)
        XCTAssertEqual(finals[0].lastPathComponent, "photo.png")
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))

        try InPlace.undo(changes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: finals[0].path))
    }

    func testConvertKeepsOriginalUnlessAsked() throws {
        let dir = try Fixtures.makeDir()
        let original = try Fixtures.taggedJPEG(in: dir)
        let png = try ImageEngine.convert(original, to: .png)
        let kept = ActionRunner.place([png], for: [original], mode: .convert, inPlace: true, removeConverted: false)
        XCTAssertTrue(kept.1.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))

        let removed = ActionRunner.place([png], for: [original], mode: .convert, inPlace: true, removeConverted: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
        try InPlace.undo(removed.1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    }

    // MARK: - Archives

    private func run(_ tool: String, _ args: [String], in dir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.currentDirectoryURL = dir
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "\(tool) \(args)")
    }

    private func makeTree(in dir: URL) throws -> URL {
        let src = dir.appendingPathComponent("stuff", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try "one".write(to: src.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "two".write(to: src.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        return src
    }

    func testUnzipSingleFolderLandsAsIs() async throws {
        let dir = try Fixtures.makeDir()
        _ = try makeTree(in: dir)
        try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", "stuff", "stuff.zip"], in: dir)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("stuff"))

        let zip = dir.appendingPathComponent("stuff.zip")
        XCTAssertEqual(FileKind.of(zip), .archive)
        let out = try await ArchiveEngine.extract(zip)
        XCTAssertEqual(out.lastPathComponent, "stuff")
        let text = try String(contentsOf: out.appendingPathComponent("a.txt"), encoding: .utf8)
        XCTAssertEqual(text, "one")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".toolbelt") }
        XCTAssertTrue(leftovers.isEmpty)

        // A second unzip doesn't overwrite.
        let again = try await ArchiveEngine.extract(zip)
        XCTAssertEqual(again.lastPathComponent, "stuff 2")
    }

    func testTarGzLooseFilesGetAFolder() async throws {
        let dir = try Fixtures.makeDir()
        let src = try makeTree(in: dir)
        try run("/usr/bin/tar", ["-czf", "../loose.tar.gz", "a.txt", "b.txt"], in: src)
        let out = try await ArchiveEngine.extract(dir.appendingPathComponent("loose.tar.gz"))
        XCTAssertEqual(out.lastPathComponent, "loose")
        let names = try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
        XCTAssertEqual(names, ["a.txt", "b.txt"])
    }

    func testSevenZipAndGzipSingleFile() async throws {
        let dir = try Fixtures.makeDir()
        let src = try makeTree(in: dir)
        try run("/usr/bin/tar", ["-cf", "../pack.7z", "--format", "7zip", "a.txt"], in: src)
        let seven = try await ArchiveEngine.extract(dir.appendingPathComponent("pack.7z"))
        XCTAssertEqual(seven.lastPathComponent, "a.txt")

        try run("/usr/bin/gzip", ["-k", "b.txt"], in: src)
        let gz = src.appendingPathComponent("b.txt.gz")
        let out = try await ArchiveEngine.extract(gz, into: dir)
        XCTAssertEqual(out.lastPathComponent, "b.txt")
        let text = try String(contentsOf: out, encoding: .utf8)
        XCTAssertEqual(text, "two")
    }

    func testPasswordZip() async throws {
        let dir = try Fixtures.makeDir()
        let src = try makeTree(in: dir)
        try run("/usr/bin/zip", ["-q", "-P", "secret", "../locked.zip", "a.txt"], in: src)
        let zip = dir.appendingPathComponent("locked.zip")
        let encrypted = await ArchiveEngine.isEncryptedZip(zip)
        XCTAssertTrue(encrypted)

        do {
            _ = try await ArchiveEngine.extract(zip)
            XCTFail("should need a password")
        } catch ArchiveEngine.Failure.needsPassword {}

        do {
            _ = try await ArchiveEngine.extract(zip, password: "nope")
            XCTFail("wrong password accepted")
        } catch ArchiveEngine.Failure.wrongPassword {}

        let out = try await ArchiveEngine.extract(zip, password: "secret")
        XCTAssertEqual(out.lastPathComponent, "a.txt")
    }

    func testArchiveWheelAndList() async throws {
        let dir = try Fixtures.makeDir()
        _ = try makeTree(in: dir)
        try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", "stuff", "stuff.zip"], in: dir)
        let zip = dir.appendingPathComponent("stuff.zip")
        let ids = ActionRegistry.actions(for: [zip]).map(\.id)
        XCTAssertEqual(Array(ids.prefix(4)), ["unzip", "unzip-trash", "unzip-to", "unzip-list"])
        let listing = try await ArchiveEngine.list(zip)
        XCTAssertTrue(listing.contains("stuff/a.txt"))
    }

    // MARK: - Batches

    func testBatchKeepsGoingPastABadFile() async throws {
        let dir = try Fixtures.makeDir()
        let good = try Fixtures.taggedJPEG(in: dir)
        let bad = dir.appendingPathComponent("broken.jpg")
        try "not an image".write(to: bad, atomically: true, encoding: .utf8)
        let strip = try XCTUnwrap(ActionRegistry.actions(for: [good, bad]).first { $0.id == "strip" })
        let outcome = try await strip.run!([good, bad])
        guard case let .files(outputs, _, sources, failures) = outcome else { return XCTFail("expected files") }
        XCTAssertEqual(outputs.count, 1)
        XCTAssertEqual(sources, [good])
        XCTAssertEqual(failures.count, 1)
        XCTAssertTrue(failures[0].hasPrefix("broken.jpg"))
    }

    func testAllFailingStillThrows() async throws {
        let dir = try Fixtures.makeDir()
        let bad = dir.appendingPathComponent("broken.jpg")
        try "not an image".write(to: bad, atomically: true, encoding: .utf8)
        let strip = try XCTUnwrap(ActionRegistry.actions(for: [bad]).first { $0.id == "strip" })
        do {
            _ = try await strip.run!([bad])
            XCTFail("should throw")
        } catch {}
    }

    func testUnzipLeavesNoStagingOnFailure() async throws {
        let dir = try Fixtures.makeDir()
        let fake = dir.appendingPathComponent("fake.zip")
        try "definitely not a zip".write(to: fake, atomically: true, encoding: .utf8)
        do {
            _ = try await ArchiveEngine.extract(fake)
            XCTFail("should fail")
        } catch {}
        let hidden = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".toolbelt") }
        XCTAssertTrue(hidden.isEmpty)
    }
}
