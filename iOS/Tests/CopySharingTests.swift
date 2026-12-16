import AVFoundation
@testable import Muskey
import XCTest

/// Songs that the iPhone's Muskey folder holds twice share their blocks after the fact, and read the same as before.
final class CopySharingTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "copy-sharing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// An AAC song of `seconds` with a few tags, with its audio first and its index last.
    private func makeSong(_ path: String, seconds: Double = 30, pitch: Double = 330) async throws -> URL {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
        let raw = FileManager.default.temporaryDirectory.appending(path: "copy-sharing-\(UUID().uuidString).m4a")
        do {
            let file = try AVAudioFile(forWriting: raw, settings: settings)
            let frames = AVAudioFrameCount(44100 * seconds)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
            buffer.frameLength = frames
            for channel in 0 ..< Int(file.processingFormat.channelCount) {
                for frame in 0 ..< Int(frames) {
                    buffer.floatChannelData?[channel][frame] = Float(sin(Double(frame) * 2 * .pi * pitch / 44100) * 0.3)
                }
            }
            try file.write(from: buffer)
        }
        defer { try? FileManager.default.removeItem(at: raw) }
        // AVAudioFile writes the index first. The export writes it after the audio, the way Muskey writes its downloads.
        let export = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: raw), presetName: AVAssetExportPresetPassthrough))
        try await export.export(to: url, as: .m4a)
        XCTAssertFalse(MPEG4Tags.indexFirst(url), "the song has its index at the end")
        let tags = try await TagEdit.read(url)
        try await TagWriter.write(TagEdit.Change(title: "Harbour", artist: "Mira Vale", albumArtist: "Mira Vale", album: "Tide", track: 3),
                                  to: url, tags: tags, playing: false)
        return url
    }

    /// A full copy of `url` at `path`, the way a song downloaded twice is stored. FileManager would clone it.
    private func fullCopy(_ url: URL, _ path: String) throws -> URL {
        let copy = folder.appending(path: path)
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contentsOf: url).write(to: copy)
        return copy
    }

    private func sharesAudio(_ a: URL, _ b: URL) throws -> Bool {
        let range = try XCTUnwrap(TagWriter.audioRange(a), "the song has audio")
        return FileClone.sharesBlock(a, b, at: Int64(range.lowerBound + UInt64(range.count / 2)) / 4096 * 4096)
    }

    func testSongsStoredTwiceShareTheirBlocks() async throws {
        let album = try await makeSong("Mira Vale/Tide/03 Harbour.m4a")
        // The same file again, and the same song with the tags of a playlist.
        let backup = try fullCopy(album, "Mira Vale/Tide (Copy)/03 Harbour.m4a")
        let playlist = try fullCopy(album, "Playlists/Road Trip/01 Harbour.m4a")
        let tags = try await TagEdit.read(playlist)
        try await TagWriter.write(TagEdit.Change(album: "Road Trip", track: 1), to: playlist, tags: tags, playing: false)
        let other = try await makeSong("June Harlow/Salt/01 Roads.m4a", seconds: 20, pitch: 523)
        let songs = [album, backup, playlist, other]
        let before = try songs.map { try Data(contentsOf: $0) }
        XCTAssertFalse(try sharesAudio(album, backup), "full copies share nothing")

        let files = try XCTUnwrap(LocalFolder.scan(folder, known: [:])).files
        let byPath = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        let identity = try XCTUnwrap(byPath["Mira Vale/Tide/03 Harbour.m4a"]?.prefixHash, "the song has its index last")
        XCTAssertEqual(byPath["Playlists/Road Trip/01 Harbour.m4a"]?.prefixHash, identity, "the tag write kept the start of the song")
        XCTAssertNotEqual(byPath["Playlists/Road Trip/01 Harbour.m4a"]?.hash, byPath["Mira Vale/Tide/03 Harbour.m4a"]?.hash)
        XCTAssertEqual(CopySharing.groups(files).map { $0.map(\.path) },
                       [["Mira Vale/Tide (Copy)/03 Harbour.m4a", "Mira Vale/Tide/03 Harbour.m4a", "Playlists/Road Trip/01 Harbour.m4a"]])

        let result = CopySharing.share(files, in: folder)
        XCTAssertEqual(result.files, 2)
        XCTAssertGreaterThan(result.bytes, 0)
        XCTAssertTrue(try sharesAudio(backup, album), "the same file shares its blocks")
        XCTAssertTrue(try sharesAudio(backup, playlist), "the song with other tags shares its audio")
        XCTAssertFalse(try sharesAudio(album, other))
        XCTAssertEqual(try songs.map { try Data(contentsOf: $0) }, before, "every song reads as before")
        let after = try XCTUnwrap(LocalFolder.scan(folder, known: [:])).files
        XCTAssertEqual(after.map(\.path), files.map(\.path), "no song was removed or renamed")
        XCTAssertTrue(zip(after, files).allSatisfy { abs($0.modified - $1.modified) < 0.001 }, "the songs keep their dates")

        // Nothing is left to do.
        XCTAssertEqual(CopySharing.share(after, in: folder), CopySharing.Result())
    }

    func testAStopLeavesTheCopiesAsTheyAre() async throws {
        let album = try await makeSong("Mira Vale/Tide/03 Harbour.m4a")
        let backup = try fullCopy(album, "Mira Vale/Tide (Copy)/03 Harbour.m4a")
        let files = try XCTUnwrap(LocalFolder.scan(folder, known: [:])).files
        XCTAssertEqual(CopySharing.share(files, in: folder, stop: { true }), CopySharing.Result())
        XCTAssertFalse(try sharesAudio(album, backup))
    }
}
