import MediaPlayer
@testable import Muskey
import SwiftUI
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

    /// A slide beside the record that changes the volume goes straight up or down, where no stroke of a scratch does.
    func testOnlyAnUprightSlideChangesTheVolume() {
        func upright(_ angle: CGFloat, far: CGFloat = 20) -> Bool? {
            let start = CGPoint(x: 30, y: 400), angle = angle * .pi / 180
            return VolumeSlideRecognizer.upright(from: start, to: CGPoint(x: start.x + far * cos(angle), y: start.y - far * sin(angle)))
        }
        for angle in [90, 80, 100, -90, -80, -100] as [CGFloat] {
            XCTAssertEqual(upright(angle), true, "\(angle) degrees")
            XCTAssertFalse(scratches([0, 90, 0, 90, 0, 90], angle: angle), "\(angle) degrees")
        }
        for angle in [0, 40, 70, 74, 106, 140, 180, -40, -74] as [CGFloat] { XCTAssertEqual(upright(angle), false, "\(angle) degrees") }
        XCTAssertNil(upright(90, far: 10), "too short to tell")
    }

    /// While an Apple TV plays the song, the ring and the volume buttons are about the TV, and this device's volume comes
    /// back after it.
    func testVolumeButtonsChangeTheVolumeOfTheTV() {
        let volume = SystemVolume.shared
        volume.leaveTV()
        volume.set(1)
        var sent: [Double] = []
        volume.showTV(0.5) { sent.append($0) }
        XCTAssertEqual(volume.level, 0.5)
        let presses = volume.presses
        // This device's volume stays one step below the top, so a press up is a change too.
        volume.pressedForTV(heard: 1)
        XCTAssertEqual(volume.level, 0.5 + SystemVolume.step)
        volume.pressedForTV(heard: 1 - 2 * SystemVolume.step)
        volume.pressedForTV(heard: 1 - SystemVolume.step)
        XCTAssertEqual(volume.level, 0.5, "the report of its own way back isn't a press")
        XCTAssertEqual(sent, [0.5 + SystemVolume.step, 0.5])
        XCTAssertEqual(volume.presses, presses + 2)
        volume.set(2)
        XCTAssertEqual(sent.last, 1)
        volume.leaveTV()
        XCTAssertEqual(volume.level, 1)
    }

    /// The scratch and the volume get the same finger. A slide changes the volume and never shuffles, and a scratch that
    /// starts straight up puts the volume back.
    func testAFingerBesideTheRecordScratchesOrChangesTheVolume() throws {
        let shown = SystemVolume.shared.control
        defer { SystemVolume.shared.control = shown }
        var shuffles = 0

        /// Moves a finger through the points of a new window, 0.1 s from each to the next, and gives the levels on the way.
        func touch(_ way: [CGPoint], in frame: CGRect = CGRect(x: 24, y: 100, width: 352, height: 500), room: BackdropRoom = BackdropRoom(left: 24, right: 24)) throws -> [Double] {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800)), control = MPVolumeView()
            let zone = ScratchZoneView(frame: frame)
            zone.active = true
            zone.room = room
            zone.volume = BackdropRoom(left: zone.frame.minX, right: 400 - zone.frame.maxX)
            zone.holes = [.init(rect: CGRect(x: 0, y: 80, width: frame.width, height: frame.width).insetBy(dx: 6, dy: 6), round: true)]
            SystemVolume.shared.control = control
            window.addSubview(control)
            window.addSubview(zone)
            defer { zone.removeFromSuperview() }
            let recognizers = window.gestureRecognizers ?? []
            let scratch = try XCTUnwrap(recognizers.lazy.compactMap { $0 as? ScratchRecognizer }.first)
            let slide = try XCTUnwrap(recognizers.lazy.compactMap { $0 as? VolumeSlideRecognizer }.first)
            let shuffle = scratch.onScratch
            scratch.onScratch = {
                shuffles += 1
                shuffle()
            }
            let finger = Finger(), event = UIEvent()
            var levels: [Double] = [], time = 10.0
            finger.place = way[0]
            finger.time = time
            for recognizer in [scratch, slide] { recognizer.touchesBegan([finger], with: event) }
            for (a, b) in zip(way, way.dropFirst()) {
                for i in 1 ... 8 {
                    time += 0.1 / 8
                    let t = CGFloat(i) / 8
                    finger.place = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                    finger.time = time
                    for recognizer in [slide, scratch] where [.possible, .began, .changed].contains(recognizer.state) {
                        recognizer.touchesMoved([finger], with: event)
                    }
                    levels.append(SystemVolume.shared.level)
                }
            }
            return levels
        }

        SystemVolume.shared.set(0.5)
        // In the last points before the edge of the screen, where a scratch doesn't start.
        var levels = try touch([CGPoint(x: 10, y: 350), CGPoint(x: 12, y: 280)])
        XCTAssertGreaterThan(levels.last ?? 0, 0.7)
        XCTAssertEqual(shuffles, 0)

        SystemVolume.shared.set(0.5)
        levels = try touch([CGPoint(x: 40, y: 140), CGPoint(x: 80, y: 200)])
        XCTAssertEqual(levels.last, 0.5, "a diagonal")
        levels = try touch([CGPoint(x: 200, y: 350), CGPoint(x: 200, y: 250)])
        XCTAssertEqual(levels.last, 0.5, "on the record")

        // The thumb's first points go straight up, and the rest of the stroke leans over.
        let low = CGPoint(x: 40, y: 200), high = CGPoint(x: 80, y: 130)
        levels = try touch([low, CGPoint(x: 40, y: 175), high, low, high, low])
        XCTAssertNotEqual(levels.max(), 0.5, "the slide began")
        XCTAssertEqual(shuffles, 1)
        XCTAssertEqual(SystemVolume.shared.level, 0.5, "the scratch puts the volume back")
        XCTAssertEqual(levels.last, 0.5)

        // A narrower disc with room beside it, as on an iPad: the scratch counts there too, up to the bands along the
        // sides of the screen, where a swipe turns the page.
        let column = CGRect(x: 150, y: 100, width: 100, height: 500)
        func strokes(from x: CGFloat) -> [CGPoint] {
            let low = CGPoint(x: x, y: 300), high = CGPoint(x: x + 50, y: 250)
            return [low, high, low, high, low]
        }
        _ = try touch(strokes(from: 60), in: column, room: BackdropRoom(left: 150, right: 150))
        XCTAssertEqual(shuffles, 2, "beside the column")
        _ = try touch(strokes(from: 60), in: column, room: BackdropRoom(left: 0, right: 150))
        XCTAssertEqual(shuffles, 2, "an open card on that side")
        _ = try touch(strokes(from: 10), in: column, room: BackdropRoom(left: 150, right: 150))
        XCTAssertEqual(shuffles, 2, "in the band")
    }

    /// In an iPad's window too narrow for the cards, a scratch works on the whole backdrop, over the lyrics beside the
    /// record too. A slide changes the volume only left of the lyrics, which it scrolls.
    func testBackdropOfANarrowWindowHeldSideways() async throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("The wide layout is for an iPad") }
        let shared = AppModel.shared, shown = SystemVolume.shared.control
        defer {
            AppModel.shared = shared
            SystemVolume.shared.control = shown
        }
        let model = MockServices.model(scenario: "playing")
        AppModel.shared = model
        let size = CGSize(width: 1000, height: 760)
        XCTAssertFalse(PadCentreFace.fits(size))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let face = UIHostingController(rootView: PlayerFace().environment(model))
        face.traitOverrides.horizontalSizeClass = .regular
        face.traitOverrides.verticalSizeClass = .regular
        window.rootViewController = face
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))
        window.layoutIfNeeded()

        let recognizers = window.gestureRecognizers ?? []
        let scratch = try XCTUnwrap(recognizers.lazy.compactMap { $0 as? ScratchRecognizer }.first)
        let slide = try XCTUnwrap(recognizers.lazy.compactMap { $0 as? VolumeSlideRecognizer }.first)
        XCTAssertTrue(SystemVolume.shared.reachable)
        // From the edge to the middle of the window, a little under the top row.
        let points = [12, 40, 700, 940].map { CGPoint(x: $0, y: 100) }
        XCTAssertEqual(points.map(scratch.accepts), [false, true, true, true])
        XCTAssertEqual(points.map(slide.accepts), [true, true, false, false])
        let panel = [40, 940].map { CGPoint(x: $0, y: 720) }
        XCTAssertEqual(panel.map(scratch.accepts), [false, false], "the panel at the bottom")
    }

    private final class Finger: UITouch {
        var place = CGPoint.zero
        var time: TimeInterval = 0
        override func location(in _: UIView?) -> CGPoint { place }
        override var timestamp: TimeInterval { time }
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
