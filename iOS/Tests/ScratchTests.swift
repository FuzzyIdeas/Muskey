@testable import Muskey
import XCTest

/// The scratch that plays a random album, and the album that it picks.
@MainActor
final class ScratchTests: XCTestCase {
    /// Moves a finger from one x to the next, `seconds` for each stroke, with 8 touches a stroke. True once it is a scratch.
    private func scratches(_ xs: [CGFloat], seconds: TimeInterval = 0.18, drop: CGFloat = 0) -> Bool {
        var counter = ScratchCounter(stroke: 36)
        var time = 10.0, y: CGFloat = 300
        counter.down(at: CGPoint(x: xs[0], y: y), time: time)
        for (a, b) in zip(xs, xs.dropFirst()) {
            for i in 1 ... 8 {
                time += seconds / 8
                y += drop / 8
                if counter.moved(to: CGPoint(x: a + (b - a) * CGFloat(i) / 8, y: y), time: time) == .scratch { return true }
            }
        }
        return false
    }

    func testFourQuickStrokesScratch() {
        XCTAssertTrue(scratches([200, 120, 200, 120, 200]))
        XCTAssertTrue(scratches([200, 260, 190, 255, 185]))
        XCTAssertTrue(scratches([200, 120, 200, 120, 200], drop: 15), "a hand that sinks a little")
    }

    func testOtherMovesDoNot() {
        XCTAssertFalse(scratches([300, 60]), "a swipe")
        XCTAssertFalse(scratches([300, 100, 200, 160]), "past an album and back")
        XCTAssertFalse(scratches([200, 120, 200, 120, 200], seconds: 0.5), "a slow riffle back and forth")
        XCTAssertFalse(scratches([200, 185, 200, 185, 200, 185, 200]), "a finger that trembles")
        XCTAssertFalse(scratches([200, 120, 200, 120, 200], drop: 120), "a scroll that zigzags")
    }

    private func album(_ name: String, songs: Int = 2) -> Album {
        let songs = (0 ..< songs).map { i in
            Song(id: "local:\(name)/\(i).m4a", source: .local(path: "\(name)/\(i).m4a"), title: "Song \(i)", artist: "Ada Vale", album: name,
                 trackNumber: i + 1, discNumber: 1, duration: 200, size: 1000, untagged: false, albumFromFolder: false,
                 downloadedAlone: nil, shelfMark: nil)
        }
        return Album(id: name, title: name, artist: "Ada Vale", songs: songs)
    }

    func testNeverTheAlbumThatPlays() {
        var random = SystemRandomNumberGenerator()
        let albums = [album("One"), album("Two"), album("Three")]
        var seen = Set<String>()
        for _ in 0 ..< 200 {
            let pick = AppModel.randomAlbum(of: albums, besides: "Two", playable: { _ in true }, using: &random)
            XCTAssertEqual(pick?.first.title, "Song 0")
            if let pick { seen.insert(pick.album.id) }
        }
        XCTAssertEqual(seen, ["One", "Three"])
    }

    func testOnlyAlbumsThatCanPlay() {
        var random = SystemRandomNumberGenerator()
        let albums = [album("One"), album("Two"), album("Empty", songs: 0)]
        for _ in 0 ..< 50 {
            let pick = AppModel.randomAlbum(of: albums, besides: nil, playable: { $0.id == "local:Two/1.m4a" }, using: &random)
            XCTAssertEqual(pick?.album.id, "Two")
            XCTAssertEqual(pick?.first.title, "Song 1")
        }
        XCTAssertNil(AppModel.randomAlbum(of: albums, besides: "Two", playable: { $0.album == "Two" }, using: &random))
    }
}
