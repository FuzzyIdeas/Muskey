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

    /// An AAC song of `seconds` with a few tags, with its audio first and its index last.
    private func makeSong(_ url: URL, seconds: Double = 30, pitch: Double = 330) async throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
        let raw = url.deletingPathExtension().appendingPathExtension("raw.m4a")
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

    func testTwoCopiesOfASongWithDifferentTagsShareTheirAudio() async throws {
        let album = folder.appending(path: "03 Harbour.m4a")
        try await makeSong(album)
        // A full copy, the way a song downloaded twice or synced into two albums is stored. FileManager would clone it.
        let playlist = folder.appending(path: "Road Trip 01 Harbour.m4a")
        try Data(contentsOf: album).write(to: playlist)
        let tags = try await TagEdit.read(playlist)
        try await TagWriter.write(TagEdit.Change(album: "Road Trip", track: 1), to: playlist, tags: tags, playing: false)
        let offset = try audioOffset(album)
        let before = try Data(contentsOf: playlist)
        XCTAssertFalse(FileClone.sharesBlock(album, playlist, at: offset), "a full copy shares nothing")
        try XCTSkipIf(FileClone.sharesBlock(album, playlist, at: offset), "the copy shares its audio already")

        let sizes = [album, playlist].map { (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        XCTAssertTrue(try FileClone.share(playlist, with: album),
                      "the copy now shares the pages that it has in common: audio \(String(describing: TagWriter.audioRange(album))) and \(String(describing: TagWriter.audioRange(playlist))), sizes \(sizes), index first \(MPEG4Tags.indexFirst(album))")
        XCTAssertTrue(FileClone.sharesBlock(album, playlist, at: offset), "the copy shares its audio")
        XCTAssertEqual(try Data(contentsOf: playlist), before, "the copy has the same bytes as before")
        let shared = try await TagEdit.read(playlist)
        XCTAssertEqual(shared.album, "Road Trip")
        XCTAssertFalse(try FileClone.share(playlist, with: album), "a copy that shares its audio stays as it is")
    }

    func testDifferentSongsDontShare() async throws {
        let one = folder.appending(path: "one.m4a"), two = folder.appending(path: "two.m4a")
        try await makeSong(one, seconds: 20)
        try await makeSong(two, seconds: 25, pitch: 523)
        let before = try Data(contentsOf: two)
        XCTAssertFalse(try FileClone.share(two, with: one), "songs that differ keep their own blocks")
        XCTAssertEqual(try Data(contentsOf: two), before)
    }

    func testSongOfTheLibraryIsClonedIntoAnotherAlbum() async throws {
        let library = folder.appending(path: "Mira Vale/Tide/03 Harbour.m4a")
        try FileManager.default.createDirectory(at: library.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await makeSong(library)
        let tags = AlbumTags(title: "Harbour", artist: "Mira Vale", album: "Road Trip", albumArtist: "Various Artists", track: 7, tracks: 12, year: 2031,
                             links: SourceLinks.Pair(song: "https://www.youtube.com/watch?v=aaaaaaaaaa1",
                                                     album: "https://www.youtube.com/playlist?list=PLexample0000000000"))
        let target = folder.appending(path: "Various Artists/Road Trip/07 Harbour.m4a")
        let written = try await XCTUnwrapAsync(await AlbumNames.clone(library, tags: tags, cover: nil, to: target), "the clone was written")
        XCTAssertEqual(written, target)

        let cloned = try await TagEdit.read(written), original = try await TagEdit.read(library)
        XCTAssertEqual(cloned.album, "Road Trip")
        XCTAssertEqual(cloned.albumArtist, "Various Artists")
        XCTAssertEqual(cloned.track, 7)
        XCTAssertEqual(cloned.trackCount, 12)
        XCTAssertEqual(cloned.year, "2031")
        XCTAssertEqual(cloned.albumLink, "https://www.youtube.com/playlist?list=PLexample0000000000")
        let links = await SourceLinks.read(file: written)
        XCTAssertEqual(links.album, "https://www.youtube.com/playlist?list=PLexample0000000000", "the library reads the playlist's link")
        XCTAssertEqual(links.song, "https://www.youtube.com/watch?v=aaaaaaaaaa1")
        XCTAssertEqual(original.album, "Tide", "the library's copy keeps its own album")
        XCTAssertEqual(original.track, 3)
        XCTAssertTrue(FileClone.sharesBlock(library, written, at: try audioOffset(library)), "the two share their audio")
        let hidden = try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path).filter { $0.hasPrefix(".") }
        XCTAssertEqual(hidden, [], "no hidden file is left in the album")
    }

    private func XCTUnwrapAsync<T>(_ value: T?, _ message: String) async throws -> T {
        try XCTUnwrap(value, message)
    }

    func testCloneOfAMissingFileFails() {
        XCTAssertThrowsError(try FileClone.clone(folder.appending(path: "missing.m4a"), to: folder.appending(path: "copy.m4a")))
    }
}
