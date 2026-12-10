import AVFoundation
import XCTest
@testable import Toolbelt

final class MediaEngineTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws { dir = try Fixtures.makeDir() }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func duration(_ url: URL) async throws -> Double {
        try await AVURLAsset(url: url).load(.duration).seconds
    }

    func testConvertVideo() async throws {
        let mov = try Fixtures.movie(in: dir)
        let mp4 = try await MediaEngine.convertVideo(mov, to: .mp4)
        XCTAssertEqual(mp4.pathExtension, "mp4")
        let d1 = try await duration(mp4)
        XCTAssertEqual(d1, 2, accuracy: 0.2)
        let hevc = try await MediaEngine.convertVideo(mov, to: .hevc)
        let tracks = try await AVURLAsset(url: hevc).loadTracks(withMediaType: .video)
        let desc = try await tracks[0].load(.formatDescriptions).first!
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(desc), kCMVideoCodecType_HEVC)
    }

    func testWriteThenStripVideoMetadata() async throws {
        let mov = try Fixtures.movie(in: dir)
        var f = MetadataFields()
        f.title = "Trip"
        f.author = "Me"
        f.location = .set(latitude: 51.5, longitude: -0.12)
        let tagged = try await MediaEngine.writeMetadata(mov, fields: f, stripFirst: true)
        let read = await MediaEngine.readFields(tagged)
        XCTAssertEqual(read.title, "Trip")
        XCTAssertEqual(read.author, "Me")
        let taggedItems = try await AVURLAsset(url: tagged).load(.metadata)
        XCTAssertTrue(taggedItems.contains { $0.identifier == .quickTimeMetadataLocationISO6709 }, "location not written")

        let clean = try await MediaEngine.stripMetadata(tagged)
        let items = try await AVURLAsset(url: clean).load(.metadata)
        XCTAssertFalse(items.contains { $0.identifier == .quickTimeMetadataLocationISO6709 }, "location survived")
        let leftover = try await MediaEngine.hasLeftoverMetadata(clean)
        XCTAssertFalse(leftover, "metadata left: \(items.map { $0.identifier?.rawValue ?? "?" })")
        let d2 = try await duration(clean)
        XCTAssertEqual(d2, 2, accuracy: 0.2)
    }

    func testFrameGIFAudioAndDownscale() async throws {
        let mov = try Fixtures.movie(in: dir)
        let frame = try await MediaEngine.grabFrame(mov)
        XCTAssertEqual(ImageEngine.pixelSize(frame), CGSize(width: 640, height: 360))

        let gif = try await MediaEngine.convertVideo(mov, to: .gif)
        XCTAssertEqual(Fixtures.uti(gif), "com.compuserve.gif")

        let audio = try await MediaEngine.extractAudio(mov)
        XCTAssertEqual(audio.pathExtension, "m4a")
        let audioTracks = try await AVURLAsset(url: audio).loadTracks(withMediaType: .audio)
        XCTAssertFalse(audioTracks.isEmpty)

        let small = try await MediaEngine.downscale(mov, to: .p540)
        let track = try await AVURLAsset(url: small).loadTracks(withMediaType: .video)[0]
        let size = try await track.load(.naturalSize)
        XCTAssertLessThanOrEqual(size.height, 540)
    }

    func testAudioConversions() async throws {
        let m4a = try Fixtures.audio(in: dir)
        for target in [MediaEngine.AudioTarget.wav, .aiff, .flac, .mp3] {
            let out = try await MediaEngine.convertAudio(m4a, to: target)
            XCTAssertEqual(out.pathExtension, target.rawValue)
            let d = try await duration(out)
            XCTAssertEqual(d, 3, accuracy: 0.2, "\(target)")
        }
        let small = try await MediaEngine.convertAudio(m4a, to: .m4a, bitrate: 64_000)
        XCTAssertLessThan(OutputNamer.fileSize(small), OutputNamer.fileSize(m4a))
    }

    func testShrinkVideoToSize() async throws {
        let mov = try Fixtures.movie(in: dir)
        guard ShrinkEngine.canShrinkVideoToSize else { throw XCTSkip("needs ffmpeg + ffprobe") }
        let target = OutputNamer.fileSize(mov) / 2
        let result = try await ShrinkEngine.shrinkVideo(mov, target: .absolute(bytes: target))
        XCTAssertLessThanOrEqual(OutputNamer.fileSize(result.url), Int(Double(target) * 1.03))
    }
}
