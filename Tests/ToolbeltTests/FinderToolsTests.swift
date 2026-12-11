import CryptoKit
import XCTest
@testable import Toolbelt

/// The Finder Tools transfer engine: copies, moves, checksums, naming,
/// pause/cancel, Compress, and carrying on after a drive is ejected mid-copy.
final class FinderToolsTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = try Fixtures.makeDir()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: - Helpers

    private func write(_ name: String, bytes: Int, in folder: URL? = nil, seed: UInt8 = 7) throws -> URL {
        let url = (folder ?? dir).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data(count: bytes)
        data.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            var x = UInt32(seed) &* 2654435761
            for i in 0..<bytes {
                x ^= x << 13; x ^= x >> 17; x ^= x << 5
                p[i] = UInt8(truncatingIfNeeded: x)
            }
        }
        try data.write(to: url)
        return url
    }

    private func sha(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    private func run(_ request: TransferRequest, control: TransferControl = TransferControl(), box: SnapshotBox = SnapshotBox()) throws -> TransferOutcome {
        try CopyOperation(request: request, control: control, box: box).run()
    }

    /// A small APFS disk image, so copies cross volumes and take the chunked path.
    private final class DiskImage {
        let image: URL
        let name: String
        var mount: URL { URL(fileURLWithPath: "/Volumes/\(name)") }

        init(in dir: URL, megabytes: Int) throws {
            // A sandboxed process can't mount disk images.
            if Sandbox.isActive { throw XCTSkip("Disk images can't be mounted from the App Sandbox") }
            name = "TBTest\(Int.random(in: 1000...9999))"
            image = dir.appendingPathComponent("\(name).dmg")
            try Self.hdiutil(["create", "-size", "\(megabytes)m", "-fs", "APFS", "-volname", name, image.path])
            try attach()
        }

        func attach() throws { try Self.hdiutil(["attach", "-nobrowse", image.path]) }
        func detach() throws { try Self.hdiutil(["detach", "-force", mount.path]) }

        @discardableResult
        static func hdiutil(_ args: [String]) throws -> String {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = args
            let out = Pipe()
            p.standardOutput = out
            p.standardError = out
            try p.run()
            p.waitUntilExit()
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            guard p.terminationStatus == 0 else { throw NSError(domain: "hdiutil", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: text]) }
            return text
        }

        deinit { try? detach() }
    }

    // MARK: - Same volume

    func testSameVolumeCopyClonesTreeWithMetadata() throws {
        let src = dir.appendingPathComponent("Project", isDirectory: true)
        let a = try write("a.bin", bytes: 300_000, in: src)
        _ = try write("sub/b.txt", bytes: 1_000, in: src)
        try FileManager.default.createSymbolicLink(at: src.appendingPathComponent("link"), withDestinationURL: a)
        let dest = dir.appendingPathComponent("Dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let out = try run(TransferRequest(kind: .copy, sources: [src], destination: dest, verify: true))
        XCTAssertEqual(out.created.map(\.lastPathComponent), ["Project"])
        let copy = dest.appendingPathComponent("Project")
        XCTAssertEqual(try sha(copy.appendingPathComponent("a.bin")), try sha(a))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.appendingPathComponent("sub/b.txt").path))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: copy.appendingPathComponent("link").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path), "copy keeps the original")
    }

    func testDuplicateIntoSameFolderUsesCopyName() throws {
        let a = try write("Report.pdf", bytes: 2_000)
        _ = try run(TransferRequest(kind: .copy, sources: [a], destination: dir, verify: false))
        _ = try run(TransferRequest(kind: .copy, sources: [a], destination: dir, verify: false))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Report copy.pdf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Report copy 2.pdf").path))
    }

    func testConflictChoices() throws {
        let src = dir.appendingPathComponent("src", isDirectory: true)
        let dest = dir.appendingPathComponent("dest", isDirectory: true)
        let a = try write("a.txt", bytes: 10, in: src, seed: 1)
        let b = try write("b.txt", bytes: 10, in: src, seed: 2)
        let c = try write("c.txt", bytes: 10, in: src, seed: 3)
        for name in ["a.txt", "b.txt", "c.txt"] { _ = try write(name, bytes: 5, in: dest, seed: 9) }
        let out = try run(TransferRequest(kind: .copy, sources: [a, b, c], destination: dest, verify: false,
                                          conflicts: [a.path: .keepBoth, b.path: .replace, c.path: .skip]))
        XCTAssertEqual(out.skipped, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("a 2.txt").path))
        XCTAssertEqual(try sha(dest.appendingPathComponent("b.txt")), try sha(b), "replaced")
        XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("c.txt")).count, 5, "skipped one untouched")
    }

    func testSameVolumeMoveIsRename() throws {
        let a = try write("move-me.bin", bytes: 50_000)
        let dest = dir.appendingPathComponent("into", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let hash = try sha(a)
        _ = try run(TransferRequest(kind: .move, sources: [a], destination: dest, verify: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
        XCTAssertEqual(try sha(dest.appendingPathComponent("move-me.bin")), hash)
    }

    func testRefusesCopyIntoItself() throws {
        let folder = dir.appendingPathComponent("Box", isDirectory: true)
        let inner = folder.appendingPathComponent("Inner", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        XCTAssertThrowsError(try run(TransferRequest(kind: .copy, sources: [folder], destination: inner, verify: false)))
    }

    // MARK: - Across volumes (disk image)

    func testCrossVolumeCopyAndMoveAreVerified() throws {
        let image = try DiskImage(in: dir, megabytes: 120)
        defer { withExtendedLifetime(image) {} }
        let src = dir.appendingPathComponent("Album", isDirectory: true)
        let big = try write("big.bin", bytes: 20_000_000, in: src)
        let small = try write("notes/small.txt", bytes: 500, in: src)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: small.path)
        let created = Date(timeIntervalSince1970: 1_500_000_000)
        try FileManager.default.setAttributes([.creationDate: created, .modificationDate: created], ofItemAtPath: big.path)

        let box = SnapshotBox()
        _ = try run(TransferRequest(kind: .copy, sources: [src], destination: image.mount, verify: true), box: box)
        let copy = image.mount.appendingPathComponent("Album")
        XCTAssertEqual(try sha(copy.appendingPathComponent("big.bin")), try sha(big))
        let attrs = try FileManager.default.attributesOfItem(atPath: copy.appendingPathComponent("notes/small.txt").path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        let bigAttrs = try FileManager.default.attributesOfItem(atPath: copy.appendingPathComponent("big.bin").path)
        XCTAssertEqual((bigAttrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0, created.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual((bigAttrs[.creationDate] as? Date)?.timeIntervalSince1970 ?? 0, created.timeIntervalSince1970, accuracy: 1)
        let snap = box.read()
        XCTAssertEqual(snap.copiedBytes, snap.totalBytes)
        XCTAssertEqual(snap.verifiedBytes, snap.totalBytes)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: copy.path).filter { $0.hasPrefix(".toolbelt-partial") }
        XCTAssertTrue(leftovers.isEmpty)

        // Move it back: copies, checks, then removes the original on the drive.
        let back = dir.appendingPathComponent("Back", isDirectory: true)
        try FileManager.default.createDirectory(at: back, withIntermediateDirectories: true)
        _ = try run(TransferRequest(kind: .move, sources: [copy], destination: back, verify: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertEqual(try sha(back.appendingPathComponent("Album/big.bin")), try sha(big))
    }

    func testCancelLeavesNoHalfFile() throws {
        let image = try DiskImage(in: dir, megabytes: 200)
        defer { withExtendedLifetime(image) {} }
        let big = try write("huge.bin", bytes: 120_000_000)
        let control = TransferControl()
        let box = SnapshotBox()
        let done = expectation(description: "stopped")
        var thrown: Error?
        Thread {
            do { _ = try CopyOperation(request: TransferRequest(kind: .copy, sources: [big], destination: image.mount, verify: false),
                                       control: control, box: box).run() } catch { thrown = error }
            done.fulfill()
        }.start()
        // Pause once it's under way, check it really stopped, then cancel.
        while box.read().copiedBytes < 16_000_000 { usleep(2_000) }
        control.pause()
        usleep(300_000)
        let held = box.read().copiedBytes
        usleep(300_000)
        XCTAssertEqual(box.read().copiedBytes, held, "paused transfers don't move")
        control.cancel()
        wait(for: [done], timeout: 20)
        XCTAssertTrue(thrown is CancellationError)
        let names = try FileManager.default.contentsOfDirectory(atPath: image.mount.path)
        XCTAssertFalse(names.contains { $0.hasPrefix(".toolbelt-partial") || $0 == "huge.bin" }, "\(names)")
    }

    func testCarriesOnAfterDriveIsEjected() throws {
        let image = try DiskImage(in: dir, megabytes: 300)
        defer { withExtendedLifetime(image) {} }
        let big = try write("movie.bin", bytes: 200_000_000)
        let control = TransferControl()
        let box = SnapshotBox()
        let done = expectation(description: "finished")
        var thrown: Error?
        Thread {
            do { _ = try CopyOperation(request: TransferRequest(kind: .copy, sources: [big], destination: image.mount, verify: true),
                                       control: control, box: box).run() } catch { thrown = error }
            done.fulfill()
        }.start()

        // Hold it part-way, pull the drive, then let it try again.
        while box.read().copiedBytes < 90_000_000 { usleep(2_000) }
        control.pause()
        try image.detach()
        control.resume()
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if case .waitingForVolume = box.read().phase { break }
            usleep(50_000)
        }
        guard case .waitingForVolume(let name) = box.read().phase else {
            return XCTFail("expected to wait for the drive, got \(box.read().phase); error \(String(describing: thrown))")
        }
        XCTAssertEqual(name, image.name)

        try image.attach()
        wait(for: [done], timeout: 120)
        XCTAssertNil(thrown, "\(String(describing: thrown))")
        XCTAssertEqual(try sha(image.mount.appendingPathComponent("movie.bin")), try sha(big))
    }

    // MARK: - Compress

    func testCompressMatchesFinderLayout() throws {
        let folder = dir.appendingPathComponent("Site", isDirectory: true)
        _ = try write("index.html", bytes: 4_000, in: folder)
        let one = try write("one.txt", bytes: 100)
        let two = try write("two.txt", bytes: 100)

        let box = SnapshotBox()
        let zip = try CompressOperation(sources: [folder], control: TransferControl(), box: box)
            .run(output: CompressOperation.outputURL(for: [folder]))
        XCTAssertEqual(zip.lastPathComponent, "Site.zip")
        XCTAssertEqual(box.read().copiedBytes, box.read().totalBytes)
        let siteEntries = try runTool(["/usr/bin/zipinfo", "-1", zip.path]).split(separator: "\n").filter { !$0.hasPrefix("__MACOSX") }
        XCTAssertTrue(siteEntries.contains("Site/index.html"), "\(siteEntries)")

        let file = try CompressOperation(sources: [one], control: TransferControl(), box: SnapshotBox())
            .run(output: CompressOperation.outputURL(for: [one]))
        XCTAssertEqual(file.lastPathComponent, "one.txt.zip")
        XCTAssertEqual(try runTool(["/usr/bin/zipinfo", "-1", file.path]).split(separator: "\n").filter { !$0.hasPrefix("__MACOSX") }, ["one.txt"])
        try FileManager.default.removeItem(at: file)

        let archive = try CompressOperation(sources: [one, two], control: TransferControl(), box: SnapshotBox())
            .run(output: CompressOperation.outputURL(for: [one, two]))
        XCTAssertEqual(archive.lastPathComponent, "Archive.zip")
        let listing = try runTool(["/usr/bin/zipinfo", "-1", archive.path])
        // Like Finder's, extended attributes ride along in __MACOSX.
        let entries = Set(listing.split(separator: "\n").map(String.init).filter { !$0.hasPrefix("__MACOSX") })
        XCTAssertEqual(entries, ["one.txt", "two.txt"])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix(".toolbelt-partial") })
    }

    // MARK: - File Wheel

    func testWheelOffersFinderTools() throws {
        let file = try write("clip.bin", bytes: 10)
        let folder = dir.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // Plain files and folders get them on the top ring.
        let fileIDs = ActionRegistry.actions(for: [file]).map(\.id)
        XCTAssertEqual(Array(fileIDs.prefix(4)), ["copy-to", "move-to", "copy-path", "zip"])
        XCTAssertFalse(fileIDs.contains("terminal"), "Terminal is for folders")

        let folderRing = ActionRegistry.actions(for: [folder])
        XCTAssertLessThanOrEqual(folderRing.count, ActionRegistry.maxSlices)
        XCTAssertTrue(folderRing.map(\.id).contains("terminal"))
        let new = try XCTUnwrap(folderRing.first { $0.id == "new" })
        XCTAssertEqual(new.children.map(\.id), ["new-file", "new-folder"])

        // Images keep their own ring; the Finder Tools are under More.
        let jpg = try Fixtures.taggedJPEG(in: dir)
        let more = try XCTUnwrap(ActionRegistry.actions(for: [jpg]).first { $0.id == "more" })
        XCTAssertTrue(Set(more.children.map(\.id)).isSuperset(of: ["copy-to", "move-to", "copy-path", "zip"]))
    }

    // MARK: - Small actions

    func testExtensionURLRoundTrip() throws {
        var c = URLComponents()
        c.scheme = "toolbelt"
        c.host = "finder"
        c.queryItems = [URLQueryItem(name: "action", value: "copy-to"), URLQueryItem(name: "dir", value: "/tmp/a b"),
                        URLQueryItem(name: "path", value: "/tmp/a b/x&y=z.txt"), URLQueryItem(name: "path", value: "/tmp/a b/ü.txt")]
        let url = try XCTUnwrap(c.url)
        let back = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(back.filter { $0.name == "path" }.compactMap(\.value), ["/tmp/a b/x&y=z.txt", "/tmp/a b/ü.txt"])
    }
}

/// Runs a tool and returns what it printed.
private func runTool(_ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: args[0])
    p.arguments = Array(args.dropFirst())
    let out = Pipe()
    p.standardOutput = out
    try p.run()
    p.waitUntilExit()
    return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
}
