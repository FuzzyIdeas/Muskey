import AVFoundation
@testable import Muskey
import XCTest

/// The tag editor's real path on the app's own model: a save through `LiveTagBackend` writes and moves a file in the
/// Muskey folder, the library reads it again, Recents follow the new id, and Undo moves it back. Keep moves a song
/// that waits in Downloads into the Muskey folder.
@MainActor
final class TagLiveTests: XCTestCase {
    private var made: [URL] = []

    override func tearDown() async throws {
        for url in made { try? FileManager.default.removeItem(at: url) }
        made = []
        if let model = AppModel.shared { await model.library.scanLocal() }
    }

    private func model() throws -> AppModel {
        guard let model = AppModel.shared, !ProcessInfo.processInfo.arguments.contains("--mock") else { throw XCTSkip("needs the app's live model") }
        return model
    }

    /// A short AAC song with no tags.
    private func makeSong(_ url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let frames = AVAudioFrameCount(44100 * 2)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        for channel in 0 ..< Int(file.processingFormat.channelCount) {
            for frame in 0 ..< Int(frames) {
                buffer.floatChannelData?[channel][frame] = Float(sin(Double(frame) * 2 * .pi * 440 / 44100) * 0.3)
            }
        }
        try file.write(from: buffer)
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: Library.folder.appendingPathComponent(path).path)
    }

    func testSaveMovesTheSongRecentsFollowAndUndoMovesItBack() async throws {
        let model = try model()
        let loose = Library.folder.appendingPathComponent("tag-live-test.m4a")
        try makeSong(loose)
        made += [loose, Library.folder.appendingPathComponent("Mira Vale Tests")]

        // Tags for a loose song move it to its album's folder.
        let tagged = await TagEdit.apply([TagEdit.Edit(url: loose, change: TagEdit.Change(title: "Harbour Test", artist: "Mira Vale Tests",
                                                                                         albumArtist: "Mira Vale Tests", album: "Tide Tests", track: 1))])
        XCTAssertEqual(tagged.failed.count, 0, "the first tags are written: \(tagged.failed.map(\.failure.message))")
        await TagRekey.pending?.value
        let first = "Mira Vale Tests/Tide Tests/01 Harbour Test.m4a"
        XCTAssertTrue(exists(first), "the song moved to its album's folder")
        await model.library.scanLocal()
        let song = try XCTUnwrap(model.library.song(id: "local:" + first), "the library lists the tagged song")
        XCTAssertEqual(song.title, "Harbour Test")
        model.library.addRecent(song)

        let backend = LiveTagBackend(model: model)
        let rows = await backend.read([song])
        XCTAssertNil(rows.first?.error, "the song's tags can be edited")
        let saved = await backend.save([(song, TagEdit.Change(title: "Harbour Light Test"))], order: nil, album: false)
        let moved = "Mira Vale Tests/Tide Tests/01 Harbour Light Test.m4a"
        XCTAssertEqual(saved.ids[song.id], "local:" + moved, "the save gives the song's new id")
        XCTAssertTrue(saved.failed.isEmpty, "nothing failed: \(saved.failed)")
        XCTAssertTrue(exists(moved) && !exists(first), "the file was renamed to its new title")
        let renamed = try XCTUnwrap(model.library.song(id: "local:" + moved), "the library reads the renamed song")
        XCTAssertEqual(renamed.title, "Harbour Light Test")
        XCTAssertEqual(model.library.recentIDs.first, "local:" + moved, "Recents follow the new id")
        XCTAssertFalse(model.library.recentIDs.contains(song.id))

        XCTAssertTrue(backend.canUndo)
        let undoing = await backend.undo()
        let undone = try XCTUnwrap(undoing)
        XCTAssertEqual(undone.ids["local:" + moved], "local:" + first, "Undo gives the song its old id")
        XCTAssertTrue(exists(first) && !exists(moved), "Undo moved the file back")
        XCTAssertEqual(model.library.song(id: "local:" + first)?.title, "Harbour Test", "the old title is back")
        XCTAssertEqual(model.library.recentIDs.first, "local:" + first, "Recents follow the song back")
        model.library.recentIDs.removeAll { $0.contains("Mira Vale Tests") }
    }

    func testKeepMovesADownloadIntoTheMuskeyFolder() async throws {
        let model = try model()
        let waiting = PhoneDownloads.root.appendingPathComponent("tag-live-download.m4a")
        try makeSong(waiting)
        let kept = "June Harlow Tests - Paper Test.m4a"
        made += [waiting, Library.folder.appendingPathComponent(kept)]

        // A song in Downloads gets its tags in place: the moves after an edit leave hidden folders alone.
        let tagged = await TagEdit.apply([TagEdit.Edit(url: waiting, change: TagEdit.Change(title: "Paper Test", artist: "June Harlow Tests"))])
        XCTAssertEqual(tagged.failed.count, 0)
        XCTAssertEqual(tagged.done.first?.to.path, waiting.path, "a song in Downloads stays where it is")
        await TagRekey.pending?.value

        await model.downloads.reload()
        let group = try XCTUnwrap(model.downloads.groups.first { $0.songs.contains { $0.id == "local:.Downloads/tag-live-download.m4a" } },
                                  "Downloads lists the song")
        XCTAssertEqual(group.title, "Paper Test")
        await model.library.scanLocal()
        XCTAssertNil(model.library.song(id: "local:.Downloads/tag-live-download.m4a"), "the library leaves a waiting song out")

        await model.downloads.keep(group)
        XCTAssertTrue(exists(kept), "Keep moved the song to the top of the Muskey folder, named by its tags")
        XCTAssertFalse(FileManager.default.fileExists(atPath: waiting.path))
        XCTAssertNotNil(model.library.song(id: "local:" + kept), "the library lists the kept song")
        XCTAssertFalse(model.downloads.songs.contains { $0.id.hasSuffix("tag-live-download.m4a") }, "Downloads no longer lists it")
    }
}
