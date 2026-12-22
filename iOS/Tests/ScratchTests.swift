@testable import Muskey
import XCTest

/// The scratch that plays a random album, and the album that it picks.
@MainActor
final class ScratchTests: XCTestCase {
    /// Moves a finger along a line at an angle from level, from one distance to the next, `seconds` for each stroke, with 8
    /// touches a stroke. True once it is a scratch.
    private func scratches(_ way: [CGFloat], angle: CGFloat = 40, seconds: TimeInterval = 0.11, drift: CGFloat = 0,
                           counter: ScratchCounter = ScratchCounter(stroke: 35)) -> Bool {
        var counter = counter
        var time = 10.0, sunk: CGFloat = 0
        let across = cos(angle * .pi / 180), up = sin(angle * .pi / 180)
        func point(_ d: CGFloat) -> CGPoint { CGPoint(x: 250 - d * across, y: 560 - d * up + sunk) }
        counter.down(at: point(way[0]), time: time)
        for (a, b) in zip(way, way.dropFirst()) {
            for i in 1 ... 8 {
                time += seconds / 8
                sunk += drift / 8
                if counter.moved(to: point(a + (b - a) * CGFloat(i) / 8), time: time) == .scratch { return true }
            }
        }
        return false
    }

    /// The Siri Remote's touch surface reports the points of the whole screen, though it is as wide as it is tall.
    func testStrokesUpAndDownScratchOnTheRemote() {
        let remote = ScratchCounter(stroke: 240, slopes: 15 ... 90, rise: 16 / 9)
        XCTAssertTrue(scratches([0, 200, 0, 200, 0], angle: 90, counter: remote), "straight up and down")
        XCTAssertTrue(scratches([0, 200, 0, 200, 0], angle: 84, counter: remote), "leaning to one side")
        XCTAssertTrue(scratches([0, 200, 0, 200, 0], angle: 97, counter: remote), "leaning to the other side")
        XCTAssertTrue(scratches([0, 300, 0, 300, 0], angle: 35, counter: remote), "a diagonal")
        XCTAssertFalse(scratches([0, 200, 0, 200], angle: 90, counter: remote), "three strokes")
        XCTAssertFalse(scratches([0, 200, 0, 200, 0], angle: 90, seconds: 0.25, counter: remote), "slow swipes up and down")
        XCTAssertFalse(scratches([0, 100, 0, 100, 0], angle: 90, counter: remote), "short strokes")
        XCTAssertFalse(scratches([0, 400, 0, 400, 0], angle: 2, counter: remote), "swipes from side to side")
    }

    func testFourQuickDiagonalStrokesScratch() {
        XCTAssertTrue(scratches([0, 70, 0, 70, 0]))
        XCTAssertTrue(scratches([0, 70, 0, 70, 0], angle: 140), "the other thumb")
        XCTAssertTrue(scratches([0, 60, -10, 55, -15, 50, 0]), "strokes of different lengths")
        XCTAssertTrue(scratches([0, 70, 0, 70, 0], drift: 6), "a hand that sinks a little")
        XCTAssertTrue(scratches([0, 12, 0, 70, 0, 70, 0]), "a short stroke first")
    }

    func testOtherMovesDoNot() {
        XCTAssertFalse(scratches([0, 240]), "a swipe")
        XCTAssertFalse(scratches([0, 70, 0, 70]), "three strokes")
        XCTAssertFalse(scratches([0, 70, 0, 70, 0, 70], seconds: 0.25), "a slow riffle back and forth")
        XCTAssertFalse(scratches([0, 15, 0, 15, 0, 15, 0]), "a finger that trembles")
        XCTAssertFalse(scratches([0, 90, 0, 90, 0, 90], angle: 90), "scrolls up and down")
        XCTAssertFalse(scratches([0, 90, 0, 90, 0, 90], angle: 0), "swipes from side to side")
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
