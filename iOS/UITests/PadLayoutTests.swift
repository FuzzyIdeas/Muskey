import XCTest

/// The layout of a wide iPad window: sideways, the disc in the middle between a card of tools and a card of songs,
/// which open from their handles; upright, Now Playing beside the rail of albums or lyrics, which moves to either side.
/// They run only on an iPad; on an iPhone they are skipped.
final class PadLayoutTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("The wide layout is for an iPad") }
    }

    override func tearDown() {
        if XCUIDevice.shared.orientation != .portrait { XCUIDevice.shared.orientation = .portrait }
    }

    private func launch(_ orientation: UIDeviceOrientation, _ arguments: [String] = []) {
        XCUIDevice.shared.orientation = orientation
        app = XCUIApplication.mock(["--scenario=playing", "--paused"] + arguments)
        app.launch()
        XCTAssertTrue(element("record").appears(within: 8))
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func waitFor(timeout: TimeInterval = 4, _ condition: () -> Bool, _ message: String = "") {
        XCTAssertTrue(poll(timeout, condition), message)
    }

    // MARK: Sideways

    /// The disc sits in the middle, with the tools in a closed card on its left and the songs in one on its right.
    func testDiscSitsBetweenTwoClosedCardsSideways() {
        launch(.landscapeLeft)
        let record = element("record").frame
        let tools = element("centreTools"), songs = element("centreSongs")
        XCTAssertTrue(tools.appears(within: 4))
        XCTAssertLessThan(tools.frame.maxX, record.minX, "the tools sit on the left of the disc")
        XCTAssertGreaterThan(songs.frame.minX, record.maxX, "the songs sit on the right of the disc")
        XCTAssertEqual(element("centreToolsHandle").value as? String, "Closed")
        XCTAssertEqual(element("centreSongsHandle").value as? String, "Closed")
        XCTAssertTrue(element("upNext.Salt and Cedar").exists, "Up next lists the next song of the album")
        XCTAssertFalse(element("lyric-0").exists, "no lyrics while the songs card is closed")
        XCTAssertTrue(element("songsButton").takesTouch, "the page still turns to the songs")
        XCTAssertFalse(element("rail").exists, "no rail sideways")
    }

    /// The songs card opens on the album's songs, and its Lyrics tab plays from a line that is tapped.
    func testSongsCardOpensOnItsTabsSideways() {
        launch(.landscapeLeft)
        element("centreSongsHandle").tap()
        waitFor({ self.element("centreSongsHandle").value as? String == "Open" }, "the handle opens the card")
        XCTAssertTrue(element("centreTracks").appears(within: 4), "the album's songs fill the card")
        element("centre-tab.lyrics").tap()
        let line = element("lyric-3")
        XCTAssertTrue(line.appears(within: 4))
        let before = elapsed()
        line.tap()
        waitFor({ self.elapsed() > before + 3 }, "the song plays from the line that was tapped")
    }

    func testTracksTurnOverOnTheRecordSideways() {
        launch(.landscapeLeft)
        element("record").swipeUp()
        XCTAssertTrue(element("tracks").appears(within: 4))
        XCTAssertEqual(element("centreSongsHandle").value as? String, "Closed", "the songs card stays closed")
    }

    /// Tempo shows in the closed tools card on the left of the transport, and Transcribe once the card opens.
    func testToolsCardOpensFromItsHandleSideways() {
        launch(.landscapeLeft)
        XCTAssertTrue(element("tempo").appears(within: 4))
        XCTAssertTrue(element("tempo").takesTouch)
        XCTAssertLessThan(element("tempo").frame.maxX, element("playButton").frame.minX, "Tempo sits on the left of the transport")
        XCTAssertFalse(element("dockHandle").exists, "no dock sideways")
        element("centreToolsHandle").tap()
        waitFor({ self.element("centreToolsHandle").value as? String == "Open" }, "the handle opens the card")
        XCTAssertTrue(element("transcribe").appears(within: 4))
    }

    /// Run more accurate separation is a button at the right end of the Instruments row in the tools card, and asks first, as the menu does.
    func testAccurateSeparationIsAButtonBesideInstrumentsSideways() {
        launch(.landscapeLeft, ["--accurate-offer"])
        let run = element("accurateRun")
        XCTAssertTrue(run.appears(within: 4))
        XCTAssertEqual(run.label, "Run more accurate separation")
        let card = element("centreTools").frame
        XCTAssertLessThan(card.maxX - run.frame.maxX, 30, "the button ends the row on the right: \(run.frame) in \(card)")
        run.tap()
        XCTAssertTrue(app.alerts["Run more accurate stem separation?"].appears(within: 4))
    }

    // MARK: Upright

    func testRailFloatsBesideNowPlayingUpright() {
        launch(.portrait)
        let rail = element("rail")
        XCTAssertTrue(rail.appears(within: 4))
        XCTAssertLessThan(rail.frame.maxX, element("record").frame.minX, "the rail is on the left of the record")
        XCTAssertTrue(element("rail-flow").exists, "the albums riffle in the rail")
        XCTAssertTrue(element("songsButton").takesTouch)
    }

    func testRailMovesToTheOtherSide() {
        launch(.portrait)
        let grabber = element("railGrabber")
        XCTAssertTrue(grabber.appears(within: 4))
        let start = grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 500, dy: 0)))
        waitFor({ self.element("rail").frame.minX > self.element("record").frame.maxX }, "the rail moved to the right of the record")
    }

    func testRailShowsTheLyricsBesideTheRecord() {
        launch(.portrait)
        element("railLyricsButton").tap()
        XCTAssertTrue(element("railLyrics").appears(within: 4))
        XCTAssertTrue(element("record").takesTouch, "the record stays on the disc")
        // The timing is in the rail, between the tabs and the lyrics, and not in the top row as well.
        let timing = element("lyricsTiming")
        waitFor({ timing.takesTouch }, "the timing shows in the rail")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "lyricsTiming").count, 1)
        XCTAssertLessThan(timing.frame.maxX, element("rail").frame.maxX)
        XCTAssertGreaterThanOrEqual(timing.frame.minY, element("railLyricsButton").frame.maxY)
        // A press wakes it, and it rests again a few seconds later.
        let resting = timing.frame.height
        element("lyricsLater").tap()
        waitFor({ timing.frame.height > resting * 1.1 }, "a press wakes the timing")
        XCTAssertTrue(poll(9) { timing.frame.height < resting * 1.05 }, "the timing rests after a few seconds")
        element("railAlbums").tap()
        XCTAssertTrue(element("rail-flow").appears(within: 4))
    }

    func testRailOpensAFolderOnTheSongsFace() {
        launch(.portrait)
        element("railMore").tap()
        let folder = element("railFolder.iPhone")
        XCTAssertTrue(folder.appears(within: 4))
        folder.tap()
        XCTAssertTrue(app.navigationBars.buttons.firstMatch.appears(within: 4), "the folder opens on the songs face")
    }

    /// A song played from the album beside the riffle shows on the record, as on an iPhone.
    func testPlayingASongUprightTurnsToNowPlaying() {
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication.mock(["--scenario=songs", "--album-view=flow"])
        app.launch()
        let song = element("album.Salt and Cedar")
        XCTAssertTrue(song.appears(within: 8))
        XCTAssertFalse(element("record").takesTouch, "the songs show first")
        song.tap()
        waitFor({ self.element("record").takesTouch }, "the page turned to the record")
        XCTAssertTrue(app.staticTexts["Salt and Cedar"].firstMatch.exists)
    }

    /// The album that plays stands in front in the rail beside Now Playing.
    func testRailShowsTheAlbumThatPlays() {
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication.mock(["--scenario=songs", "--album-view=grid"])
        app.launch()
        XCTAssertTrue(element("pad-back").appears(within: 8))
        let sleeves = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album-tile'"))
        guard let other = sleeves.allElementsBoundByIndex.first(where: { $0.isHittable && !$0.label.hasPrefix("Low Tide") }) else {
            return XCTFail("no other album in the grid")
        }
        let title = String(other.label.prefix { $0 != "," })
        other.tap()
        if element("pad-album-play").appears(within: 2), !element("record").takesTouch { element("pad-album-play").tap() }
        waitFor({ self.element("record").takesTouch }, "the page turned to the record")
        let rail = element("rail-flow")
        waitFor({ ("\(rail.label) \(rail.value as? String ?? "")").contains(title) }, "\(title) is in front in the rail")
    }

    func testRecordingScreenStaysOpenAcrossATurn() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.mock(["--scenario=songs", "--studio=paused", "--recording-screen"])
        app.launch()
        let clock = element("rec-clock")
        XCTAssertTrue(clock.appears(within: 8))
        XCUIDevice.shared.orientation = .portrait
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertTrue(clock.exists, "the recording screen stays open while the window turns")
    }

    /// A slide on Play changes the volume in both layouts, and a tap still plays.
    func testSlideOnPlayChangesTheVolume() {
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            launch(orientation)
            let play = element("playButton")
            let before = volume()
            let start = play.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -50)), withVelocity: .default, thenHoldForDuration: 0.05)
            waitFor({ self.volume() > before + 10 }, "a slide up turns the volume up")
            XCTAssertEqual(play.label, "Play", "a slide doesn't play the song")
            play.tap()
            waitFor({ play.label == "Pause" }, "a tap plays")
            play.tap()
            waitFor({ play.label == "Play" }, "a tap pauses")
        }
    }

    /// Beside the record, a slide up or down changes the volume: over the closed cards as far as the edges of the screen
    /// sideways, and in the corners around the disc upright. An open card keeps its touches.
    func testSlideBesideTheRecordChangesTheVolume() {
        func slide(from x: CGFloat, _ y: CGFloat, by dy: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)), withVelocity: .default, thenHoldForDuration: 0.05)
        }
        launch(.landscapeLeft)
        var ring = element("ring").frame, before = volume()
        slide(from: 60, ring.midY, by: -50)
        waitFor({ self.volume() > before + 10 }, "on the left, sideways")
        before = volume()
        slide(from: app.frame.width - 60, ring.midY, by: 70)
        waitFor({ self.volume() < before - 15 }, "on the right, sideways")
        launch(.landscapeLeft, ["--centre-open=tools"])
        before = volume()
        slide(from: element("centreTools").frame.maxX - 6, ring.midY, by: -50)
        XCTAssertFalse(poll(1) { self.volume() != before }, "an open card")
        launch(.portrait)
        ring = element("ring").frame
        before = volume()
        let outside = (ring.width / 2 + 12) * 0.5.squareRoot()
        slide(from: ring.midX - outside, ring.midY - outside, by: -50)
        waitFor({ self.volume() > before + 10 }, "on the left, upright")
        before = volume()
        slide(from: ring.midX + outside, ring.midY - outside, by: 70)
        waitFor({ self.volume() < before - 15 }, "on the right, upright")
        XCTAssertEqual(element("playButton").label, "Play")
    }

    /// A scratch plays a random album from anywhere on the backdrop of Now Playing, but not from an open card.
    func testScratchBesideTheRecordPlaysARandomAlbum() throws {
        /// Four quick strokes on a diagonal, from this point up and to the right.
        func scratch(from x: CGFloat, _ y: CGFloat, _ orientation: UIInterfaceOrientation) throws {
            var path: [(CGPoint, Double)] = []
            for i in 0 ... 16 {
                let part = CGFloat(i % 8) / 4, far = part <= 1 ? part : 2 - part
                let point = CGPoint(x: x + 60 * far, y: y - 50 * far)
                // An event has the points of the upright screen.
                path.append((orientation == .portrait ? point : CGPoint(x: app.frame.height - point.y, y: point.x), 0.03 * Double(i)))
            }
            try TwoFingers.perform([path], orientation: orientation)
        }
        let plays = { self.element("playButton").label == "Pause" }

        launch(.landscapeLeft)
        var ring = element("ring").frame
        try scratch(from: 40, ring.midY, .landscapeRight)
        waitFor(plays, "on the left, sideways")
        launch(.landscapeLeft)
        try scratch(from: app.frame.width - 100, ring.minY + 60, .landscapeRight)
        waitFor(plays, "on the right, sideways")
        launch(.landscapeLeft, ["--centre-open=tools"])
        try scratch(from: 60, ring.minY + 60, .landscapeRight)
        XCTAssertFalse(poll(1.5, plays), "an open card")
        launch(.portrait)
        ring = element("ring").frame
        try scratch(from: app.frame.width - 70, ring.minY + 20, .portrait)
        waitFor(plays, "beside the rail, upright")
    }

    private func volume() -> Int { Int((element("playButton").value as? String ?? "").filter(\.isNumber)) ?? -1 }

    // MARK: Keys

    /// The plain arrows change the key, as on the Mac, so seeking takes Shift.
    func testSpaceAndShiftArrowsPlayAndSeek() {
        launch(.landscapeLeft)
        let play = element("playButton")
        XCTAssertEqual(play.label, "Play")
        app.typeKey(XCUIKeyboardKey.space.rawValue, modifierFlags: [])
        waitFor({ play.label == "Pause" }, "Space plays")
        app.typeKey(XCUIKeyboardKey.space.rawValue, modifierFlags: [])
        waitFor({ play.label == "Play" }, "Space pauses")
        let start = elapsed()
        app.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: .shift)
        waitFor({ self.elapsed() >= start + 4.5 }, "⇧→ goes forward 5 seconds")
        app.typeKey(XCUIKeyboardKey.leftArrow.rawValue, modifierFlags: .shift)
        waitFor({ self.elapsed() < start + 1 }, "⇧← goes back 5 seconds")
    }

    /// The elapsed time, from the waveform's value, in seconds.
    private func elapsed() -> Double {
        let value = element("waveform").value as? String ?? ""
        let parts = (value.split(separator: " ").first ?? "").split(separator: ":").compactMap { Double($0) }
        return parts.count == 2 ? parts[0] * 60 + parts[1] : -1
    }

    /// Sideways, L shows the lyrics on the disc, as a slide down does, and L again brings the record back.
    func testLyricsKeyShowsTheLyricsOnTheDiscSideways() {
        launch(.landscapeLeft)
        app.typeKey("l", modifierFlags: [])
        XCTAssertTrue(element("lyrics").appears(within: 4), "L shows the lyrics on the disc")
        app.typeKey("l", modifierFlags: [])
        XCTAssertTrue(element("lyrics").disappears(within: 4), "L again brings the record back")
    }

    // MARK: Sidebar

    /// The buttons of the row under the two columns open their tabs of the sidebar, also while the keyboard of the
    /// sidebar's search bar is up, and the face keeps its two columns: the iPhone's search bar never opens. The keyboard
    /// used to make the window wider than tall, which turned the face into the sideways one.
    func testRowButtonsOpenTheirSidebarTabsUpright() throws {
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication.mock(["--scenario=library", "--album-view=cabinet", "--albums=30"])
        app.launch()
        let search = element("songs-search")
        let sidebar = element("songs-sidebar")
        XCTAssertTrue(search.appears(within: 8))
        search.tap()
        XCTAssertTrue(element("sidebar-search-empty").appears(within: 4))
        waitFor({ self.element("sidebar-tab.search").isSelected }, "Search opens its tab")
        try padShot("sidebar-search")
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(element("sidebar-results").appears(within: 4))
        // The on-screen keyboard goes down once a hardware key types, and the row slides down with it.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        try padShot("sidebar-results")
        XCTAssertFalse(element("search-close").exists, "the iPhone's search bar stays closed")
        XCTAssertTrue(sidebar.exists, "the row keeps its buttons")

        element("songs-add-link").tap()
        waitFor({ self.element("sidebar-tab.activity").isSelected }, "Add a Link opens Activity")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        search.tap()
        waitFor({ self.element("sidebar-tab.search").isSelected }, "Search opens its tab again")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        // Search on its own tab closes the sidebar, and its search with it.
        search.tap()
        waitFor({ !self.element("pad-sidebar").exists }, "the sidebar closes")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(element("search-close").exists, "the iPhone's search bar stays closed")
        XCTAssertTrue(sidebar.exists, "the face keeps its two columns")
        try padShot("sidebar-closed")
    }

    private func padShot(_ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["PAD_SHOTS"] else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    func testSpaceInTheSearchBarTypesASpace() {
        XCUIDevice.shared.orientation = .landscapeLeft
        app = XCUIApplication.mock(["--scenario=songs", "--paused", "--search-open"])
        app.launch()
        let search = element("search")
        XCTAssertTrue(search.appears(within: 4))
        search.tap()
        for key in ["a", XCUIKeyboardKey.space.rawValue, "b"] {
            app.typeKey(key, modifierFlags: [])
        }
        waitFor({ (search.value as? String) == "a b" }, "the search bar has the space")
        XCTAssertEqual(element("playButton").label, "Play", "the song stays paused")
    }
}

/// The search bar with each kind of keyboard on an iPad: the on-screen one, and the bar of shortcuts that shows instead
/// once a hardware keyboard types. Sideways, the bar sits right above either, beside Now Playing. Upright, it sits at
/// the top of the sidebar, which stays beside the riffle with either keyboard. With `PAD_SHOTS` set, each case leaves a
/// screenshot there.
final class PadKeyboardTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("The wide layout is for an iPad") }
    }

    override func tearDown() {
        if XCUIDevice.shared.orientation != .portrait { XCUIDevice.shared.orientation = .portrait }
    }

    func testSearchBarAboveTheKeyboardUpright() throws {
        try check(.portrait, name: "upright")
    }

    func testSearchBarAboveTheKeyboardSideways() throws {
        try check(.landscapeLeft, name: "sideways")
    }

    private func check(_ orientation: UIDeviceOrientation, name: String) throws {
        XCUIDevice.shared.orientation = orientation
        app = XCUIApplication.mock(["--scenario=songs", "--search-open", "--paused"])
        app.launch()
        // The search bar's field, and not the Search button or the sidebar's Search tab, which have the same label.
        let search = app.textFields["search"].firstMatch
        XCTAssertTrue(search.appears(within: 6))
        search.tap()
        let window = app.windows.firstMatch.frame
        let upright = orientation == .portrait

        // The on-screen keyboard.
        let keyboard = app.keyboards.firstMatch
        if keyboard.appears(within: 3) {
            if upright {
                XCTAssertTrue(poll(3) { search.isHittable && search.frame.maxY < keyboard.frame.minY }, "above the keyboard: \(search.frame) \(keyboard.frame)")
                XCTAssertTrue(app.descendants(matching: .any)["pad-sidebar"].exists, "in the sidebar")
            } else {
                XCTAssertTrue(poll(3) { abs(search.frame.maxY - keyboard.frame.minY) < 80 }, "right above the keyboard: \(search.frame) \(keyboard.frame)")
            }
            try shot("keyboard-\(name)")
        }

        // A hardware keyboard types. With one connected, the bar of shortcuts shows instead of the on-screen keyboard.
        app.typeKey("a", modifierFlags: [])
        XCTAssertTrue(poll(4) { (search.value as? String) == "a" })
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        try shot("hardware-\(name)")
        let frame = search.frame
        XCTAssertTrue(search.isHittable)
        XCTAssertLessThan(frame.maxY, window.height, "on the screen: \(frame)")
        if upright {
            XCTAssertTrue(app.descendants(matching: .any)["pad-sidebar"].exists, "in the sidebar")
            XCTAssertFalse(app.descendants(matching: .any)["search-close"].exists, "the iPhone's search bar stays closed")
        } else if keyboard.exists {
            XCTAssertLessThan(abs(frame.maxY - keyboard.frame.minY), 80, "right above the keyboard: \(frame) \(keyboard.frame)")
        } else {
            // Only the bar of shortcuts is left, under 80 points tall.
            XCTAssertGreaterThan(frame.maxY, window.height - 160, "right above the bar of shortcuts: \(frame)")
        }
    }

    private func shot(_ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["PAD_SHOTS"] else { return }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }
}

/// Screenshots of any screen in any orientation, for comparing layouts by eye. It runs only when `PAD_SHOTS` names a
/// folder and `PAD_PLAN` lists the shots, as `name|portrait|--scenario=lyrics --paused;name2|landscape|…` (passed
/// with the `TEST_RUNNER_` prefix to `xcodebuild test-without-building`). Shots of a landscape screen come in the
/// portrait frame with an orientation tag, which some viewers ignore.
final class PadShots: XCTestCase {
    func testShots() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let dir = environment["PAD_SHOTS"], let plan = environment["PAD_PLAN"] else {
            throw XCTSkip("PAD_SHOTS and PAD_PLAN are not set")
        }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let wait = environment["PAD_WAIT"].flatMap(Double.init) ?? 3
        for entry in plan.split(separator: ";") {
            let parts = entry.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2 else { continue }
            let arguments = parts.count > 2 ? parts[2].split(separator: " ").map(String.init) : []
            XCUIDevice.shared.orientation = parts[1] == "landscape" ? .landscapeLeft : .portrait
            let app = XCUIApplication.mock(arguments)
            app.launch()
            RunLoop.current.run(until: Date().addingTimeInterval(wait))
            let png = XCUIScreen.main.screenshot().pngRepresentation
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(parts[0]).png"))
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }
}

