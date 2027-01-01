import XCTest

/// Every gesture of the player face, with the mock engine. The state of the player is read back from the
/// accessibility values: the ring says the key, the waveform the position, the record From the start and Repeat song.
///
/// The tests are split into classes by the part of the face that they cover, since parallel testing gives each
/// simulator a whole class at a time. The helpers are at the end, in an extension of this base class.
class PlayerFaceTestCase: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }
}

// MARK: Record

/// Taps, double taps, presses and slides on the record, and the page turns that they make.
final class PlayerRecordTests: PlayerFaceTestCase {

    func testTapOnRecordPausesAndPlays() {
        launch()
        let record = element("record")
        waitFor { record.label == "Pause" }
        record.tap()
        waitFor { record.label == "Play" }
        record.tap()
        waitFor { record.label == "Pause" }
    }

    func testDoubleTapOnLabelFadesOutThenStartsOver() {
        launch("--seek=40")
        waitFor { self.elapsed() >= 40 }
        element("record").doubleTap()
        waitFor(timeout: 1.5) { self.value("record") == "Starting over" }
        // The song plays on while it fades out, then starts over at the third second.
        XCTAssertGreaterThanOrEqual(elapsed(), 40)
        waitFor(timeout: 6) { self.elapsed() < 3 && self.value("record").isEmpty && self.element("record").label == "Pause" }
    }

    func testTapDuringStartOverKeepsPlaying() {
        launch("--seek=40")
        let record = element("record")
        record.doubleTap()
        waitFor(timeout: 1.5) { self.value("record") == "Starting over" }
        record.tap()
        waitFor(timeout: 2) { self.value("record").isEmpty }
        sleep(4)
        XCTAssertGreaterThan(elapsed(), 40)
        XCTAssertEqual(record.label, "Pause")
    }

    func testDoubleTapOnSidesPlaysNextAndPreviousSong() {
        launch()
        let record = element("record")
        waitFor { self.element("title").label.contains("Paper Lanterns") }
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).doubleTap()
        waitFor { self.element("title").label.contains("Salt and Cedar") }
        // The groove waits for a second tap before it plays or pauses, so a skip never pauses on the way.
        XCTAssertEqual(record.label, "Pause")
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).doubleTap()
        waitFor { self.element("title").label.contains("Paper Lanterns") }
        XCTAssertNotEqual(value("record"), "Starting over")
        XCTAssertEqual(record.label, "Pause")
    }

    func testDoubleTapOnGrooveTopStartsOverWithoutPausing() {
        launch("--seek=40")
        let record = element("record")
        waitFor { self.elapsed() >= 40 }
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).doubleTap()
        waitFor(timeout: 1.5) { self.value("record") == "Starting over" }
        XCTAssertEqual(record.label, "Pause")
        waitFor(timeout: 6) { self.elapsed() < 3 && self.value("record").isEmpty && record.label == "Pause" }
    }

    func testTapOnGroovePausesOnceNoSecondTapCame() {
        launch()
        let record = element("record")
        waitFor { record.label == "Pause" }
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        waitFor(timeout: 1.5) { record.label == "Play" }
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        waitFor(timeout: 1.5) { record.label == "Pause" }
    }

    /// A long press shuffles the album from the song that plays and then plays the first song of the new order, like
    /// shaking an iPod, while the disc keeps showing the record. The song that played leads the order, so Previous goes
    /// back to it. Repeat song stays on the long press of Loop.
    func testLongPressOnRecordShufflesAndPlaysAnotherSong() {
        launch()
        let record = element("record")
        waitFor { self.element("title").label.contains("Paper Lanterns") }
        record.press(forDuration: 0.6)
        // With SONGS_SHOTS set, the Shuffling glyph over the record, before the record flies off.
        if let dir = ProcessInfo.processInfo.environment["SONGS_SHOTS"] {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("shuffling.png"))
        }
        waitFor(timeout: 4) { !self.element("title").label.contains("Paper Lanterns") }
        XCTAssertFalse(element("tracks").exists, "the disc keeps showing the record")
        XCTAssertNotEqual(value("record"), "Repeat song")
        drag(element("record"), by: CGVector(dx: 0, dy: -200))
        XCTAssertTrue(element("tracks").appears(within: 3))
        XCTAssertEqual(value("shuffle"), "Shuffled")
        XCTAssertEqual(trackOrder().first, "Paper Lanterns", "the song that played leads the new order")
    }

    /// A slide down brings the lyrics onto the disc, and the page stays where it is: UI tests list the elements of a
    /// face that turned away too, so a turned page shows as a Songs button that no touch reaches any more.
    func testSlideDownOnRecordShowsLyricsAndSwipeBringsRecordBack() {
        launch()
        drag(element("record"), by: CGVector(dx: 0, dy: 200))
        XCTAssertTrue(element("lyrics").appears(within: 3))
        XCTAssertTrue(element("songsButton").isHittable)
        XCTAssertFalse(element("tracks").exists)
        element("lyrics").swipeRight()
        XCTAssertTrue(element("record").appears(within: 3))
        XCTAssertTrue(element("title").label.contains("Paper Lanterns"))
    }

    /// The timing of the lyrics is in the row under them: + and − move the lines, a double tap on the value puts them back, and
    /// the record takes the control away.
    func testTimingUnderTheLyricsMovesTheLines() {
        launch()
        XCTAssertFalse(element("lyricsTiming").exists)
        drag(element("record"), by: CGVector(dx: 0, dy: 200))
        XCTAssertTrue(element("lyrics").appears(within: 3))
        let value = element("lyricsTiming")
        waitFor { value.takesTouch }
        if (value.value as? String) != "0 s" {
            value.doubleTap()
        }
        waitFor { (value.value as? String) == "0 s" }
        element("lyricsLater").tap()
        element("lyricsLater").tap()
        waitFor { (value.value as? String) == "+0.5 s" }
        element("lyricsEarlier").tap()
        waitFor { (value.value as? String) == "+0.25 s" }
        value.doubleTap()
        waitFor { (value.value as? String) == "0 s" }
        element("lyrics").swipeRight()
        waitFor { !value.exists }
    }

    /// A line held while the song plays starts where the finger lifts, and the lift plays nothing. A finger that slides
    /// away changes nothing.
    func testHoldOnALineSetsTheTiming() {
        launch("--scenario=lyrics", "--long-lyrics", "--seek=20", "--lyrics-timing=0")
        let value = element("lyricsTiming")
        XCTAssertTrue(element("lyric-3").appears(within: 4))
        waitFor { value.takesTouch }
        let line = element("lyric-3").coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        line.press(forDuration: 0.9, thenDragTo: line.withOffset(CGVector(dx: 0, dy: 90)), withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertEqual(value.value as? String, "0 s")
        // The next line has just begun, so the lines don't scroll away under the finger as it comes down.
        waitFor { self.element("lyric-4").isSelected }
        let before = elapsed()
        // This line is a few seconds away, so the timing can't come out as 0.
        element("lyric-6").coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).press(forDuration: 1.2)
        waitFor { (value.value as? String)?.hasPrefix("−") == true }
        XCTAssertGreaterThanOrEqual(elapsed(), before + 1, "the lift played from the line")
        // The held line is the one that is sung.
        waitFor { self.element("lyric-6").isSelected }
        value.doubleTap()
        waitFor { (value.value as? String) == "0 s" }
    }

    /// Over the full screen lyrics, a clock beside the title opens the timing in its place, and the title comes back once the
    /// presses rest.
    func testClockBesideTheTitleOpensTheTiming() {
        launch("--scenario=lyrics", "--lyrics-full")
        XCTAssertTrue(element("lyricsFull").appears(within: 5))
        let clock = element("lyricsTimingOpen")
        waitFor { clock.takesTouch }
        XCTAssertFalse(element("lyricsTiming").exists)
        clock.tap()
        XCTAssertTrue(element("lyricsTiming").appears(within: 3))
        XCTAssertTrue(element("lyricsTiming").disappears(within: 9))
        waitFor { clock.takesTouch }
    }

    /// The lyrics peek in while a finger slides the record down. A slow slide that stops short of the threshold lets them
    /// spring back up, and the record stays; one that stops past it opens them when the finger lifts. The lyrics that
    /// peek in can still be found by the test while they spring back, so it checks that they go away and stay away.
    func testShortSlideDownSpringsBackAndLongerOneShowsLyrics() {
        launch()
        let record = element("record")
        XCTAssertTrue(poll(3) { record.takesTouch })
        let start = record.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 26)), withVelocity: .slow,
                    thenHoldForDuration: 0.4)
        XCTAssertTrue(element("lyrics").disappears(within: 2), "a short, slow slide down opened the lyrics")
        XCTAssertFalse(poll(1) { self.element("lyrics").exists }, "the lyrics opened after a short, slow slide down")
        XCTAssertTrue(record.takesTouch)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 90)), withVelocity: .slow,
                    thenHoldForDuration: 0.4)
        // The lyrics are found while they only peek in too, so the record that makes way for them says they opened.
        XCTAssertTrue(record.disappears(within: 3), "a slow slide down past the threshold left the record")
        XCTAssertTrue(element("lyrics").exists)
    }

    /// The record follows a finger that slides it sideways: released towards the left, it plays the next song, and
    /// released towards the right, the previous one.
    func testSlideSidewaysOnRecordChangesSong() {
        launch()
        let title = element("title")
        waitFor { title.label.contains("Paper Lanterns") }
        drag(element("record"), by: CGVector(dx: -150, dy: 0))
        waitFor { title.label.contains("Salt and Cedar") }
        XCTAssertFalse(element("lyrics").exists)
        XCTAssertEqual(element("record").label, "Pause")
        drag(element("record"), by: CGVector(dx: 150, dy: 0))
        waitFor { title.label.contains("Paper Lanterns") }
        XCTAssertTrue(element("songsButton").isHittable)
    }

    /// The title and the record follow the same finger. A slow slide on the title that stops past a third of the way
    /// to the edge skips when it lifts, and a short slide that stops springs back and keeps the song.
    func testSlideOnTitleSkipsOnlyPastAThird() {
        launch()
        let title = element("title")
        waitFor { title.label.contains("Paper Lanterns") }
        let start = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -30, dy: 0)), withVelocity: .slow,
                    thenHoldForDuration: 0.4)
        XCTAssertFalse(poll(1.5) { !title.label.contains("Paper Lanterns") }, title.label)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -110, dy: 0)), withVelocity: .slow,
                    thenHoldForDuration: 0.4)
        waitFor { title.label.contains("Salt and Cedar") }
    }

    func testSlideUpOnRecordShowsTracksAndSwipeBringsRecordBack() {
        launch()
        drag(element("record"), by: CGVector(dx: 0, dy: -200))
        XCTAssertTrue(element("tracks").appears(within: 3))
        XCTAssertEqual(element("tracksName").label, "Low Tide")
        XCTAssertTrue(element("track-Paper Lanterns").isSelected)
        XCTAssertTrue(element("track-Glass Orchard").exists)
        element("tracks").swipeLeft()
        waitFor { self.element("record").isHittable }
        waitFor { !self.element("tracks").exists }
    }

    /// The list's name takes the whole width over the buttons, and a long one wraps to a second line instead of scrolling.
    func testTracksHeadingNameTakesTheWholeWidth() {
        launch("--tracks", "--keys-missing")
        let name = element("tracksName")
        let analyze = element("analyze")
        XCTAssertTrue(analyze.appears(within: 3))
        Thread.sleep(forTimeInterval: 3)
        shot("tracks-heading-short")
        XCTAssertLessThanOrEqual(name.frame.maxY, analyze.frame.minY + 1, "the name has a line of its own over Analyze")
        launch("--tracks", "--keys-missing", "--long-album")
        XCTAssertTrue(analyze.appears(within: 3))
        Thread.sleep(forTimeInterval: 3)
        shot("tracks-heading-long")
        XCTAssertEqual(name.label, "Low Tide Sessions, Recorded Live at the Harbour Hall")
        XCTAssertGreaterThan(name.frame.height, 30, "a long name wraps to two lines")
        XCTAssertLessThanOrEqual(name.frame.maxY, analyze.frame.minY + 1)
    }

    /// The track list of an album with an album artist names each song's artist, also on a small screen.
    func testTracksOfAnAlbumOfSeveralArtistsNameEachArtist() {
        launch("--tracks", "--compilation")
        XCTAssertTrue(element("tracks").appears(within: 3))
        Thread.sleep(forTimeInterval: 2)
        shot("tracks-several-artists")
        XCTAssertTrue(app.staticTexts["Mira Os"].exists)
        XCTAssertTrue(app.staticTexts["June Harlow"].exists)
        XCTAssertTrue(element("track-Northbound").exists, "a song without an album artist stays in the album")
    }

    /// The songs of the mock album, top to bottom as the track list shows them.
    private func trackOrder() -> [String] {
        ["Paper Lanterns", "Salt and Cedar", "Northbound", "Glass Orchard"].sorted {
            element("track-\($0)").frame.minY < element("track-\($1)").frame.minY
        }
    }

    /// Shuffle beside the list's name draws a new order on each tap, and Save order shows once the order differs from
    /// the album's. Saving makes it the album's order, which then plays without a shuffle.
    func testShuffleOnTracksOffersSaveOrderThatKeepsTheOrder() {
        launch("--tracks")
        let shuffle = element("shuffle")
        XCTAssertTrue(shuffle.appears(within: 3))
        XCTAssertTrue(value("shuffle").isEmpty)
        XCTAssertEqual(trackOrder(), ["Paper Lanterns", "Salt and Cedar", "Northbound", "Glass Orchard"])
        let save = element("save-order")
        // A shuffle of three songs after the one that plays comes out in the album's order once in six.
        for _ in 0 ..< 10 where !save.exists {
            shuffle.tap()
            _ = save.appears(within: 1)
        }
        XCTAssertTrue(save.exists, "a shuffled order other than the album's offers Save order")
        XCTAssertEqual(value("shuffle"), "Shuffled")
        let shuffled = trackOrder()
        XCTAssertEqual(shuffled.first, "Paper Lanterns", "the song that plays leads the new order")
        shot("tracks-shuffled")
        save.tap()
        XCTAssertTrue(save.disappears(within: 5))
        waitFor { self.value("shuffle").isEmpty }
        XCTAssertEqual(trackOrder(), shuffled, "the album keeps the saved order as its own")
    }

    /// A long press on Shuffle offers Play in order, which puts the album back in its order while the song plays on.
    func testPlayInOrderFromTheShuffleMenu() {
        launch("--tracks")
        let shuffle = element("shuffle")
        XCTAssertTrue(shuffle.appears(within: 3))
        shuffle.tap()
        waitFor { self.value("shuffle") == "Shuffled" }
        shuffle.press(forDuration: 1.0)
        let inOrder = app.buttons["Play in order"]
        XCTAssertTrue(inOrder.appears(within: 3))
        inOrder.tap()
        waitFor { self.value("shuffle").isEmpty }
        XCTAssertFalse(element("save-order").exists)
        XCTAssertEqual(trackOrder(), ["Paper Lanterns", "Salt and Cedar", "Northbound", "Glass Orchard"])
    }

    /// A list that runs for hours shows its length in hours and minutes, not in thousands of minutes.
    func testTracksLengthReadsInHours() {
        launch("--tracks", "--long-songs")
        let length = element("tracksLength")
        XCTAssertTrue(length.appears(within: 3))
        XCTAssertTrue(length.label.contains("hour"), length.label)
        XCTAssertFalse(length.label.contains(":"), length.label)
    }

    func testTapOnTrackPlaysItAndTurnsBack() {
        launch("--tracks")
        XCTAssertTrue(element("tracks").appears(within: 3))
        element("track-Northbound").tap()
        waitFor { self.element("record").isHittable && self.element("title").label.contains("Northbound") }
    }

    func testPullDownPastTopOfTracksTurnsBack() {
        launch("--tracks")
        let tracks = element("tracks")
        XCTAssertTrue(tracks.appears(within: 3))
        drag(tracks, by: CGVector(dx: 0, dy: 260))
        waitFor { self.element("record").isHittable }
    }

    /// The list's heading doesn't scroll, so a short slide down on it turns back while the list is scrolled anywhere.
    func testSlideDownOnTracksHeadingTurnsBack() {
        launch("--tracks")
        let name = element("tracksName")
        XCTAssertTrue(name.appears(within: 3))
        drag(name, by: CGVector(dx: 0, dy: 90))
        waitFor { self.element("record").isHittable }
    }

    func testSongsButtonTurnsThePage() {
        launch()
        // The waveform shows a moment before the record takes a touch.
        XCTAssertTrue(poll(3) { self.element("record").takesTouch })
        element("songsButton").tap()
        waitFor { !self.element("record").isHittable }
    }

    func testSwipeFromTheEdgesTurnsToTheSongs() {
        for start in [0.003, 0.997] {
            launch()
            XCTAssertTrue(poll(3) { self.element("record").takesTouch })
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.5))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: start < 0.5 ? 0.6 : 0.4, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
            waitFor { !self.element("record").isHittable }
        }
    }
}

// MARK: Lyrics

/// The lyrics under the record and on the full screen, and their buttons.
final class PlayerLyricsTests: PlayerFaceTestCase {

    /// A tap on a line plays the song from a second before the line starts, and leaves a paused song paused.
    func testTapOnLyricSeeksToASecondBeforeIt() {
        launch("--scenario=lyrics", "--paused")
        let line = element("lyric-2")
        XCTAssertTrue(line.appears(within: 4))
        line.tap()
        // The third line starts at 17 seconds.
        waitFor { self.elapsed() == 16 }
        XCTAssertEqual(element("playButton").label, "Play")
    }

    /// Chords in the top row hides and shows the chords over the lines, and the capo under the lyrics moves a fret up or
    /// down while the chords show.
    func testChordsButtonHidesChordsAndCapoSteps() {
        launch("--scenario=lyrics", "--paused", "--lyrics-capo=0")
        let pill = element("lyricsChords")
        XCTAssertTrue(pill.appears(within: 6))
        XCTAssertEqual(value("lyricsChords"), "On")
        element("lyricsCapoUp").tap()
        waitFor { self.element("lyricsCapo").label == "Capo 1" }
        pill.tap()
        waitFor { self.value("lyricsChords") == "Off" }
        XCTAssertFalse(element("lyricsCapoUp").isEnabled)
        pill.tap()
        waitFor { self.value("lyricsChords") == "On" }
        element("lyricsCapoUp").tap()
        waitFor { self.element("lyricsCapo").label == "Capo 2" }
        element("lyricsCapoDown").tap()
        waitFor { self.element("lyricsCapo").label == "Capo 1" }
        element("lyricsCapo").doubleTap()
        waitFor { self.element("lyricsCapo").label == "No capo" }
    }

    /// A swipe sideways that starts and ends over a line brings the record back, and the song stays where it was, since
    /// the finger that lifts over the line was a swipe, not a tap on it.
    func testSwipeSidewaysOverALineBringsRecordBackWithoutPlayingFromIt() {
        launch("--scenario=lyrics", "--paused", "--seek=30")
        let line = element("lyric-4")
        XCTAssertTrue(line.appears(within: 4))
        waitFor { self.elapsed() == 30 }
        let start = line.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 120, dy: 0)), withVelocity: .default, thenHoldForDuration: 0)
        XCTAssertTrue(element("record").appears(within: 3))
        // The fifth line starts at 26 seconds, so a tap on it would have played from 25.
        XCTAssertEqual(elapsed(), 30)
    }

    /// Lines that a finger scrolled stay there while the song plays on, and scroll back to the current line after 10
    /// seconds without a touch.
    func testScrolledLyricsStayUntilTenSecondsWithoutATouch() {
        launch("--scenario=lyrics", "--long-lyrics", "--seek=20")
        let lyrics = element("lyrics")
        // The third line starts at 17 seconds.
        XCTAssertTrue(element("lyric-2").appears(within: 4))
        let start = lyrics.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -400)), withVelocity: .slow, thenHoldForDuration: 0.1)
        func shown(_ id: String) -> Bool {
            let line = element(id)
            return line.exists && line.frame.midY > lyrics.frame.minY && line.frame.midY < lyrics.frame.maxY
        }
        waitFor { shown("lyric-10") }
        Thread.sleep(forTimeInterval: 1)
        let scrolled = element("lyric-10").frame.midY
        // A line later in the song, lines that follow it would be back near the fourth one.
        Thread.sleep(forTimeInterval: 6)
        XCTAssertEqual(element("lyric-10").frame.midY, scrolled, accuracy: 40, "the lyrics scrolled back before 10 seconds")
        XCTAssertGreaterThan(elapsed(), 25)
        // The lines scroll back after 30.5 seconds, where the sixth line starts, with the seventh under it.
        waitFor(timeout: 10) { self.element("lyric-10").frame.midY > scrolled + 80 && shown("lyric-6") }
    }

    /// The lines scroll with a swipe up or down, so a swipe up or down that starts on the title over them brings the
    /// record back.
    func testSwipeDownFromTheTitleBringsRecordBack() {
        launch("--scenario=lyrics")
        let title = element("topTitle")
        XCTAssertTrue(title.appears(within: 4))
        drag(title, by: CGVector(dx: 0, dy: 160))
        XCTAssertTrue(element("record").appears(within: 3))
        XCTAssertTrue(element("title").exists)
    }

    /// The chevron over the key brings the record back, and so does a swipe up on the row under it, which leaves the key
    /// as it was when it starts on Key up.
    func testChevronAndSwipeUpOnTheRowBringRecordBack() {
        launch("--scenario=lyrics", "--paused")
        XCTAssertTrue(element("lyricsClose").appears(within: 4))
        let key = value("keyPill")
        element("lyricsClose").tap()
        XCTAssertTrue(element("record").appears(within: 3))
        for id in ["keyPill", "keyUp"] {
            drag(element("record"), by: CGVector(dx: 0, dy: 200))
            XCTAssertTrue(element("lyricsClose").appears(within: 3))
            Thread.sleep(forTimeInterval: 0.6)
            drag(element(id), by: CGVector(dx: 0, dy: -120))
            XCTAssertTrue(element("record").appears(within: 3), id)
            XCTAssertEqual(value("keyPill"), key, id)
        }
    }

    /// The lyrics take most of the screen, between the title in the top row and the row of the capo, the key and the
    /// timing. Share waits in the open dock between the 30 second skips.
    func testLyricsTakeTheRoomAndTheDockHasShare() {
        launch("--scenario=lyrics", "--paused", "--seek=60")
        let lyrics = element("lyrics")
        XCTAssertTrue(lyrics.appears(within: 4))
        waitFor { lyrics.frame.height > self.app.frame.height * 0.5 }
        XCTAssertTrue(element("topTitle").label.contains("Paper Lanterns"))
        XCTAssertFalse(element("title").exists)
        XCTAssertLessThanOrEqual(lyrics.frame.maxY, element("keyPill").frame.minY + 1)
        XCTAssertEqual(element("keyPill").frame.midX, app.frame.midX, accuracy: 2)
        element("dockHandle").tap()
        XCTAssertTrue(element("back30").appears(within: 3))
        element("back30").tap()
        waitFor { self.elapsed() == 30 }
        element("shareButton").tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].appears(within: 6))
    }

    func testTapOnFullScreenLyricSeeksToASecondBeforeIt() {
        launch("--scenario=lyrics", "--lyrics-full", "--paused", "--seek=30")
        XCTAssertTrue(element("lyricsFull").appears(within: 4))
        let line = element("lyric-6")
        XCTAssertTrue(line.appears(within: 3))
        line.tap()
        // The seventh line starts at 35 seconds.
        waitFor { self.elapsed() == 34 }
    }

    /// A tap away from the lines plays or pauses: before the first line is sung, the space above it has no line.
    func testTapOnLyricsPlaysAndPauses() {
        launch("--scenario=lyrics")
        let lyrics = element("lyrics")
        XCTAssertTrue(element("lyric-0").appears(within: 4))
        let play = element("playButton")
        waitFor { play.label == "Pause" }
        let above = lyrics.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        above.tap()
        waitFor { play.label == "Play" }
        above.tap()
        waitFor { play.label == "Pause" }
    }

    func testTapOnFullScreenLyricsPlaysAndPauses() {
        launch("--scenario=lyrics", "--lyrics-full")
        let full = element("lyricsFull")
        XCTAssertTrue(element("lyric-0").appears(within: 4))
        let play = element("playButton")
        waitFor { play.label == "Pause" }
        full.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06)).tap()
        waitFor { play.label == "Play" }
    }

    /// The full screen lyrics open on the line that the disc showed, far down the song, without scrolling there from
    /// the first line: no look at the lyrics while they zoom in finds the first line on screen.
    func testFullScreenLyricsOpenOnTheCurrentLine() {
        launch("--scenario=lyrics", "--long-lyrics", "--seek=100", "--paused", "--animations")
        // The 21st line starts at 98 seconds.
        XCTAssertTrue(element("lyric-20").appears(within: 4))
        element("lyrics").pinch(withScale: 2.5, velocity: 2)
        let full = element("lyricsFull")
        XCTAssertTrue(full.appears(within: 3))
        let deadline = Date().addingTimeInterval(1.5)
        var looks = 0
        while Date() < deadline {
            // One snapshot for each look, so the area and the lines are read at the same moment. While the zoom runs,
            // both faces hold the line, drawn at another scale, and every copy of it is checked.
            guard let snapshot = try? app.snapshot() else { continue }
            var frames: [String: [CGRect]] = [:]
            func collect(_ element: XCUIElementSnapshot) {
                if ["lyricsFull", "lyric-0", "lyric-20"].contains(element.identifier) {
                    frames[element.identifier, default: []].append(element.frame)
                }
                element.children.forEach(collect)
            }
            collect(snapshot)
            guard let area = frames["lyricsFull"]?.first else { XCTFail("the full screen lyrics closed"); break }
            for line in frames["lyric-0"] ?? [] {
                XCTAssertFalse(line.intersects(area), "the first line is on screen: \(line) in \(area)")
            }
            let current = frames["lyric-20"] ?? []
            XCTAssertFalse(current.isEmpty, "no face holds the current line")
            for line in current {
                XCTAssertTrue(line.midY > area.minY && line.midY < area.maxY, "the current line is off screen: \(line) in \(area)")
            }
            looks += 1
        }
        XCTAssertGreaterThan(looks, 2)
        // The zoom ends with the disc's lyrics gone.
        XCTAssertTrue(element("lyrics").disappears(within: 2))
    }

    func testKeyPillHidesTheShiftBeforeTheKeyChanges() {
        launch("--scenario=lyrics")
        XCTAssertTrue(element("lyrics").appears(within: 4))
        XCTAssertTrue(element("keyPill").appears(within: 3))
        XCTAssertFalse(value("keyPill").contains("0"))
        element("keyUp").tap()
        waitFor { self.value("keyPill").contains("+1") }
    }

    /// Holding Key up under the lyrics jumps an octave, and a tap on Key down still steps one semitone.
    func testHoldingKeyUpJumpsAnOctave() {
        launch("--scenario=lyrics")
        XCTAssertTrue(element("lyrics").appears(within: 4))
        XCTAssertTrue(element("keyPill").appears(within: 3))
        element("keyUp").press(forDuration: 0.9)
        waitFor { self.value("keyPill").contains("+12") }
        element("keyDown").tap()
        waitFor { self.value("keyPill").contains("+11") }
    }

    /// A long press on the ring opens the key's menu: Octave up moves the key up 12 semitones, Relative key names it in
    /// the other mode, and Reset key puts the song's key back.
    func testKeyMenuOnTheRing() {
        launch()
        let ring = element("ring")
        waitFor { self.value("ring") == "E major, 0" }
        point(on: ring, slot: 0).press(forDuration: 1.0)
        let up = app.buttons["Octave up"]
        XCTAssertTrue(up.appears(within: 3))
        up.tap()
        waitFor { self.value("ring") == "E major, +12" }
        point(on: ring, slot: 0).press(forDuration: 1.0)
        XCTAssertTrue(app.buttons["Octave down"].appears(within: 3))
        XCTAssertFalse(app.buttons["Octave up"].isEnabled)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Relative key'")).firstMatch.tap()
        waitFor { self.value("ring") == "C♯ minor, +12" }
        point(on: ring, slot: 0).press(forDuration: 1.0)
        let reset = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reset key'")).firstMatch
        XCTAssertTrue(reset.appears(within: 3))
        reset.tap()
        waitFor { self.value("ring") == "E major, 0" }
        // The Key row opens the twelve keys, and a pick plays the song in that key. Key down and Key up under the title
        // have names that start the same way.
        point(on: ring, slot: 0).press(forDuration: 1.0)
        let keys = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Key' AND identifier != 'keyDown' AND identifier != 'keyUp'")).firstMatch
        XCTAssertTrue(keys.appears(within: 3))
        keys.tap()
        let g = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'G major'")).firstMatch
        XCTAssertTrue(g.appears(within: 3))
        g.tap()
        waitFor { self.value("ring") == "G major, +3" }
        // Lock key is a row of the menu too, once the key is changed.
        point(on: ring, slot: 0).press(forDuration: 1.0)
        let lock = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Lock key'")).firstMatch
        XCTAssertTrue(lock.appears(within: 3))
        XCTAssertTrue(lock.isEnabled)
    }

    func testLyricsRetryAfterUnavailable() {
        launch("--scenario=lyrics", "--lyrics-unavailable")
        let retry = element("lyricsRetry")
        XCTAssertTrue(retry.appears(within: 4))
        retry.tap()
        XCTAssertTrue(element("lyric-0").appears(within: 4))
        #if APPSTORE
            XCTAssertFalse(element("lyricsCredit").exists)
        #else
            XCTAssertTrue(element("lyricsCredit").exists)
        #endif
    }

    func testLyricsThatNoSourceHasAreTranscribed() {
        launch("--scenario=lyrics", "--mock-write")
        // The mock writes them in 6 seconds, with its progress in the pill.
        let writing = element("lyricsWriting")
        XCTAssertTrue(writing.appears(within: 4))
        XCTAssertTrue(writing.label.hasPrefix("Transcribing lyrics"), writing.label)
        XCTAssertTrue(element("lyric-0").appears(within: 10))
        XCTAssertEqual(element("lyricsCredit").label, "Transcribed by Apple speech")
        XCTAssertFalse(element("lyricsRetry").exists)
    }

    func testFailedTranscriptionRetries() {
        launch("--scenario=lyrics", "--mock-write", "--lyrics-write-failed")
        XCTAssertTrue(element("lyricsWriteFailed").appears(within: 5))
        XCTAssertEqual(element("lyricsWriteFailed").label, "Transcribe failed")
        element("lyricsWriteRetry").tap()
        XCTAssertTrue(element("lyric-0").appears(within: 10))
        XCTAssertFalse(element("lyricsWriteFailed").exists)
    }

    func testFailedTranscriptionDismisses() {
        launch("--scenario=lyrics", "--mock-write", "--lyrics-write-failed")
        let dismiss = element("lyricsWriteDismiss")
        XCTAssertTrue(dismiss.appears(within: 5))
        dismiss.tap()
        XCTAssertTrue(element("lyricsRetry").appears(within: 3))
        XCTAssertFalse(element("lyricsWriteFailed").exists)
    }

    func testPinchOutOnLyricsFillsTheScreen() {
        launch("--scenario=lyrics")
        let lyrics = element("lyrics")
        XCTAssertTrue(lyrics.appears(within: 4))
        lyrics.pinch(withScale: 2.5, velocity: 2)
        XCTAssertTrue(element("lyricsFull").appears(within: 3))
        waitFor { !self.element("ring").exists }
        XCTAssertTrue(element("lyric-1").exists)
        let close = element("closeLyrics")
        XCTAssertTrue(close.exists)
        close.tap()
        XCTAssertTrue(element("ring").appears(within: 3))
        XCTAssertTrue(element("lyrics").exists)
        XCTAssertTrue(element("songsButton").exists)
    }

    func testPinchInClosesFullScreenLyrics() {
        launch("--scenario=lyrics", "--lyrics-full")
        let full = element("lyricsFull")
        XCTAssertTrue(full.appears(within: 4))
        XCTAssertFalse(element("ring").exists)
        full.pinch(withScale: 0.4, velocity: -2)
        XCTAssertTrue(element("ring").appears(within: 3))
        waitFor { !self.element("lyricsFull").exists }
    }

    func testFullScreenLyricsHaveOnlyTheLines() {
        launch("--scenario=lyrics", "--lyrics-full")
        XCTAssertTrue(element("lyricsFull").appears(within: 4))
        XCTAssertTrue(element("lyric-1").exists)
        XCTAssertFalse(element("keyUp").exists)
        XCTAssertFalse(element("lyricsCredit").exists)
    }

    func testKeyButtonsUnderLyrics() {
        launch("--scenario=lyrics")
        let up = element("keyUp")
        XCTAssertTrue(up.appears(within: 4))
        up.tap()
        up.tap()
        waitFor { self.value("keyPill").contains("+2") }
        element("keyDown").tap()
        waitFor { self.value("keyPill").contains("+1") }
        // A double tap on the key in the middle of the row sets the song back to its key.
        element("keyPill").doubleTap()
        waitFor { !self.value("keyPill").contains("+") }
        XCTAssertFalse(element("lyricsVocals").exists)
    }

    func testSingingButtonsUnderLyrics() {
        launch("--scenario=lyrics", "--seek=60")
        waitFor { self.elapsed() >= 60 }
        // The 30 second skips are in the open dock.
        element("dockHandle").tap()
        XCTAssertTrue(poll(3) { self.element("forward30").takesTouch })
        let before = elapsed()
        element("forward30").tap()
        waitFor { self.elapsed() >= before + 29 }
        element("back30").tap()
        waitFor { self.elapsed() < before + 10 }
        // The mock separates the stems first, and the button shows its progress until the vocals turn off.
        element("vocalsButton").tap()
        waitFor { self.value("vocalsButton") == "Off" }
    }

    /// A long press on Vocals starts the song again without its vocals, and the record turns to the lyrics.
    func testLongPressOnVocalsShowsLyricsFromTheBeginning() {
        launch("--seek=60")
        waitFor { self.elapsed() >= 60 }
        XCTAssertTrue(poll(3) { self.element("record").takesTouch })
        XCTAssertFalse(element("lyrics").exists)
        element("vocalsButton").press(forDuration: 0.8)
        XCTAssertTrue(element("lyrics").appears(within: 4))
        waitFor { self.value("vocalsButton") == "Off" }
        waitFor { self.elapsed() < 20 }
    }

    func testClosedFullScreenLyricsComeBackOnTheDisc() {
        launch("--scenario=lyrics", "--lyrics-full")
        XCTAssertTrue(element("lyricsFull").appears(within: 4))
        element("closeLyrics").tap()
        let lyrics = element("lyrics")
        XCTAssertTrue(lyrics.appears(within: 3))
        lyrics.swipeRight()
        XCTAssertTrue(element("record").appears(within: 3))
        drag(element("record"), by: CGVector(dx: 0, dy: 200))
        XCTAssertTrue(element("lyrics").appears(within: 3))
        XCTAssertFalse(element("lyricsFull").exists)
    }
}

// MARK: Waveform

/// The waveform's loop, the song title and the key ring.
final class PlayerRingTests: PlayerFaceTestCase {

    func testLoopMarksThePartPlayedInHoney() {
        // The mock song is 197 seconds long, so 12 seconds of it are about 22 points of the waveform.
        launch("--loop=10-30", "--seek=22", "--paused")
        let looped = honeyColumns(in: element("waveform"))
        launch("--seek=22", "--paused")
        let plain = honeyColumns(in: element("waveform"))
        XCTAssertGreaterThan(looped, 40, "honey columns with a loop")
        XCTAssertLessThan(plain, 8, "honey columns without a loop")
    }

    func testLoopWithoutAnEndMarksWhatThePlayheadPassed() {
        launch("--loop-start=10", "--seek=22", "--paused")
        // The hook starts the loop 400 ms after the waveform loads its bars.
        waitFor { self.value("waveform").contains("loop from") }
        XCTAssertGreaterThan(honeyColumns(in: element("waveform")), 40)
    }

    // MARK: Song title

    func testSwipeOnTitleChangesSong() {
        launch()
        let title = element("title")
        waitFor { title.label.contains("Paper Lanterns") }
        title.swipeLeft()
        waitFor { title.label.contains("Salt and Cedar") }
        title.swipeRight()
        waitFor { title.label.contains("Paper Lanterns") }
    }

    /// A flick of the record with animations on: the record flies off, the ring shrinks into a line and grows back for
    /// the next song, and its keys answer again once it is whole.
    func testFlickOnRecordFliesToTheNextSong() {
        launch("--animations")
        let record = element("record")
        let title = element("title")
        waitFor { title.label.contains("Paper Lanterns") }
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
            .press(forDuration: 0.02, thenDragTo: record.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        waitFor(timeout: 2) { title.label.contains("Salt and Cedar") }
        sleep(2)
        point(on: element("ring"), slot: 1).tap()
        waitFor { !self.value("ring").hasSuffix(", 0") }
    }

    func testSwipeBackGoesToThePreviousSongAfterAFewSeconds() {
        launch("--animations")
        let record = element("record")
        let title = element("title")
        waitFor { title.label.contains("Paper Lanterns") }
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
            .press(forDuration: 0.02, thenDragTo: record.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        waitFor(timeout: 2) { title.label.contains("Salt and Cedar") }
        // Past the 3 seconds after which the Lock Screen's Previous starts the song over.
        sleep(5)
        record.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
            .press(forDuration: 0.02, thenDragTo: record.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        waitFor(timeout: 2) { title.label.contains("Paper Lanterns") }
    }

    func testTitleInTopRow() {
        launch("--title=top")
        XCTAssertTrue(element("topTitle").appears(within: 3))
        XCTAssertTrue(element("topTitle").label.contains("Paper Lanterns"))
        XCTAssertFalse(element("title").exists)
    }

    // MARK: Ring

    func testDragAlongTheRingLeavesTheKey() {
        launch()
        let ring = element("ring")
        waitFor { self.value("ring") == "E major, 0" }
        // From the top slice to two slices clockwise: the ring is no dial, so nothing changes.
        point(on: ring, slot: 0).press(forDuration: 0.05, thenDragTo: point(on: ring, slot: 2), withVelocity: .slow, thenHoldForDuration: 0.1)
        sleep(1)
        XCTAssertEqual(value("ring"), "E major, 0")
        XCTAssertEqual(value("keyPill"), "E major")
    }

    func testTapOnSlicePicksItsKey() {
        launch()
        let ring = element("ring")
        point(on: ring, slot: 1).tap()
        waitFor { self.value("ring").hasPrefix("B major") }
        element("keyPill").doubleTap()
        waitFor { self.value("ring") == "E major, 0" }
    }

    func testFlickTurnsKeysToRelatives() {
        launch()
        let ring = element("ring")
        let start = point(on: ring, slot: 0)
        start.press(forDuration: 0.01, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -70)), withVelocity: .fast, thenHoldForDuration: 0)
        sleep(1)
        // A tap on the song's own slice now picks it in the other mode.
        point(on: ring, slot: 0).tap()
        waitFor { self.value("ring") == "C♯ minor, 0" }
    }

    func testFlickDownOnAnyKeyTurnsKeysToRelatives() {
        launch()
        let ring = element("ring")
        waitFor { self.value("ring") == "E major, 0" }
        let start = point(on: ring, slot: 3)
        start.press(forDuration: 0.01, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 70)), withVelocity: .fast, thenHoldForDuration: 0)
        sleep(1)
        XCTAssertEqual(value("ring"), "E major, 0")
        point(on: ring, slot: 0).tap()
        waitFor { self.value("ring") == "C♯ minor, 0" }
    }
}

// MARK: Dock

/// The dock's handle, waveform and buttons.
final class PlayerDockTests: PlayerFaceTestCase {

    func testHandleOpensAndClosesTheDock() {
        launch()
        let handle = element("dockHandle")
        waitFor { self.value("dockHandle") == "Closed" }
        handle.tap()
        waitFor { self.value("dockHandle") == "Open" }
        XCTAssertTrue(element("tempo").appears(within: 2))
        drag(handle, by: CGVector(dx: 0, dy: 300))
        waitFor { self.value("dockHandle") == "Closed" }
        drag(handle, by: CGVector(dx: 0, dy: -300))
        waitFor { self.value("dockHandle") == "Open" }
    }

    /// A slide on Play changes the volume and nothing else, with the dock closed and open, and a tap still plays and pauses.
    func testSlideOnPlayChangesTheVolume() {
        launch()
        let play = element("playButton")
        waitFor { play.label == "Pause" && self.value("playButton") == "Volume 60%" }
        for dock in ["Closed", "Open"] {
            if dock == "Open" { element("dockHandle").tap() }
            waitFor { self.value("dockHandle") == dock }
            let before = volume()
            drag(play, by: CGVector(dx: 0, dy: -50))
            waitFor { self.volume() > before + 10 }
            let raised = volume()
            drag(play, by: CGVector(dx: 0, dy: 90))
            waitFor { self.volume() < raised - 25 }
            XCTAssertEqual(play.label, "Pause", "a slide doesn't pause the song")
            XCTAssertEqual(value("dockHandle"), dock, "a slide on Play leaves the dock alone")
            play.tap()
            waitFor { play.label == "Play" }
            play.tap()
            waitFor { play.label == "Pause" }
        }
    }

    /// Beside the record, a slide straight up or down changes the volume from the edge of the screen to the key ring, with
    /// Scratch to shuffle off too. Other slides there leave the volume alone, and so do the record and the lyrics.
    func testSlideBesideTheRecordChangesTheVolume() {
        launch("--scratch-off")
        let play = element("playButton"), ring = element("ring")
        waitFor { play.label == "Pause" && self.value("playButton") == "Volume 60%" }
        let frame = ring.frame, screen = app.frame.width, key = value("ring")
        func slide(from x: CGFloat, _ y: CGFloat, by offset: CGVector) {
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(offset), withVelocity: .default, thenHoldForDuration: 0.05)
        }
        slide(from: 12, frame.midY, by: CGVector(dx: 0, dy: -60))
        shot("volume-beside-the-record")
        waitFor { self.volume() > 75 }
        let raised = volume()
        slide(from: screen - 12, frame.midY, by: CGVector(dx: 0, dy: 90))
        waitFor { self.volume() < raised - 25 }
        let lowered = volume()
        // A few points outside the ring, whose keys turn over at a flick up or down.
        let outside = (frame.width / 2 + 7) * 0.5.squareRoot()
        slide(from: frame.midX + outside, frame.midY - outside, by: CGVector(dx: 0, dy: -60))
        waitFor { self.volume() > lowered + 15 }
        point(on: ring, slot: 0).tap()
        XCTAssertFalse(poll(1) { self.value("ring") != key }, "the keys turned over: \(value("ring"))")
        XCTAssertEqual(play.label, "Pause")

        let level = volume()
        slide(from: 30, frame.maxY - 20, by: CGVector(dx: 40, dy: -60))
        slide(from: 30, frame.maxY - 20, by: CGVector(dx: 80, dy: 0))
        drag(element("record"), by: CGVector(dx: 0, dy: 200))
        XCTAssertTrue(element("lyrics").appears(within: 3))
        slide(from: 30, frame.midY, by: CGVector(dx: 0, dy: -90))
        slide(from: screen - 12, frame.midY, by: CGVector(dx: 0, dy: 90))
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(volume(), level)
    }

    private func volume() -> Int { Int(value("playButton").filter(\.isNumber)) ?? -1 }

    func testDragOnTheDockBackgroundOpensAndClosesIt() {
        launch()
        let play = element("playButton")
        XCTAssertTrue(play.appears(within: 4))
        waitFor { self.value("dockHandle") == "Closed" }
        // Over the middle of the clocks, just above the play button, where nothing is a control.
        let clocks = play.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.25))
        clocks.press(forDuration: 0.05, thenDragTo: clocks.withOffset(CGVector(dx: 0, dy: -300)), withVelocity: .default, thenHoldForDuration: 0.1)
        waitFor { self.value("dockHandle") == "Open" }
        // A tap there does nothing to the dock.
        let open = play.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: -0.25))
        open.tap()
        XCTAssertEqual(value("dockHandle"), "Open")
        // The strip across the top of the dock, far from the handle in its middle, drags it closed.
        let strip = element("dockHandle").coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5))
        strip.press(forDuration: 0.05, thenDragTo: strip.withOffset(CGVector(dx: 0, dy: 300)), withVelocity: .default, thenHoldForDuration: 0.1)
        waitFor { self.value("dockHandle") == "Closed" }
    }

    func testThinWaveformUnderFullScreenLyrics() {
        launch("--scenario=lyrics", "--lyrics-full")
        let wave = element("waveform")
        XCTAssertTrue(wave.appears(within: 4))
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let thin = wave.frame.height
        // The lyrics keep the thin waveform out of the full screen, and the record has the tall one.
        element("closeLyrics").tap()
        XCTAssertTrue(element("lyrics").appears(within: 3))
        XCTAssertEqual(wave.frame.height, thin, accuracy: 2)
        element("lyrics").swipeRight()
        // The bars go from 26 points tall back to 64.
        waitFor { wave.frame.height > thin + 30 }
    }

    func testTapOnWaveformSeeks() {
        launch()
        let wave = element("waveform")
        XCTAssertTrue(wave.appears(within: 3))
        wave.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitFor { (80 ..< 120).contains(self.elapsed()) }
    }

    func testHoldAndSlideOnWaveformMakesLoop() {
        launch()
        let wave = element("waveform")
        XCTAssertTrue(wave.appears(within: 3))
        let start = wave.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        start.press(forDuration: 0.7, thenDragTo: wave.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.1)
        waitFor { self.value("waveform").contains("loop") }
        XCTAssertEqual(value("loopButton"), "On")
    }

    func testPinchZoomsWaveform() {
        launch()
        let wave = element("waveform")
        XCTAssertTrue(wave.appears(within: 3))
        wave.pinch(withScale: 3, velocity: 2)
        waitFor { self.value("waveform").hasSuffix("x") }
    }

    func testTransportButtons() {
        launch("--seek=30")
        waitFor { self.elapsed() >= 30 }
        let before = elapsed()
        element("forward5").tap()
        waitFor { self.elapsed() >= before + 4 }
        element("back5").tap()
        waitFor { self.elapsed() < before + 4 }
        element("playButton").tap()
        waitFor { self.element("playButton").label == "Play" }
    }

    // The way back (a second swipe, up or down) was checked by hand on a simulator: a second synthesized drag on these
    // buttons doesn't reach the app in a UI test.
    /// The lyrics face has its own 30 second buttons in the dock, so the skip buttons change to the songs while it shows and back to
    /// 5 seconds after it, without a change to Skip buttons.
    func testLyricsTurnSkipButtonsToSongs() {
        launch()
        XCTAssertTrue(app.staticTexts["Paper Lanterns"].appears(within: 4))
        drag(element("record"), by: CGVector(dx: 0, dy: 200))
        XCTAssertTrue(element("lyrics").appears(within: 3))
        Thread.sleep(forTimeInterval: 0.6)
        // The place of Forward 5 seconds plays the next song while the lyrics show.
        element("forward5").tap()
        XCTAssertTrue(app.staticTexts["Salt and Cedar"].appears(within: 4))
        element("lyrics").swipeRight()
        XCTAssertTrue(element("record").appears(within: 3))
        Thread.sleep(forTimeInterval: 0.6)
        let before = elapsed()
        element("forward5").tap()
        waitFor { self.elapsed() >= before + 4 }
        XCTAssertTrue(app.staticTexts["Salt and Cedar"].exists)
    }

    func testSwipeOnSkipButtonsFlipsThemToSongs() {
        launch()
        flick(element("back5"), dy: -80)
        // UI tests list the turned-away pair too, as a pair that no touch reaches.
        waitFor { self.element("nextSong").isHittable && self.element("previousSong").isHittable && !self.element("forward5").isHittable }
    }

    func testSongButtonsGoToTheNextAndPreviousSong() {
        launch("--skip-buttons=songs")
        XCTAssertTrue(app.staticTexts["Paper Lanterns"].appears(within: 4))
        element("nextSong").tap()
        XCTAssertTrue(app.staticTexts["Salt and Cedar"].appears(within: 4))
        element("previousSong").tap()
        XCTAssertTrue(app.staticTexts["Paper Lanterns"].appears(within: 4))
    }

    func testLoopButtonSetsLoopAndLongPressRepeats() {
        launch()
        let loop = element("loopButton")
        loop.tap()
        waitFor { self.value("loopButton") == "Started" }
        sleep(1)
        loop.tap()
        waitFor { self.value("loopButton") == "On" && self.value("waveform").contains("loop") }
        loop.tap()
        waitFor { !self.value("waveform").contains("loop") }
        loop.press(forDuration: 0.8)
        waitFor { self.value("record") == "Repeat song" }
    }

    func testVocalsButtonTurnsVocalsOff() {
        launch("--scenario=dock")
        element("vocalsButton").tap()
        waitFor { self.value("stem-vocals") == "0%" }
        element("vocalsButton").tap()
        waitFor { self.value("stem-vocals") == "100%" }
    }
}

// MARK: Tempo

/// The tempo, the instruments and the top row's buttons.
final class PlayerInstrumentTests: PlayerFaceTestCase {

    func testTempoStepsSlideAndDoubleTap() {
        launch("--scenario=dock")
        let tempo = element("tempo")
        XCTAssertTrue(tempo.appears(within: 3))
        waitFor { self.value("tempo") == "96 BPM, 1x" }
        element("tempo+1").tap()
        waitFor { self.value("tempo") == "97 BPM, 1.01x" }
        element("tempo-5").tap()
        waitFor { self.value("tempo") == "92 BPM, 0.96x" }
        tempo.doubleTap()
        waitFor { self.value("tempo") == "96 BPM, 1x" }
        drag(tempo, by: CGVector(dx: 60, dy: 0))
        waitFor { self.speed() > 1.04 }
        // On the top of the button, which the dock's handle once covered, so the tap closed the dock.
        element("resetTempo").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        waitFor { self.value("tempo") == "96 BPM, 1x" }
        // A slide up or down changes the speed as a slide sideways does. The finger rests a moment first, as on the
        // instruments, since the dock's scroll view takes a drag up or down that moves at once.
        drag(tempo, by: CGVector(dx: 0, dy: -60), press: 0.2)
        waitFor { self.speed() > 1.04 }
        let faster = speed()
        drag(tempo, by: CGVector(dx: 0, dy: 120), press: 0.2)
        waitFor { self.speed() < faster - 0.1 }
        element("resetTempo").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitFor { self.value("tempo") == "96 BPM, 1x" }
    }

    /// A long press on the BPM opens the tempo's menu: Double time doubles the reading and Half time halves it, with the
    /// speed and the dock left as they were.
    func testTempoMenuHalvesAndDoubles() {
        launch("--scenario=dock")
        let tempo = element("tempo")
        XCTAssertTrue(tempo.appears(within: 3))
        waitFor { self.value("tempo") == "96 BPM, 1x" }
        let row = { (name: String) in self.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch }
        tempo.press(forDuration: 1.0)
        XCTAssertTrue(row("Double time").appears(within: 3))
        row("Double time").tap()
        waitFor { self.value("tempo") == "192 BPM, 1x" }
        tempo.press(forDuration: 1.0)
        XCTAssertTrue(row("Half time").appears(within: 3))
        row("Half time").tap()
        waitFor { self.value("tempo") == "96 BPM, 1x" }
        tempo.press(forDuration: 1.0)
        XCTAssertTrue(row("Half time").appears(within: 3))
        row("Half time").tap()
        waitFor { self.value("tempo") == "48 BPM, 1x" }
        XCTAssertEqual(value("dockHandle"), "Open")
    }

    // MARK: Instruments

    func testSlideOnInstrumentSetsVolume() {
        launch("--scenario=dock")
        let bass = element("stem-bass")
        XCTAssertTrue(bass.appears(within: 3))
        // The first 8 points only start the slide, and a synthesized drag reports its moves unevenly, so the slides are
        // long and the checks leave room. The finger rests a moment first, as it does on a slide: the instruments sit
        // in the dock's scroll view, which takes a drag that moves at once.
        drag(bass, by: CGVector(dx: 0, dy: -70), press: 0.2)
        waitFor { (self.percent("stem-bass") ?? 0) > 110 }
        let raised = percent("stem-bass") ?? 0
        drag(bass, by: CGVector(dx: 0, dy: 120), press: 0.2)
        waitFor { (self.percent("stem-bass") ?? 100) < raised - 40 }
    }

    func testTapOnInstrumentMutesAndPlays() {
        launch("--scenario=dock")
        let drums = element("stem-drums")
        XCTAssertTrue(drums.appears(within: 3))
        drums.tap()
        waitFor { self.value("stem-drums") == "0%" }
        sleep(1)
        drums.tap()
        waitFor { self.value("stem-drums") == "100%" }
    }

    func testLongPressSolosAndTranscribes() {
        launch("--scenario=dock")
        let vocals = element("stem-vocals")
        XCTAssertTrue(vocals.appears(within: 3))
        XCTAssertEqual(element("transcribe").label, "Transcribe")
        vocals.press(forDuration: 0.9)
        waitFor { self.value("stem-bass") == "0%" && self.value("stem-vocals") == "100%" }
        waitFor { self.element("transcribe").label == "Transcribe vocals" }
        element("transcribe").tap()
        XCTAssertTrue(element("notes").appears(within: 4))
        waitFor { self.value("dockHandle") == "Closed" }
        let close = element("closeNotes")
        XCTAssertTrue(close.appears(within: 3))
        close.tap()
        XCTAssertTrue(element("record").appears(within: 3))
    }

    func testTranscribePillOpensTheWideButton() {
        launch("--scenario=dock", "--transcribe-seen=3")
        let pill = element("transcribePill")
        XCTAssertTrue(pill.appears(within: 3))
        XCTAssertFalse(element("transcribe").exists)
        pill.tap()
        let wide = element("transcribe")
        XCTAssertTrue(wide.appears(within: 2))
        XCTAssertTrue(wide.isHittable)
        // The wide button shows its hint even with no instrument picked.
        XCTAssertEqual(wide.label, "Transcribe")
        XCTAssertFalse(element("transcribePill").exists)
    }

    /// With one instrument playing alone, the wide button shows in place of the pill, ready to transcribe it.
    func testInstrumentAloneShowsTheWideTranscribeButton() {
        launch("--scenario=dock", "--transcribe-seen=3", "--solo=vocals")
        XCTAssertTrue(element("transcribe").appears(within: 3))
        XCTAssertFalse(element("transcribePill").exists)
    }

    func testWaveformShowsTheInstrumentsThatPlay() {
        launch("--scenario=dock")
        let vocals = element("stem-vocals")
        XCTAssertTrue(vocals.appears(within: 3))
        XCTAssertFalse(value("waveform").contains("showing"))
        // Alone, the vocals take the whole waveform once the stems are separated.
        vocals.press(forDuration: 0.9)
        waitFor(timeout: 6) { self.value("waveform").hasSuffix("showing Vocals") }
        // The guitar comes back in a row of its own, and a tap on that lower row still moves the song.
        element("stem-guitar").tap()
        waitFor { self.value("waveform").hasSuffix("showing Guitar and Vocals") }
        element("waveform").coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.7)).tap()
        waitFor { self.elapsed() > 130 }
        // With every instrument back, the waveform is the whole song again, and with only the vocals off, the six
        // others share one row.
        for name in ["bass", "drums", "piano", "winds", "other"] { element("stem-\(name)").tap() }
        waitFor { !self.value("waveform").contains("showing") }
        vocals.tap()
        waitFor { self.value("waveform").hasSuffix("showing Bass, Drums, Guitar, Piano, Winds and Other") }
    }

    func testPlayAllInstrumentsSetsEveryInstrumentBack() {
        launch("--scenario=dock")
        let guitar = element("stem-guitar")
        XCTAssertTrue(guitar.appears(within: 3))
        XCTAssertFalse(element("playAllInstruments").exists)
        element("stem-vocals").press(forDuration: 0.9)
        let reset = element("playAllInstruments")
        XCTAssertTrue(reset.appears(within: 2))
        reset.tap()
        waitFor { self.value("stem-guitar").hasPrefix("100%") && self.value("stem-vocals").hasPrefix("100%") }
        waitFor { !reset.exists }
    }

    func testFailedTranscribeShowsTheReasonAndItsButton() {
        checkFailures([("model", "Notes model missing", "Download"), ("separation", "Not separated", "Retry"),
                       ("copy", "Not copied yet", nil), ("download", "Download failed", "Retry")])
    }

    /// The error that Core ML gives for a GPU that iOS refused (`error`) shows as Transcribe failed, never by its text.
    func testFailedTranscribeNeverShowsTheErrorText() {
        checkFailures([("mac", "Mac not reachable", "Retry"), ("memory", "Not enough memory", "Retry"),
                       ("unreadable", "Song unreadable", nil), ("error", "Transcribe failed", "Retry")])
    }

    private func checkFailures(_ cases: [(reason: String, text: String, action: String?)]) {
        for (reason, text, action) in cases {
            launch("--scenario=dock", "--transcribe-failed=\(reason)")
            XCTAssertTrue(element("transcribeFailure").appears(within: 3), reason)
            XCTAssertEqual(element("transcribeFailure").label, text)
            // The pill and its button fit beside each other on one line, inside the button.
            let pill = element("transcribeFailure").frame, button = element("transcribe").frame
            XCTAssertLessThan(pill.height, 40, reason)
            XCTAssertTrue(button.contains(pill), reason)
            if action != nil { XCTAssertEqual(element("transcribeRecover").frame.midY, pill.midY, accuracy: 3, reason) }
            XCTAssertEqual(element("transcribeRecover").exists, action != nil, reason)
            if let action { XCTAssertEqual(element("transcribeRecover").label, action) }
            element("transcribeDismiss").tap()
            waitFor { !self.element("transcribeFailure").exists && self.element("transcribe").label == "Transcribe" }
            app.terminate()
        }
    }

    func testRetryAfterAFailedSeparationTranscribes() {
        launch("--scenario=dock", "--transcribe-failed=separation")
        let vocals = element("stem-vocals")
        XCTAssertTrue(vocals.appears(within: 3))
        vocals.press(forDuration: 0.9)
        waitFor { self.value("stem-bass") == "0%" && self.value("stem-vocals") == "100%" }
        element("transcribeRecover").tap()
        XCTAssertTrue(element("notes").appears(within: 4))
    }

    // MARK: Top row

    func testShareRendersThenShowsShareSheet() {
        launch()
        element("shareButton").tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.appears(within: 6))
    }

    /// A song of the iPhone shows AirPlay beside Songs, and the AirPlay item of a Mac song's Output menu opens the same
    /// list of speakers.
    func testAirPlayButtonAndMenuItem() {
        launch()
        let button = element("airplay-button")
        XCTAssertTrue(button.appears(within: 4))
        let row = XCTAttachment(screenshot: app.screenshot())
        row.name = "top-row-airplay"
        row.lifetime = .keepAlways
        add(row)
        button.tap()
        sleep(2)
        let direct = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        direct.name = "airplay-list-direct"
        direct.lifetime = .keepAlways
        add(direct)
        app.terminate()

        launch("--mac-playing")
        let output = element("output-button")
        XCTAssertTrue(output.appears(within: 4))
        XCTAssertFalse(element("airplay-button").exists)
        output.tap()
        let item = app.collectionViews.buttons["AirPlay"]
        XCTAssertTrue(item.appears(within: 3))
        item.tap()
        // The song moves to this device, and the system's list opens over the player.
        waitFor { self.value("output-button") == "iPhone" }
        sleep(2)
        let list = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        list.name = "airplay-list"
        list.lifetime = .keepAlways
        add(list)
    }

    /// A song of the Mac shows Output beside Songs, on the iPhone at launch, and its menu sends the song to the Mac. A
    /// song of the iPhone shows AirPlay there instead.
    func testOutputButtonSendsTheSongToTheMac() {
        launch("--mac-playing")
        let output = element("output-button")
        XCTAssertTrue(output.appears(within: 4))
        XCTAssertEqual(value("output-button"), "iPhone")
        output.tap()
        let mac = app.buttons["Studio Mac"]
        XCTAssertTrue(mac.appears(within: 3))
        let menu = XCTAttachment(screenshot: app.screenshot())
        menu.name = "output-menu"
        menu.lifetime = .keepAlways
        add(menu)
        mac.tap()
        waitFor { self.value("output-button") == "Studio Mac" }
        app.terminate()

        launch()
        XCTAssertFalse(element("output-button").exists)
        XCTAssertTrue(element("airplay-button").exists)
    }

    func testFailedActivityRetries() {
        launch("--activity=failed")
        let retry = element("activityRetry")
        XCTAssertTrue(retry.appears(within: 3))
        // In the middle of the row, with Songs on one side and Share on the other. AirPlay and Open in make room for it.
        XCTAssertEqual(element("activity").frame.midX, app.frame.midX, accuracy: 1)
        XCTAssertTrue(element("songsButton").isHittable)
        retry.tap()
        XCTAssertTrue(element("activity").disappears(within: 4))
    }
}

// MARK: Transcribe

/// Where Transcribe works, whether Muskey has to stay open for it, what it does in the background, and the notes that it
/// keeps for the song.
final class PlayerTranscribeTests: PlayerFaceTestCase {
    /// The percentage in the button's label while it transcribes, or nil before the first progress.
    private func percent() -> Int? {
        let label = element("transcribe").label
        guard label.hasSuffix("%") else { return nil }
        return Int(label.dropLast())
    }

    /// The windows of the slow mock transcription (20 in all) that ended while Muskey was in the background.
    private func backgroundWindows() -> Int {
        let value = self.value("transcribe")
        guard let range = value.range(of: #"\d+ in the background"#, options: .regularExpression) else { return 0 }
        return Int(value[range].split(separator: " ")[0]) ?? 0
    }

    /// Sends Muskey to the background for some seconds and brings it back.
    private func background(for seconds: UInt32) {
        XCUIDevice.shared.press(.home)
        sleep(seconds)
        app.activate()
        waitFor { self.element("transcribe").exists || self.element("notes").exists }
    }

    /// Taps Transcribe for the vocals, which the launch played alone with `--solo=vocals`.
    private func transcribeVocals() {
        waitFor { self.element("transcribe").label == "Transcribe vocals" }
        element("transcribe").tap()
    }

    func testTranscribedNotesKeepTheButtonAndOpenAgain() {
        launch("--scenario=dock", "--solo=vocals")
        transcribeVocals()
        XCTAssertTrue(element("notes").appears(within: 4))
        element("closeNotes").tap()
        XCTAssertTrue(element("record").appears(within: 3))
        element("dockHandle").tap()
        waitFor { self.value("dockHandle") == "Open" }
        // The same notes are opened, never transcribed again.
        waitFor { self.element("transcribe").label == "Vocals notes" }
        XCTAssertTrue(element("transcribeDone").exists)
        XCTAssertEqual(element("transcribeDone").label, "Transcribed")
        element("transcribe").tap()
        XCTAssertTrue(element("notes").appears(within: 3))
        element("closeNotes").tap()
        // Another instrument is a reason to transcribe.
        element("dockHandle").tap()
        waitFor { self.value("dockHandle") == "Open" }
        element("stem-guitar").press(forDuration: 0.9)
        waitFor { self.element("transcribe").label == "Transcribe guitar" }
        XCTAssertFalse(element("transcribeDone").exists)
    }

    /// A loop is another part of the song: its notes are transcribed apart from the whole song's.
    func testTranscribedLoopIsKeptApart() {
        launch("--scenario=dock", "--solo=guitar", "--transcribed", "--loop=40-60")
        waitFor { self.element("transcribe").label == "Guitar notes in loop" }
        XCTAssertTrue(element("transcribeDone").exists)
        launch("--scenario=dock", "--solo=guitar", "--transcribed")
        waitFor { self.element("transcribe").label == "Guitar notes" }
    }

    /// The Transcribe pill opens the wide button by itself once the song has notes, so they are one tap away.
    func testTranscribedNotesShowTheWideButtonInsteadOfThePill() {
        launch("--scenario=dock", "--transcribe-seen=3", "--solo=guitar", "--transcribed")
        waitFor { self.element("transcribe").label == "Guitar notes" }
        XCTAssertFalse(element("transcribePill").exists)
    }

    func testWorkingTranscribeNamesTheDevice() {
        launch("--scenario=dock", "--solo=vocals", "--transcribing=0.4", "--transcribe-place=mac")
        XCTAssertTrue(element("transcribePlace").appears(within: 3))
        XCTAssertTrue(element("transcribePlace").label.contains("Studio"), element("transcribePlace").label)
        XCTAssertTrue(element("transcribeStop").exists)
        app.terminate()

        // On the iPhone without a task that iOS took, Muskey has to stay open.
        launch("--scenario=dock", "--solo=vocals", "--transcribing=0.4", "--transcribe-place=here")
        XCTAssertTrue(element("transcribePlace").appears(within: 3))
        XCTAssertTrue(element("transcribePlace").label.contains("iPhone"), element("transcribePlace").label)
        waitFor(timeout: 6) { self.element("transcribeKeepOpen").exists }
        app.terminate()

        launch("--scenario=dock", "--solo=vocals", "--transcribing=0.4", "--transcribe-place=here", "--test-background-task")
        XCTAssertTrue(element("transcribeStop").appears(within: 3))
        XCTAssertFalse(element("transcribeKeepOpen").exists)
    }

    /// With a task, the transcription goes on in the background, on the CPU where iOS refuses the GPU, and ends
    /// without a failure.
    func testTranscribeGoesOnInTheBackgroundOnTheCPU() {
        launch("--scenario=dock", "--solo=vocals", "--slow-notes=40", "--test-background-task", "--test-background-gpu-refused")
        transcribeVocals()
        waitFor(timeout: 8) { self.element("transcribeStop").exists }
        background(for: 7)
        XCTAssertFalse(element("transcribeFailure").exists)
        // The windows go on in the background: one every 2 seconds.
        XCTAssertGreaterThanOrEqual(backgroundWindows(), 2, value("transcribe"))
        XCTAssertTrue(value("transcribe").contains("on the CPU"), value("transcribe"))
        element("transcribe").tap()
        waitFor { self.element("transcribe").label == "Transcribe vocals" }
    }

    /// Without a task, the transcription waits in the background and goes on once Muskey is in front.
    func testTranscribeWaitsInTheBackgroundWithoutATask() {
        launch("--scenario=dock", "--solo=vocals", "--slow-notes=40")
        transcribeVocals()
        // A task that iOS never starts is dropped within 3 seconds.
        waitFor(timeout: 8) { self.element("transcribeKeepOpen").exists }
        background(for: 7)
        // The window that ran as Muskey left the screen may end there.
        XCTAssertLessThanOrEqual(backgroundWindows(), 1, value("transcribe"))
        XCTAssertFalse(element("transcribeFailure").exists)
        element("transcribe").tap()
        waitFor { self.element("transcribe").label == "Transcribe vocals" }
    }

    /// iOS takes the task back: the transcription waits, then goes on in front with a new task, without a failure.
    func testTakenBackTaskPausesAndResumes() {
        launch("--scenario=dock", "--solo=vocals", "--slow-notes=40", "--test-background-task", "--test-background-expire=2")
        transcribeVocals()
        waitFor(timeout: 8) { self.element("transcribeStop").exists }
        background(for: 10)
        // The window that ran when the task ended, and none in the eight seconds after.
        let windows = backgroundWindows()
        XCTAssertGreaterThanOrEqual(windows, 1, value("transcribe"))
        XCTAssertLessThanOrEqual(windows, 3, value("transcribe"))
        XCTAssertFalse(element("transcribeFailure").exists)
        // In front, a new task covers it again.
        waitFor(timeout: 6) { self.element("transcribeStop").exists }
        element("transcribe").tap()
    }

    /// The instruments bar names the device that separates, and asks to keep Muskey open without a task.
    func testSeparatingBarNamesTheDevice() {
        launch("--scenario=dock", "--slow-separation")
        element("stem-vocals").press(forDuration: 0.9)
        let bar = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Separating'")).firstMatch
        XCTAssertTrue(bar.appears(within: 3))
        waitFor(timeout: 6) { bar.label == "Separating, iPhone, keep Muskey open" }
        app.terminate()
        launch("--scenario=dock", "--slow-separation", "--test-background-task")
        element("stem-vocals").press(forDuration: 0.9)
        XCTAssertTrue(bar.appears(within: 3))
        waitFor { bar.label == "Separating, iPhone" }
    }
}

// MARK: Helpers

extension PlayerFaceTestCase {
    func launch(_ arguments: String...) {
        app = XCUIApplication.mock((arguments.contains { $0.hasPrefix("--scenario=") } ? [] : ["--scenario=playing"]) + arguments)
        app.launch()
        XCTAssertTrue(element("waveform").appears(within: 6))
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func value(_ identifier: String) -> String {
        element(identifier).value as? String ?? ""
    }

    /// How many columns of pixels in the element's screenshot hold honey: at least twelve bright, saturated pixels
    /// with an amber hue. The honey tips of the columns near the playhead hold fewer than that, and a loop's A tab is
    /// a line only a few pixels wide, so the count stays low without marked bars.
    func honeyColumns(in element: XCUIElement) -> Int {
        guard let image = element.screenshot().image.cgImage else { return 0 }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }
        var columns = 0
        for x in 0 ..< width {
            var found = 0
            for y in 0 ..< height {
                let i = (y * width + x) * 4
                let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
                let top = max(r, g, b), bottom = min(r, g, b)
                guard top > 0.55, top - bottom > 0.4 * top, r == top, r > b else { continue }
                let hue = (g - b) / (r - b)
                if hue > 0.35, hue < 0.9 { found += 1 }
                if found >= 12 { break }
            }
            if found >= 12 { columns += 1 }
        }
        return columns
    }

    func waitFor(timeout: TimeInterval = 4, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.15)
        }
        guard !condition() else { return }
        let state = ["record", "ring", "waveform", "dockHandle", "tempo", "loopButton"]
            .map { "\($0)=\(element($0).exists ? "\"\(value($0))\"" : "missing")" }
            .joined(separator: " ")
        XCTFail("Timed out after \(timeout) s: \(state)", file: file, line: line)
    }

    /// Seconds played, from the waveform's value, like "0:12 of 3:05".
    func elapsed() -> Double {
        let time = value("waveform").split(separator: " ").first.map(String.init) ?? ""
        let parts = time.split(separator: ":").compactMap { Double($0) }
        return parts.count == 2 ? parts[0] * 60 + parts[1] : -1
    }

    /// The tempo as a multiple, from the readout's value, like "97 BPM, 1.01x".
    func speed() -> Double {
        let times = value("tempo").split(separator: " ").last.map { String($0.dropLast()) } ?? ""
        return Double(times) ?? 0
    }

    func percent(_ identifier: String) -> Int? {
        Int(value(identifier).dropLast())
    }

    /// The middle of a slice of the ring: slot 0 is at the top, and each slot a twelfth of a turn clockwise.
    func point(on ring: XCUIElement, slot: Int) -> XCUICoordinate {
        let angle = Double(slot) * .pi / 6
        let radius = 132.0 / 306
        return ring.coordinate(withNormalizedOffset: CGVector(dx: 0.5 + sin(angle) * radius, dy: 0.5 - cos(angle) * radius))
    }

    /// A quick vertical swipe that starts on `element`, as a thumb does.
    func flick(_ element: XCUIElement, dy: CGFloat) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: .fast, thenHoldForDuration: 0)
    }

    func drag(_ element: XCUIElement, by offset: CGVector, press: TimeInterval = 0.05) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: press, thenDragTo: start.withOffset(offset), withVelocity: .default, thenHoldForDuration: 0.05)
    }
}
