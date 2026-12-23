import XCTest

/// The Album view setting: the grid and the vinyl cabinet in every album order, and Automatic, which shows the grid in
/// A–Z and the vinyl cabinet in Smart and Random.
final class SongsAlbumViewTests: SongsFaceTestCase {

    /// The album tiles of the grid that show.
    private var gridShows: Bool {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album-tile.'")).allElementsBoundByIndex.contains { $0.isHittable }
    }

    /// Picks an order from the menu of the grid's first heading, or of the glass controls over the vinyl cabinet.
    private func pickOrder(_ title: String, cabinet: Bool) {
        if cabinet { tapControl("albums-order") } else { reveal(app.buttons["albums-order"], up: false).tap() }
        let item = app.buttons[title]
        XCTAssertTrue(item.appears(within: 3), "no \(title) in the order menu")
        item.tap()
        _ = app.buttons[title].disappears(within: 2)
    }

    func testGridInEveryOrder() {
        launch("library", ["--albums=30", "--album-view=grid"])
        waitForProbe("view=grid")
        XCTAssertTrue(albumRowShows())
        XCTAssertFalse(sleeveFlow.exists)
        XCTAssertFalse(app.buttons["albums-shuffle"].exists)
        shot("album-view-grid-az")

        for (title, shuffle) in [("Random", "Shuffle albums"), ("Smart", "Smart shuffle")] {
            pickOrder(title, cabinet: false)
            XCTAssertEqual(reveal(app.buttons["albums-order"], up: false).value as? String, title)
            // One Albums section in the order of the draw, with its shuffle button on the heading.
            XCTAssertFalse(sleeveFlow.exists, "the vinyl cabinet showed in \(title)")
            XCTAssertTrue(albumRowShows(), "no grid in \(title)")
            XCTAssertTrue(app.staticTexts["Albums"].exists, "letter headings in \(title)")
            let button = app.buttons["albums-shuffle"]
            XCTAssertTrue(button.exists)
            XCTAssertEqual(button.label, shuffle)
            shot("album-view-grid-\(title.lowercased())")
        }
    }

    /// An iPhone that never picked an Album view shows the vinyl cabinet in A–Z, with its tile picked in Settings.
    func testCabinetIsTheDefault() {
        launch("library", ["--albums=30", "--album-view=default"])
        waitForProbe("view=cabinet")
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        XCTAssertFalse(gridShows)
        openControls()
        XCTAssertEqual(app.buttons["albums-order"].value as? String, "A–Z")
        closeControls()
        openSettings()
        reveal(app.buttons["album-view-tile.cabinet"])
        XCTAssertTrue(app.buttons["album-view-tile.cabinet"].isSelected)
        XCTAssertFalse(app.staticTexts["album-view-line"].exists, "Vinyl cabinet has a line under the tiles")
    }

    func testCabinetInEveryOrder() {
        launch("library", ["--albums=30", "--album-view=cabinet"])
        waitForProbe("view=cabinet")
        // A–Z riffles too, from the first artist, and has no shuffle to offer.
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        XCTAssertFalse(gridShows)
        XCTAssertEqual(flowPlace(flowValue())?.index, 1)
        openControls()
        XCTAssertEqual(app.buttons["albums-order"].value as? String, "A–Z")
        XCTAssertFalse(app.buttons["albums-shuffle"].exists)
        shot("album-view-cabinet-az")
        closeControls()

        for title in ["Random", "Smart"] {
            pickOrder(title, cabinet: true)
            XCTAssertTrue(sleeveFlow.appears(within: 3), "no vinyl cabinet in \(title)")
            XCTAssertFalse(gridShows)
            openControls()
            XCTAssertEqual(app.buttons["albums-order"].value as? String, title)
            XCTAssertTrue(app.buttons["albums-shuffle"].exists)
            closeControls()
        }
    }

    /// Adaptive follows the order, and the tiles in Settings switch the view of the same order. Only Adaptive has a
    /// line under the tiles.
    func testSettingsTilesSwitchTheView() {
        launch("library", ["--albums=30", "--album-order=random"])
        waitForProbe("view=automatic")
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        openSettings()
        let grid = reveal(app.buttons["album-view-tile.grid"])
        XCTAssertTrue(app.buttons["album-view-tile.automatic"].isSelected)
        XCTAssertEqual(app.staticTexts["album-view-line"].label, "Grid in A–Z, vinyl cabinet in Smart and Random")
        shot("settings-album-view")
        grid.tap()
        XCTAssertTrue(poll(2) { grid.isSelected })
        XCTAssertTrue(app.staticTexts["album-view-line"].disappears(within: 2), "Grid has a line under the tiles")
        app.buttons["Close"].tap()
        waitForProbe("view=grid")
        XCTAssertTrue(sleeveFlow.disappears(within: 3))
        XCTAssertTrue(albumRowShows())
        XCTAssertEqual(reveal(app.buttons["albums-order"], up: false).value as? String, "Random")
    }
}

/// Settings > Mac songs and Settings > Help: Setup's topics and the gestures.
final class SongsHelpTests: SongsFaceTestCase {

    func testStreamDirectlyHidesTheSizeLimit() {
        launch("library")
        openSettings()
        let picker = app.segmentedControls["mac-songs-picker"]
        XCTAssertTrue(picker.appears(within: 3))
        XCTAssertTrue(app.buttons["size-limit"].exists || app.descendants(matching: .any)["size-limit"].exists)
        shot("settings-mac-songs-download")
        picker.buttons["Stream directly"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["size-limit"].disappears(within: 2))
        shot("settings-mac-songs-stream")
        app.buttons["Close"].tap()
        waitForProbe("playback=stream")
    }

    func testHelpHasTourAndGestures() {
        launch("library")
        openSettings()
        reveal(app.descendants(matching: .any)["help-gestures-row"])
        shot("settings-help")
        // The tour opens again over Settings, and Skip closes it without changing anything.
        app.buttons["help-tour-row"].tap()
        XCTAssertTrue(poll(5) { self.app.staticTexts["tour-title"].exists && self.app.staticTexts["tour-title"].label == "Muskey" })
        app.buttons["tour-skip"].tap()
        XCTAssertTrue(app.staticTexts["tour-title"].disappears(within: 4))
        XCTAssertFalse(app.descendants(matching: .any)["help-setup-row"].exists)
        let gestures = app.descendants(matching: .any)["help-gestures-row"]
        XCTAssertTrue(gestures.appears(within: 3))
        gestures.tap()
        XCTAssertTrue(app.navigationBars["Gestures"].appears(within: 3))
        XCTAssertTrue(app.descendants(matching: .any)["Shuffle and play another song"].firstMatch.exists)
        shot("help-gestures-player")
        app.segmentedControls["gestures-face"].buttons["Songs"].tap()
        // The vinyl cabinet's lines come after the grid's, below the first screen.
        let riffle = app.descendants(matching: .any)["Riffle through the albums"].firstMatch
        var swipes = 0
        while !riffle.exists, swipes < 4 { app.swipeUp(velocity: .slow); swipes += 1 }
        XCTAssertTrue(riffle.appears(within: 2))
        shot("help-gestures-songs")
    }
}

/// The tour on the first launch: Skip, the cards in order, a swipe, the working pieces on the demo song, the choice of
/// songs, and the models with the question before a download over cellular.
final class SetupTests: SongsFaceTestCase {

    private func launchTour(_ extra: [String] = []) {
        app = XCUIApplication.mock(["--scenario=songs", "--setup", "--no-mac"] + extra)
        app.launch()
        XCTAssertTrue(app.staticTexts["tour-title"].appears(within: 8), "The tour didn't show")
    }

    private var title: String { app.staticTexts["tour-title"].label }
    private var dots: String { app.descendants(matching: .any)["tour-dots"].label }

    private func next() {
        app.buttons["tour-next"].tap()
    }

    func testSkipEndsTheTourForGood() {
        launchTour()
        XCTAssertEqual(title, "Muskey")
        XCTAssertEqual(dots, "Page 1 of 10")
        XCTAssertFalse(app.buttons["tour-back"].exists)
        shot("tour-welcome")
        app.buttons["tour-skip"].tap()
        XCTAssertTrue(app.staticTexts["tour-title"].disappears(within: 4))
        XCTAssertTrue(controls.appears(within: 4))
        waitForProbe("setup=true")
    }

    /// Next goes through the cards in order, each with Skip, and Back goes to the one before.
    func testCardsInOrder() {
        launchTour()
        for (i, expected) in ["Key", "Tempo", "Instruments", "Lyrics", "Gestures", "Albums", "Recordings", "Your Music Library"].enumerated() {
            next()
            XCTAssertTrue(poll(3) { self.title == expected }, "no \(expected) card")
            XCTAssertEqual(dots, "Page \(i + 2) of 10")
            XCTAssertTrue(app.buttons["tour-skip"].exists, "no Skip on \(expected)")
            shot("tour-\(expected.lowercased().replacingOccurrences(of: " ", with: "-"))")
        }
        app.buttons["tour-back"].tap()
        XCTAssertTrue(poll(3) { self.title == "Recordings" })
    }

    /// The tour's song plays on every card after Welcome until Record is pressed on the Recordings card. From then on
    /// the Recordings card and the cards after it stay silent, and the cards before it play the song again.
    func testSongPlaysUntilRecord() {
        launchTour(["--setup-page=gestures"])
        XCTAssertTrue(poll(3) { self.title == "Gestures" })
        let probe = app.staticTexts["tour-probe"]
        let playing = { probe.exists && probe.label.hasPrefix("playing=true") }
        XCTAssertTrue(poll(5) { playing() }, "the song didn't play on Gestures")
        next()
        XCTAssertTrue(poll(3) { self.title == "Albums" })
        XCTAssertFalse(poll(1) { !playing() }, "the song stopped on Albums")
        next()
        XCTAssertTrue(poll(3) { self.title == "Recordings" })
        XCTAssertFalse(poll(1) { !playing() }, "the song stopped on Recordings")
        app.buttons["tour-record"].tap()
        XCTAssertTrue(poll(3) { !playing() }, "Record didn't stop the song")
        next()
        XCTAssertTrue(poll(3) { self.title == "Your Music Library" })
        XCTAssertFalse(poll(1) { playing() }, "the song played again after Record")
        app.buttons["tour-back"].tap()
        XCTAssertTrue(poll(3) { self.title == "Recordings" })
        XCTAssertFalse(poll(1) { playing() }, "the song played again on Recordings")
        app.buttons["tour-back"].tap()
        XCTAssertTrue(poll(3) { self.title == "Albums" })
        XCTAssertTrue(poll(3) { playing() }, "the song didn't play again on the cards before Recordings")
    }

    /// A tap on the record of the first card turns to the Key card, as Next does.
    func testRecordTapGoesNext() {
        launchTour()
        let record = app.descendants(matching: .any)["tour-welcome-record"]
        XCTAssertTrue(record.appears(within: 3))
        record.tap()
        XCTAssertTrue(poll(3) { self.title == "Key" })
        XCTAssertEqual(dots, "Page 2 of 10")
    }

    /// A swipe sideways over the title turns the cards both ways.
    func testSwipeTurnsTheCards() {
        launchTour()
        swipeTitle(left: true)
        XCTAssertTrue(poll(3) { self.title == "Key" })
        swipeTitle(left: true)
        XCTAssertTrue(poll(3) { self.title == "Tempo" })
        swipeTitle(left: false)
        XCTAssertTrue(poll(3) { self.title == "Key" })
    }

    /// Swipes over the shown card's title once the card stopped sliding: the title changes as the slide starts, and a
    /// swipe that lands while the card is still moving can miss it.
    private func swipeTitle(left: Bool) {
        let shown = app.staticTexts["tour-title"]
        let middle = app.frame.midX
        _ = poll(2) { abs(shown.frame.midX - middle) < 2 }
        let from = shown.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.01, thenDragTo: from.withOffset(CGVector(dx: left ? -160 : 160, dy: 0)),
                   withVelocity: .fast, thenHoldForDuration: 0.05)
    }

    /// The pieces work on the demo song: a key on the ring changes the key, Vocals mutes, the record slides to the
    /// next song and up to the track list, and the red dot records.
    func testPiecesWork() {
        launchTour(["--setup-page=key"])
        XCTAssertTrue(poll(3) { self.title == "Key" })
        // The cards beside the shown one stay in the tree, and the welcome card has a ring too.
        let ring = app.descendants(matching: .any)["tour-page-key"].descendants(matching: .any)["ring"]
        XCTAssertTrue(ring.appears(within: 3))
        // The slice to the right of the top one.
        ring.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.12)).tap()
        let key = app.descendants(matching: .any)["tour-page-key"].descendants(matching: .any)["keyPill"]
        XCTAssertTrue(poll(3) { (key.value as? String ?? "").contains { "+−".contains($0) } }, "the key didn't change")
        shot("tour-key-changed")
        next()
        next()
        XCTAssertTrue(poll(3) { self.title == "Instruments" })
        let vocals = app.descendants(matching: .any)["stem-vocals"]
        XCTAssertTrue(vocals.appears(within: 3))
        vocals.tap()
        XCTAssertTrue(poll(4) { vocals.value as? String == "0%" }, "Vocals didn't mute")
        XCTAssertTrue(app.buttons["playAllInstruments"].appears(within: 3))
        shot("tour-vocals-muted")
        next()
        next()
        XCTAssertTrue(poll(3) { self.title == "Gestures" })
        let record = app.descendants(matching: .any)["tour-gesture-record"]
        // A swipe on a record that is still sliding in can miss it: drag a set distance once the tour's song shows and
        // the record stopped moving. The song is the one in the tour's folder, or the stand-in without that folder.
        let page = app.descendants(matching: .any)["tour-page-gestures"]
        let song = page.staticTexts.matching(NSPredicate(format: "label IN %@", ["Night Ferry", "Paper Lanterns"])).firstMatch
        XCTAssertTrue(song.appears(within: 4))
        let left = record.frame.minX
        _ = poll(2) { abs(record.frame.minX - left) < 1 && record.isHittable }
        let middle = record.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.01, thenDragTo: middle.withOffset(CGVector(dx: -180, dy: 0)), withVelocity: .fast,
                     thenHoldForDuration: 0.05)
        XCTAssertTrue(poll(3) { self.app.descendants(matching: .any)["tour-gesture.next"].value as? String == "Done" })
        record.swipeUp()
        // The name of the list, on its heading. The player under the tour has a list with the same identifier, so the one
        // on the card is asked for.
        let heading = app.descendants(matching: .any)["tour-page-gestures"].descendants(matching: .any)["tracksName"]
        XCTAssertTrue(heading.appears(within: 3))
        shot("tour-track-list")
        // The heading is short, so a swipe on it can end under the 40 points that close the list: drag a set distance
        // once the list stopped moving.
        let top = heading.frame.minY
        _ = poll(2) { abs(heading.frame.minY - top) < 1 && heading.isHittable }
        let grip = heading.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.01, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 160)), withVelocity: .fast,
                   thenHoldForDuration: 0.05)
        XCTAssertTrue(poll(3) { self.app.descendants(matching: .any)["tour-gesture.close"].value as? String == "Done" })
        next()
        next()
        XCTAssertTrue(poll(3) { self.title == "Recordings" })
        app.buttons["tour-record"].tap()
        XCTAssertTrue(poll(3) { self.app.buttons["tour-record"].label == "Stop" })
        app.buttons["tour-record"].tap()
        XCTAssertTrue(poll(3) { self.app.descendants(matching: .any)["tour-recording-pill"].label.contains("BPM") })
    }

    /// iPhone only shows Choose Folder and Open Files, and Pair with a Mac pairs with the button under the cards.
    /// The Lyrics card's rows tick one after another: a slide down on the record shows the lyrics, a pinch open and a
    /// pinch closed zoom into the full screen lyrics and out again, and a slide up from under the lyrics hides them.
    /// The rows already done step aside while the full screen lyrics are open.
    func testLyricsRowsTick() {
        launchTour(["--setup-page=lyrics"])
        XCTAssertTrue(poll(3) { self.title == "Lyrics" })
        let page = app.descendants(matching: .any)["tour-page-lyrics"]
        // Only the newest row shows, so a row that came in says that the gesture before it counted.
        let row = { (name: String) in self.app.descendants(matching: .any)["tour-lyrics.\(name)"] }
        let record = page.descendants(matching: .any)["record"]
        XCTAssertTrue(record.appears(within: 4))
        // A drag while the card still moves in can start off the record.
        let top = record.frame.minY
        _ = poll(2) { abs(record.frame.minY - top) < 1 && record.isHittable }
        let middle = record.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        middle.press(forDuration: 0.01, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 180)), withVelocity: .fast,
                     thenHoldForDuration: 0.05)
        XCTAssertTrue(poll(3) { row("timing").exists && !row("show").exists }, "the slide down didn't show the lyrics")
        let lyrics = page.descendants(matching: .any)["lyrics"]
        XCTAssertTrue(lyrics.appears(within: 3))
        // The player's row under the lyrics.
        let timing = page.descendants(matching: .any)["lyricsTiming"]
        XCTAssertTrue(timing.appears(within: 3))
        XCTAssertTrue(page.descendants(matching: .any)["lyricsCapo"].exists)
        shot("tour-lyrics")
        page.descendants(matching: .any)["lyric-2"].coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).press(forDuration: 1.2)
        XCTAssertTrue(poll(3) { row("full").exists }, "a finger held on a line didn't set the timing")
        XCTAssertNotEqual(timing.value as? String, "0 s")
        timing.doubleTap()
        XCTAssertTrue(poll(3) { timing.value as? String == "0 s" }, "the double tap didn't put the timing back")
        lyrics.pinch(withScale: 2.2, velocity: 2)
        let full = page.descendants(matching: .any)["lyricsFull"]
        XCTAssertTrue(full.appears(within: 3), "the pinch open didn't open the full screen lyrics")
        XCTAssertTrue(poll(3) { row("close").exists })
        shot("tour-lyrics-full")
        full.pinch(withScale: 0.4, velocity: -2)
        XCTAssertTrue(poll(3) { row("hide").exists }, "the pinch closed didn't close the full screen lyrics")
        XCTAssertNotEqual(row("hide").value as? String, "Done")
        _ = poll(2) { !full.exists }
        // On the row under the lyrics, where the player's slide up hides them.
        let foot = timing.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        foot.press(forDuration: 0.01, thenDragTo: foot.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: .fast,
                   thenHoldForDuration: 0.05)
        XCTAssertTrue(poll(3) { row("hide").value as? String == "Done" }, "the slide up didn't hide the lyrics")
        shot("tour-lyrics-rows")
    }

    func testYourSongs() {
        launchTour(["--setup-page=songs"])
        XCTAssertTrue(poll(3) { self.title == "Your Music Library" })
        XCTAssertFalse(app.buttons["tour-next"].isEnabled)
        XCTAssertFalse(app.buttons["tour-choose-folder"].exists)
        app.buttons["tour-choice.phone"].tap()
        XCTAssertTrue(app.buttons["tour-choose-folder"].appears(within: 3))
        XCTAssertTrue(app.buttons["tour-open-files"].exists)
        XCTAssertTrue(app.buttons["tour-next"].isEnabled)
        shot("tour-songs-phone")
        app.buttons["tour-choice.mac"].tap()
        XCTAssertFalse(app.buttons["tour-choose-folder"].waitForExistence(timeout: 1))
        let pair = app.buttons["tour-pair"]
        XCTAssertTrue(pair.appears(within: 3))
        XCTAssertEqual(pair.label, "Pair with a Mac")
        pair.tap()
        let link = app.textFields["pairing-link"]
        XCTAssertTrue(link.appears(within: 5))
        link.tap()
        link.typeText("http://192.168.1.20:25471/pair/mock")
        app.buttons["Pair"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["paired"].appears(within: 5))
        // The sheet closes once the Mac pairs, or first asks whether this iPhone syncs the Mac's Synced folder.
        let noSync = app.buttons["pair-no-sync"]
        if noSync.waitForExistence(timeout: 2) { noSync.tap() }
        let paired = app.descendants(matching: .any)["tour-paired"]
        XCTAssertTrue(paired.appears(within: 4))
        XCTAssertEqual(paired.label, "Paired with Studio Mac")
        shot("tour-songs-mac")
        next()
        XCTAssertTrue(poll(3) { self.title == "Models" })
        XCTAssertTrue(app.staticTexts["Run operations on-device when the Mac is not available"].exists)
        app.buttons["tour-later"].tap()
        XCTAssertTrue(app.staticTexts["tour-title"].disappears(within: 4))
        waitForProbe("mac=Studio Mac")
    }

    /// Instrument separation is on from the start, and Download over cellular asks first with the size.
    func testModelsAskOverCellular() {
        launchTour(["--setup-page=models", "--cellular", "--no-models"])
        XCTAssertTrue(poll(3) { self.title == "Models" })
        let instruments = app.descendants(matching: .any)["tour-model.instruments"]
        XCTAssertEqual(instruments.value as? String, "On")
        XCTAssertEqual(app.descendants(matching: .any)["tour-model.winds"].value as? String, "Off")
        XCTAssertFalse(app.buttons["tour-skip"].exists)
        XCTAssertTrue(app.buttons["tour-later"].exists)
        shot("tour-models")
        app.buttons["tour-next"].tap()
        let question = app.alerts["Download the instrument separation model (328 MB) over cellular?"]
        XCTAssertTrue(question.appears(within: 3))
        shot("tour-models-cellular")
        question.buttons["Cancel"].tap()
        XCTAssertTrue(poll(3) { self.title == "Models" }, "Cancel closed the tour")
        // With every tile off, the button only ends the tour.
        instruments.tap()
        XCTAssertTrue(poll(2) { instruments.value as? String == "Off" })
        XCTAssertEqual(app.buttons["tour-next"].label, "Continue")
        app.buttons["tour-next"].tap()
        XCTAssertTrue(app.staticTexts["tour-title"].disappears(within: 4))
        waitForProbe("setup=true")
    }
}

/// The real app on an iPhone that no Mac was paired with: the tour shows, Skip ends it, and Pair a Mac in Settings opens
/// the pairing sheet. Bonjour browsing, which makes iOS ask for Local Network access, starts only with that sheet; the
/// MacLink lines of the simulator's log show it. It runs only with `TEST_RUNNER_MUSKEY_LIVE_SETUP=1`, on a new
/// simulator, and never pairs.
final class LiveSetupTests: XCTestCase {
    func testSkipThenPairFromSettings() throws {
        guard ProcessInfo.processInfo.environment["MUSKEY_LIVE_SETUP"] == "1" else { throw XCTSkip("set TEST_RUNNER_MUSKEY_LIVE_SETUP=1") }
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["tour-title"].waitForExistence(timeout: 15), "The tour didn't show")
        // Time for the log to show that browsing waits.
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        app.buttons["tour-skip"].tap()
        // A new install has no songs, so Settings shows from the start, without the glass button.
        let settings = app.buttons["Settings"]
        if !settings.waitForExistence(timeout: 10) {
            let controls = app.buttons["songs-controls"]
            XCTAssertTrue(controls.waitForExistence(timeout: 5))
            controls.tap()
        }
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let pair = app.buttons["Pair a Mac"]
        XCTAssertTrue(pair.waitForExistence(timeout: 3))
        pair.tap()
        XCTAssertTrue(app.navigationBars["Pair a Mac"].waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(3))
    }
}
