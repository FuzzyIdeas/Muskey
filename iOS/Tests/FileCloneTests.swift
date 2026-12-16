import AVFoundation
@testable import Muskey
import XCTest

/// One song in several albums is stored once, as clones that share their audio blocks. A tag write on one clone gives
/// it its own album and track number without copying its audio.
final class FileCloneTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "clone-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// An AAC song of `seconds` with a few tags, laid out the way AVAudioFile writes it: audio first, index last.
    private func makeSong(_ url: URL, seconds: Double = 30) async throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
        let raw = url.deletingPathExtension().appendingPathExtension("raw.m4a")
        do {
            let file = try AVAudioFile(forWriting: raw, settings: settings)
            let frames = AVAudioFrameCount(44100 * seconds)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
            buffer.frameLength = frames
            for channel in 0 ..< Int(file.processingFormat.channelCount) {
                for frame in 0 ..< Int(frames) {
                    buffer.floatChannelData?[channel][frame] = Float(sin(Double(frame) * 2 * .pi * 330 / 44100) * 0.3)
                }
            }
            try file.write(from: buffer)
        }
        try FileManager.default.moveItem(at: raw, to: url)
        let tags = try await TagEdit.read(url)
        try await TagWriter.write(TagEdit.Change(title: "Harbour", artist: "Mira Vale", albumArtist: "Mira Vale", album: "Tide", track: 3),
                                  to: url, tags: tags, playing: false)
    }

    /// An offset well inside the audio of the file.
    private func audioOffset(_ url: URL) throws -> Int64 {
        let range = try XCTUnwrap(TagWriter.audioRange(url), "the song has audio")
        XCTAssertGreaterThan(range.count, 64 * 1024, "the song is long enough to have whole blocks of audio")
        return Int64(range.lowerBound + UInt64(range.count / 2)) / 4096 * 4096
    }

    func testRetaggedCloneKeepsSharingItsAudio() async throws {
        let album = folder.appending(path: "03 Harbour.m4a")
        try await makeSong(album)
        let deluxe = folder.appending(path: "Tide (Deluxe) 03 Harbour.m4a")
        XCTAssertTrue(try FileClone.clone(album, to: deluxe), "the temporary folder is on a disk that clones")
        let offset = try audioOffset(album)
        XCTAssertTrue(FileClone.sharesBlock(album, deluxe, at: offset), "a fresh clone shares its audio")

        let tags = try await TagEdit.read(deluxe)
        try await TagWriter.write(TagEdit.Change(album: "Tide (Deluxe)", track: 5, trackCount: 14), to: deluxe, tags: tags, playing: false)

        let original = try await TagEdit.read(album), retagged = try await TagEdit.read(deluxe)
        XCTAssertEqual(original.album, "Tide")
        XCTAssertEqual(original.track, 3)
        XCTAssertEqual(retagged.album, "Tide (Deluxe)")
        XCTAssertEqual(retagged.track, 5)
        XCTAssertEqual(retagged.title, "Harbour", "the other tags stay")
        XCTAssertTrue(FileClone.sharesBlock(album, deluxe, at: offset), "the retagged clone still shares its audio with the album's copy")
        XCTAssertNotEqual(ContentHash.of(album), ContentHash.of(deluxe), "the two copies read as different files")
    }

    func testRetaggedCloneWithItsIndexFirstKeepsSharingItsAudio() async throws {
        let plain = folder.appending(path: "plain.m4a")
        try await makeSong(plain)
        // The same song with its index before its audio, the way a song optimised for streaming is written.
        let album = folder.appending(path: "03 Harbour.m4a")
        let export = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: plain), presetName: AVAssetExportPresetPassthrough))
        export.shouldOptimizeForNetworkUse = true
        try await export.export(to: album, as: .m4a)
        try XCTSkipUnless(MPEG4Tags.indexFirst(album), "the export wrote its index first")

        let playlist = folder.appending(path: "Road Trip 01 Harbour.m4a")
        try FileClone.clone(album, to: playlist)
        let offset = try audioOffset(album)
        let tags = try await TagEdit.read(playlist)
        // A long album name makes the index grow, which would move the audio of a file that isn't a clone.
        try await TagWriter.write(TagEdit.Change(album: String(repeating: "Road Trip ", count: 40), track: 1), to: playlist, tags: tags, playing: false)

        let retagged = try await TagEdit.read(playlist)
        XCTAssertEqual(retagged.track, 1)
        XCTAssertEqual(retagged.title, "Harbour")
        XCTAssertEqual(TagWriter.audioRange(playlist), TagWriter.audioRange(album), "the audio stayed where it was")
        XCTAssertTrue(FileClone.sharesBlock(album, playlist, at: offset), "the retagged clone still shares its audio")
    }

    func testCloneOfAMissingFileFails() {
        XCTAssertThrowsError(try FileClone.clone(folder.appending(path: "missing.m4a"), to: folder.appending(path: "copy.m4a")))
    }
}
