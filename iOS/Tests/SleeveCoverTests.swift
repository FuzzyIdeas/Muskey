import SwiftUI
import XCTest
@testable import Muskey

/// The covers of the sleeves that Core Animation draws: a sleeve that got no cover asks again while it stays on screen.
@MainActor final class SleeveCoverTests: XCTestCase {
    /// A Mac that answers later than the cabinet shows, and files whose covers can be read at once.
    private final class Covers: CoverSupply, CoverSources {
        let artwork = ArtworkStore()
        var answers = false
        var bare = false
        /// Requests that get no answer before the first one that does.
        var drops = 0
        private(set) var reads = 0

        init() { artwork.sources = self }

        func coverRequest(_ song: Song?) -> String { song.map { $0.coverID + ($0.isLocal ? "" : answers ? "|answers" : "|away") } ?? "" }
        var coverRound: String { "\(answers)" }
        func coverData(for song: Song) async throws -> Data? {
            reads += 1
            if drops > 0 {
                drops -= 1
                throw URLError(.timedOut)
            }
            guard !bare, song.isLocal || answers else { return nil }
            return MockCovers.cover(for: song.album, side: 300).jpegData(compressionQuality: 0.8)
        }

        func asked(_ song: Song) -> Bool { song.isLocal || answers }
        func shelf(of _: Song) -> AlbumShelf? { nil }
        func pictureData(of _: Song, shelf _: AlbumShelf) async -> Data? { nil }
        var picturesAllowed: Bool { false }
    }

    private let covers = Covers()
    private let flow = SleeveFlowModel()
    private lazy var view = SleeveFlowStackView(artwork: covers.artwork)
    /// Covers are kept on disk between runs, so each run has albums of its own.
    private let run = UUID().uuidString

    private func albums(_ source: (Int) -> SongSource) -> [Album] {
        (1 ... 5).map { n in
            let song = Song(id: "\(source(n))", source: source(n), title: "Song", artist: "Kite", album: "\(run) \(n)", trackNumber: 1, discNumber: 1, duration: 100, size: 0)
            return Album(id: song.albumID, title: song.album, artist: "Kite", songs: [song])
        }
    }

    private func show(_ albums: [Album]) {
        flow.setLead(0, count: albums.count)
        view.configure(SleeveFlowStacks(albums: albums, flow: flow, layout: SleeveFlowLayout(size: CGSize(width: 402, height: 874), vertical: true), near: 0,
                                        expandedID: nil, waitingID: nil, flippedID: nil, openers: [], focus: nil, covers: covers, round: covers.coverRound))
    }

    private func wait(_ what: String, until done: () -> Bool) async {
        for _ in 0 ..< 1000 where !done() { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), what)
    }

    func testSleevesAskAgainOnceTheFilesAreListed() async {
        show(albums { .mac(macID: "m", songID: "\($0).m4a") })
        await wait("every sleeve asked") { self.covers.reads >= 5 }
        XCTAssertEqual(view.emptySleeves.count, 5, "the Mac doesn't answer yet")
        show(albums { .local(path: "\($0).m4a") })
        await wait("the covers of the files show without a move") { self.view.emptySleeves.isEmpty }
    }

    func testSleevesAskAgainOnceTheMacAnswers() async {
        let albums = albums { .mac(macID: "m", songID: "\($0).m4a") }
        show(albums)
        await wait("every sleeve asked") { self.covers.reads >= 5 }
        covers.answers = true
        show(albums)
        await wait("the Mac's covers show without a move") { self.view.emptySleeves.isEmpty }
    }

    func testAnAnswerDuringTheFirstRequestCounts() async {
        show(albums { .mac(macID: "m", songID: "\($0).m4a") })
        // Before the first requests end.
        show(albums { .local(path: "\($0).m4a") })
        await wait("the covers show") { self.view.emptySleeves.isEmpty }
    }

    func testAnAlbumWithoutACoverIsAskedOnce() async {
        covers.bare = true
        let albums = albums { .local(path: "\($0).m4a") }
        show(albums)
        await wait("every sleeve asked") { self.covers.reads >= 5 }
        try? await Task.sleep(for: .milliseconds(200))
        let reads = covers.reads
        for _ in 0 ..< 10 { show(albums) }
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(covers.reads, reads)
        XCTAssertEqual(view.emptySleeves.count, 5)
    }

    func testACoverThatGotNoAnswerIsAskedForAgain() async throws {
        let song = try XCTUnwrap(albums { .local(path: "\($0).m4a") }.first?.coverSong)
        covers.artwork.retryPauses = [.milliseconds(10), .milliseconds(10)]
        covers.drops = 2
        let image = await covers.artwork.image(for: song)
        XCTAssertNotNil(image, "the third request is answered")
        XCTAssertEqual(covers.reads, 3)
    }

    func testACoverThatNeverGotAnAnswerIsNotMissing() async throws {
        let song = try XCTUnwrap(albums { .local(path: "\($0).m4a") }.first?.coverSong)
        covers.artwork.retryPauses = []
        covers.drops = 1
        let none = await covers.artwork.image(for: song)
        XCTAssertNil(none)
        let image = await covers.artwork.image(for: song)
        XCTAssertNotNil(image)
    }

    func testStoredCoversAreReadFromTheFilesOnce() async {
        let songs = albums { .local(path: "\($0).m4a") }.compactMap(\.coverSong)
        covers.artwork.warm(songs)
        await wait("every cover is on disk") {
            songs.allSatisfy { FileManager.default.fileExists(atPath: ArtworkStore.file(for: $0.coverID).path) }
        }
        for song in songs { let image = await covers.artwork.thumbnail(for: song); XCTAssertNotNil(image) }
        covers.artwork.warm(songs)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(covers.reads, 5, "the covers come from the disk")
        // New tags in a file.
        covers.artwork.forget(songs[0].coverID)
        covers.artwork.warm(songs)
        await wait("the changed one is read again") { self.covers.reads == 6 }
    }
}
