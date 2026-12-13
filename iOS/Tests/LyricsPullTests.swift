@testable import Muskey
import XCTest

/// What a slide up or down on the record does when the finger lifts, and how the record and the lyrics are drawn while
/// a finger slides the record down.
final class LyricsPullTests: XCTestCase {
    func testASlidePastTheThresholdCountsAtAnySpeed() {
        XCTAssertEqual(LyricsPull.lifted(moved: 41, speed: 0), true)
        XCTAssertEqual(LyricsPull.lifted(moved: -41, speed: 0), false)
        // A finger that went far enough and was moving back when it lifted still counts.
        XCTAssertEqual(LyricsPull.lifted(moved: 60, speed: -900), true)
    }

    func testAShortSlowSlideLetsTheRecordGoBack() {
        XCTAssertNil(LyricsPull.lifted(moved: 26, speed: 0))
        XCTAssertNil(LyricsPull.lifted(moved: -26, speed: 120))
        XCTAssertNil(LyricsPull.lifted(moved: 40, speed: 400))
    }

    func testAFlickCountsTheWayTheRecordWent() {
        XCTAssertEqual(LyricsPull.lifted(moved: 12, speed: 900), true)
        XCTAssertEqual(LyricsPull.lifted(moved: -12, speed: -900), false)
    }

    func testAFlickBackUpDoesNotOpenTheLyrics() {
        // Down 25 points, then quickly back up to 8 points below where the finger started.
        XCTAssertNil(LyricsPull.lifted(moved: 8, speed: -900))
        XCTAssertNil(LyricsPull.lifted(moved: -8, speed: 900))
    }

    func testTheRecordMovesLessThanTheFingerAndNeverPastItsLimit() {
        let limit: CGFloat = 90
        var last: CGFloat = 0
        for y in stride(from: CGFloat(10), through: 600, by: 10) {
            let offset = LyricsPull(y: y, held: true).offset(limit: limit)
            XCTAssertLessThan(offset, y)
            XCTAssertLessThan(offset, limit)
            XCTAssertGreaterThan(offset, last)
            last = offset
        }
    }

    func testTheLyricsComeCloserPastTheThreshold() {
        let short = LyricsPull(y: 20, peeks: true, held: true)
        let at = LyricsPull(y: 40, peeks: true, held: true)
        let far = LyricsPull(y: 400, peeks: true, held: true)
        XCTAssertEqual(short.toThreshold, 0.5, accuracy: 0.001)
        XCTAssertEqual(at.lift, 0.5, accuracy: 0.001)
        XCTAssertLessThan(far.lift, at.lift)
        XCTAssertGreaterThan(far.lift, 0.3)
        // Beside the lyrics, only the record moves.
        XCTAssertEqual(LyricsPull(y: 400, peeks: false, held: true).ringFade, 0)
    }
}
