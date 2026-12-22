import XCTest

@testable import Muskey

/// The shift of a song's lyrics: how it is kept, and that it only moves the times that it was set for.
final class LyricsShiftTests: XCTestCase {
    private let suite = "LyricsShiftTests"
    private var defaults: UserDefaults!
    private let lines = [LyricLine(time: 12.37, text: "One"), LyricLine(time: 20.5, text: "Two"), LyricLine(time: 31, text: "Three")]

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testAShiftIsKeptForTheTimesThatItWasSetFor() {
        let mark = LyricsShift.mark(of: lines)
        XCTAssertNil(LyricsShift.kept(for: "a", mark: mark, in: defaults))
        LyricsShift.keep(0.75, for: "a", mark: mark, in: defaults)
        XCTAssertEqual(LyricsShift.kept(for: "a", mark: mark, in: defaults), 0.75)
        XCTAssertNil(LyricsShift.kept(for: "b", mark: mark, in: defaults))
        // Lyrics with other times, as after a timing by ear.
        let timed = lines.map { LyricLine(time: $0.time + 4, text: $0.text) }
        XCTAssertNil(LyricsShift.kept(for: "a", mark: LyricsShift.mark(of: timed), in: defaults))
        // A reset is kept too, so another device's older shift doesn't come back.
        LyricsShift.keep(0, for: "a", mark: mark, in: defaults)
        XCTAssertEqual(LyricsShift.kept(for: "a", mark: mark, in: defaults), 0)
    }

    func testMovedLinesHaveTheMarkOfTheirOwnTimes() {
        for shift in [-30, -1.25, 0.25, 0.5, 7.75] {
            XCTAssertEqual(LyricsShift.mark(of: LyricsShift.moved(lines, by: shift), shift: shift), LyricsShift.mark(of: lines))
        }
    }

    func testLabelsAndLimits() {
        XCTAssertEqual(LyricsShift.label(0.25), "+0.25 s")
        XCTAssertEqual(LyricsShift.label(-1.5), "−1.5 s")
        XCTAssertEqual(LyricsShift.label(10), "+10 s")
        XCTAssertEqual(LyricsShift.label(0), "0 s")
        XCTAssertEqual(LyricsShift.clamped(40), 30)
    }

    func testTheTVsMoveArrives() throws {
        let move = TVHandoff.LyricsMove(entry: "e", shift: -0.5, mark: "3/12/31")
        var reader = TVHandoff.Lines()
        let data = try XCTUnwrap(TVHandoff.encode(TVHandoff.Message(lyricsMove: move)))
        XCTAssertEqual(reader.append(data)?.first?.lyricsMove, move)
    }
}
