import XCTest

@testable import Muskey

/// The shift of a song's lyrics: how it is kept and shared, and that it only moves the times that it was set for.
final class LyricsShiftTests: XCTestCase {
    private let suite = "LyricsShiftTests"
    private var defaults: UserDefaults!
    private let lines = [LyricLine(time: 12.37, text: "One"), LyricLine(time: 20.5, text: "Two"), LyricLine(time: 31, text: "Three")]

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testAShiftIsKeptUntilTheSongsFileHasIt() {
        let timing = LyricsTiming(shift: 0.75, mark: LyricsShift.mark(of: lines), at: 100)
        XCTAssertNil(LyricsShift.kept(for: "a", in: defaults))
        LyricsShift.keep(timing, for: "a", pending: true, in: defaults)
        XCTAssertEqual(LyricsShift.kept(for: "a", in: defaults), timing)
        XCTAssertNil(LyricsShift.kept(for: "b", in: defaults))
        // An edit of the tags gives the song another key.
        LyricsShift.rekey(from: "a", to: "b", in: defaults)
        XCTAssertEqual(LyricsShift.pending(for: "b", in: defaults), timing)
        // The file took an older one, and the newer one still waits.
        LyricsShift.written(LyricsTiming(shift: 0.5, mark: timing.mark, at: 90), for: "b", in: defaults)
        XCTAssertNotNil(LyricsShift.pending(for: "b", in: defaults))
        LyricsShift.written(timing, for: "b", in: defaults)
        XCTAssertNil(LyricsShift.pending(for: "b", in: defaults))
        XCTAssertEqual(LyricsShift.kept(for: "b", in: defaults), timing)
    }

    func testTheNewestTimingOfTheseLyricsWins() {
        let mark = LyricsShift.mark(of: lines)
        let old = LyricsTiming(shift: 2, mark: mark, at: 100), reset = LyricsTiming(shift: 0, mark: mark, at: 200)
        XCTAssertEqual(LyricsTiming.newest(old, reset, mark: mark), reset)
        XCTAssertEqual(LyricsTiming.newest(reset, old, mark: mark), reset)
        // Lyrics with other times, as after a timing by ear, aren't moved.
        let timed = lines.map { LyricLine(time: $0.time + 4, text: $0.text) }
        XCTAssertNil(LyricsTiming.newest(old, reset, mark: LyricsShift.mark(of: timed)))
        // A break between verses doesn't count as a line.
        XCTAssertEqual(LyricsShift.mark(of: lines + [LyricLine(time: 40, text: "")]), mark)
    }

    func testTheTagIsReadBack() {
        let timing = LyricsTiming(shift: -1.25, mark: "3/12/31", at: 1_700_000_000)
        XCTAssertEqual(LyricsTiming(text: timing.text), timing)
        XCTAssertNil(LyricsTiming(text: "nan 3/12/31 1"))
        XCTAssertNil(LyricsTiming(text: "0.5"))
        XCTAssertNil(LyricsTiming(text: nil))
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
        XCTAssertEqual(LyricsShift.clamped(80), 60)
    }

    func testTheTVsMoveArrives() throws {
        let move = TVHandoff.LyricsMove(entry: "e", shift: -0.5, mark: "3/12/31", at: 100)
        var reader = TVHandoff.Lines()
        let data = try XCTUnwrap(TVHandoff.encode(TVHandoff.Message(lyricsMove: move)))
        XCTAssertEqual(reader.append(data)?.first?.lyricsMove, move)
    }
}
