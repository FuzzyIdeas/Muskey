import XCTest

/// Add Album of a pasted link: the progress of each song, a slow song, an add that stops and goes on with Resume,
/// also after a launch, where the add runs, the album that the songs face turns to once it is added, and Play all of
/// the added album.
final class SongsAlbumAddTests: SongsFaceTestCase {
    private let album = "https://music.youtube.com/playlist?list=OLAK5uy_mock"

    private func row(_ title: String) -> XCUIElement { app.buttons["link-entry.\(title)"] }

    /// A short drag on the list puts the keyboard away, so that the rows under it show in a screenshot.
    private func hideKeyboard() {
        let list = app.collectionViews.firstMatch
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -30)), withVelocity: .slow, thenHoldForDuration: 0.1)
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 2)
    }

    private func startAdd() {
        paste(album)
        let add = app.buttons["link-add-album"]
        XCTAssertTrue(add.appears(within: 8))
        add.tap()
    }

    func testEachSongShowsWhereItGotTo() {
        launch("songs", ["--album-holds"])
        startAdd()
        let progress = app.descendants(matching: .any)["link-album-progress"]
        XCTAssertTrue(waitForLabel(progress, "3 of 6", timeout: 8), progress.label)
        XCTAssertTrue(waitForLabel(row("Motorway Hymn"), "42%"), row("Motorway Hymn").label)
        XCTAssertTrue(row("Slow Signal").label.contains("Added"), row("Slow Signal").label)
        XCTAssertTrue(row("Midnight Static").label.contains("Added"), row("Midnight Static").label)
        XCTAssertTrue(row("Empty Lanes").label.contains("Waiting"), row("Empty Lanes").label)
        XCTAssertEqual(app.descendants(matching: .any)["link-album-place"].label, "On Studio Mac · Safe to leave")
        // The count goes on the artist's line, on its right. Play all, the progress and Stop share one line of buttons
        // under the head, as tall as each other, and the line that says where the add runs goes under them.
        let title = app.descendants(matching: .any)["link-list"].staticTexts["Night Drive"].frame
        let artist = app.staticTexts["Coastal Radio"].frame
        let count = app.descendants(matching: .any)["link-count"].frame
        let stop = app.descendants(matching: .any)["link-album-stop"].frame
        let place = app.descendants(matching: .any)["link-album-place"].frame
        let playAll = app.buttons["link-play-all"].frame
        XCTAssertGreaterThan(title.width, 60, "\(title)")
        XCTAssertEqual(count.midY, artist.midY, accuracy: 2)
        XCTAssertGreaterThan(count.minX, artist.maxX)
        XCTAssertLessThan(count.maxY, playAll.minY)
        XCTAssertEqual(progress.frame.midY, playAll.midY, accuracy: 2)
        XCTAssertEqual(stop.midY, playAll.midY, accuracy: 2)
        XCTAssertLessThan(playAll.maxX, progress.frame.minX)
        XCTAssertLessThan(progress.frame.maxX, stop.minX)
        XCTAssertEqual(progress.frame.height, stop.height, accuracy: 1)
        XCTAssertEqual(playAll.height, stop.height, accuracy: 1)
        // The line starts with the Mac's symbol, which draws a point or two inside its box.
        XCTAssertEqual(place.minX, playAll.minX, accuracy: 3)
        XCTAssertEqual(place.maxX, stop.maxX, accuracy: 1)
        XCTAssertGreaterThan(place.minY, playAll.maxY)
        XCTAssertLessThan(place.height, 22, "\(place)")
        hideKeyboard()
        shot("album-add-songs")
    }

    /// While an add runs, the link in the bar is edited and cleared with the ✕. A tap on a song then only puts the
    /// keyboard away and the link back, and a song that the add hasn't added doesn't download on its own.
    func testATapOutsideTheEditedLinkOnlyEndsTheEditing() {
        launch("songs", ["--album-holds"])
        startAdd()
        let progress = app.descendants(matching: .any)["link-album-progress"]
        XCTAssertTrue(waitForLabel(progress, "3 of 6", timeout: 8), progress.label)
        hideKeyboard()
        let search = app.textFields["search"]
        search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.appears(within: 3))
        app.buttons["search-clear"].tap()
        XCTAssertFalse(app.descendants(matching: .any)["link-list"].exists)
        // The rows are gone with the link, so the tap lands where the album's head was.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["link-list"].appears(within: 6))
        XCTAssertTrue(waitForLabel(progress, "3 of 6", timeout: 6), progress.label)
        // Edited again, a tap on a song that waits for the add only ends the editing.
        search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.appears(within: 3))
        let waiting = row("Empty Lanes")
        waiting.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        XCTAssertTrue(waiting.label.contains("Waiting"), waiting.label)
        XCTAssertFalse(app.buttons["link-stop"].exists)
        // With the keyboard down, the song still waits for the add rather than downloading as a single.
        XCTAssertFalse(waiting.isEnabled)
        waiting.tap()
        XCTAssertFalse(app.buttons["link-stop"].waitForExistence(timeout: 1))
        XCTAssertTrue(waiting.label.contains("Waiting"), waiting.label)
    }

    func testASongWithoutProgressSaysSlow() {
        launch("songs", ["--album-slow"])
        startAdd()
        XCTAssertTrue(waitForLabel(row("Motorway Hymn"), "Slow · 42%", timeout: 8), row("Motorway Hymn").label)
        hideKeyboard()
        shot("album-add-slow")
    }

    func testTheLineSaysWhereTheAddRuns() {
        launch("songs", ["--mac-offline", "--album-holds", "--album-background"])
        startAdd()
        let place = app.descendants(matching: .any)["link-album-place"]
        XCTAssertTrue(place.appears(within: 8))
        XCTAssertEqual(place.label, "On this iPhone · Safe to switch apps")
        XCTAssertTrue(waitForLabel(app.descendants(matching: .any)["link-album-progress"], "3 of 6", timeout: 8))
        shot("album-add-iphone-background")
    }

    /// A long count keeps its whole text: the line gives it more of the width, or it goes back under the artist.
    func testALongCountKeepsItsWholeText() {
        launch("songs", ["--album-holds"])
        paste("https://www.youtube.com/playlist?list=PLpartial")
        let add = app.buttons["link-add-album"]
        XCTAssertTrue(add.appears(within: 8))
        add.tap()
        let progress = app.descendants(matching: .any)["link-album-progress"]
        XCTAssertTrue(waitForLabel(progress, "3 of 6", timeout: 8), progress.label)
        shot("album-add-long-count")
        let count = app.descendants(matching: .any)["link-count"]
        XCTAssertEqual(count.label, "6 of 150 songs")
        let stop = app.descendants(matching: .any)["link-album-stop"].frame
        XCTAssertFalse(count.frame.intersects(progress.frame), "\(count.frame) over \(progress.frame)")
        XCTAssertFalse(progress.frame.intersects(stop), "\(progress.frame) over \(stop)")
        XCTAssertGreaterThan(count.frame.minX, app.staticTexts["Coastal Radio"].frame.maxX)
        XCTAssertLessThanOrEqual(stop.maxX, app.descendants(matching: .any)["link-list"].frame.maxX)
    }

    func testAStoppedAddGoesOnFromWhereItStopped() {
        launch("songs", ["--mac-offline", "--album-stops-once"])
        startAdd()
        let failure = app.descendants(matching: .any)["link-album-failure"]
        XCTAssertTrue(failure.appears(within: 10))
        XCTAssertEqual(failure.label, "Stopped at 3 of 6")
        // The song that it stopped during keeps the part that downloaded.
        XCTAssertTrue(row("Motorway Hymn").label.contains("42%"), row("Motorway Hymn").label)
        XCTAssertTrue(row("Tail Lights").label.contains("Added"), row("Tail Lights").label)
        XCTAssertFalse(app.descendants(matching: .any)["link-album-place"].exists)
        let resume = app.buttons["link-album-resume"]
        XCTAssertTrue(resume.exists)
        // Resume and the ✕ share the line of buttons with Play all, and the pill under them starts where Play all starts.
        let playAll = app.buttons["link-play-all"].frame
        XCTAssertEqual(resume.frame.midY, playAll.midY, accuracy: 2)
        XCTAssertEqual(failure.frame.minX, playAll.minX, accuracy: 1)
        XCTAssertGreaterThan(failure.frame.maxX, resume.frame.maxX)
        XCTAssertGreaterThan(failure.frame.minY, playAll.maxY)
        shot("album-add-stopped")
        resume.tap()
        // The songs that were added stay added, rather than the count starting again from 0.
        let progress = app.descendants(matching: .any)["link-album-progress"]
        XCTAssertTrue(progress.appears(within: 3))
        XCTAssertTrue(progress.label.contains("3 of 6") || progress.label.contains("4 of 6"), progress.label)
        waitForProbe("query=|open=Night Drive", timeout: 12)
    }

    func testAMacThatGoesAwayStopsTheAddUntilResume() {
        launch("songs", ["--album-stops-once"])
        startAdd()
        let failure = app.descendants(matching: .any)["link-album-failure"]
        XCTAssertTrue(failure.appears(within: 10))
        XCTAssertEqual(failure.label, "Stopped at 3 of 6")
        app.buttons["link-album-resume"].tap()
        waitForProbe("query=|open=Night Drive", timeout: 12)
    }

    func testAnAddThatStoppedWhenMuskeyQuitShowsOnSearch() {
        launch("songs", ["--album-kept=stopped"])
        XCTAssertTrue(app.descendants(matching: .any)["controls-badge"].appears(within: 4))
        shot("album-add-reminder-closed")
        controls.tap()
        let search = app.buttons["songs-search"]
        XCTAssertTrue(search.appears(within: 3))
        XCTAssertTrue(app.descendants(matching: .any)["search-badge"].exists)
        XCTAssertEqual(search.value as? String, "Stopped at 3 of 6")
        shot("album-add-reminder-open")
        search.tap()
        // Search brings the link back, with the add's control where it stopped.
        let failure = app.descendants(matching: .any)["link-album-failure"]
        XCTAssertTrue(failure.appears(within: 8))
        XCTAssertEqual(failure.label, "Stopped at 3 of 6")
        XCTAssertTrue(row("Motorway Hymn").label.contains("42%"), row("Motorway Hymn").label)
        shot("album-add-reminder-link")
        app.buttons["link-album-resume"].tap()
        waitForProbe("query=|open=Night Drive", timeout: 12)
    }

    func testAnAddThatTheMacRunsIsFollowedAfterALaunch() {
        launch("songs", ["--album-kept=mac"])
        // Nothing is in the search bar, so the songs face turns to the album once the Mac added it.
        waitForProbe("query=|open=Night Drive", timeout: 12)
        XCTAssertFalse(app.descendants(matching: .any)["controls-badge"].exists)
    }

    func testTheAddedAlbumComesToTheFrontOfTheCabinet() {
        launch("songs", ["--album-view=cabinet"])
        startAdd()
        waitForProbe("query=|open=|front=Night Drive", timeout: 12)
        // The front sleeve is set as the riffle starts, which then takes a moment to come to rest.
        Thread.sleep(forTimeInterval: 1.5)
        shot("album-add-cabinet")
    }

    func testTheAddedAlbumComesFirstInSmartOrder() {
        launch("songs", ["--album-view=cabinet", "--album-order=smart"])
        startAdd()
        waitForProbe("query=|open=|front=Night Drive", timeout: 12)
    }

    func testTheAddedAlbumOpensInTheGrid() {
        launch("songs", ["--album-view=grid"])
        startAdd()
        waitForProbe("query=|open=Night Drive", timeout: 12)
        shot("album-add-grid")
    }

    /// The songs of the album that was just added play from the library: Play all starts the first one at once,
    /// without downloading it again.
    func testPlayAllAfterTheAddPlaysAtOnce() {
        launch("songs")
        startAdd()
        waitForProbe("query=|open=Night Drive", timeout: 12)
        paste(album)
        let all = app.buttons["link-play-all"]
        XCTAssertTrue(all.appears(within: 8))
        XCTAssertTrue(row("Slow Signal").label.contains("Added") || row("Slow Signal").label.contains("In library"), row("Slow Signal").label)
        all.tap()
        XCTAssertFalse(app.descendants(matching: .any)["link-progress"].appears(within: 1))
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Slow Signal|context=single")
    }
}
