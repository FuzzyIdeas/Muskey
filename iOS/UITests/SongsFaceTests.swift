import XCTest

/// The songs face, Settings and Pair a Mac with mocks. A test reads what plays from the face's probe, a tiny element
/// that only mock launches have. With `TEST_RUNNER_SONGS_SHOTS=<folder>`, each state is saved there as a PNG.
///
/// The tests are split into classes by the part of the face that they cover, since parallel testing gives each
/// simulator a whole class at a time. The helpers live in this base class, which has no tests of its own.
class SongsFaceTestCase: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        // A test that turned the simulator sideways leaves it upright for the next one.
        if XCUIDevice.shared.orientation != .portrait { XCUIDevice.shared.orientation = .portrait }
    }

    // MARK: Helpers

    func launch(_ scenario: String, _ extra: [String] = []) {
        app = XCUIApplication.mock(["--scenario=\(scenario)"] + extra)
        app.launch()
        // With fewer than five songs, Search shows from the start in place of the glass button.
        XCTAssertTrue(poll(8) { self.controls.exists || self.app.buttons["songs-search"].exists })
        // Scenarios with nothing playing open on the player face. Right after launch the glass button can exist before
        // it takes a touch, so the Songs button is only tapped once the player face shows.
        if poll(3, { self.songsFaceUp || self.songsButtonHittable }), !songsFaceUp {
            app.buttons["Songs"].tap()
            _ = poll(3) { self.songsFaceUp }
        }
    }

    /// The glass button at the bottom right of the songs face, which opens its controls.
    var controls: XCUIElement { app.buttons["songs-controls"] }

    /// Closes the open glass controls with the glass button, which sits at the bottom right of the frame that it
    /// reports while they are open.
    func closeControls() {
        controls.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1)).withOffset(CGVector(dx: -24, dy: -24)).tap()
        XCTAssertTrue(app.buttons["songs-search"].disappears(within: 3))
    }

    func openControls() {
        guard !app.buttons["songs-search"].exists else { return }
        controls.tap()
        XCTAssertTrue(app.buttons["songs-search"].appears(within: 3))
    }

    /// Taps one of the glass controls: `songs-search`, `songs-record`, `Settings`, `albums-order` or `albums-shuffle`.
    func tapControl(_ id: String) {
        openControls()
        let button = app.buttons[id]
        XCTAssertTrue(button.appears(within: 3), "no \(id) in the glass controls")
        button.tap()
    }

    /// The search bar at the bottom, opened from the glass controls unless it shows.
    @discardableResult
    func openSearch() -> XCUIElement {
        let search = app.textFields["search"]
        if !search.exists { tapControl("songs-search") }
        XCTAssertTrue(search.appears(within: 3))
        return search
    }

    /// The songs face is up: its glass button shows, or its search bar while that is open.
    var songsFaceUp: Bool {
        [controls, app.textFields["search"]].contains(where: \.takesTouch)
    }

    var probe: String { app.staticTexts["probe"].label }

    func waitForProbe(_ text: String, timeout: TimeInterval = 6, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.staticTexts["probe"].exists, probe.contains(text) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("probe never had \(text): \(app.staticTexts["probe"].exists ? probe : "no probe")", file: file, line: line)
    }

    func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        guard let dir = ProcessInfo.processInfo.environment["SONGS_SHOTS"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let device = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? "device"
        let look = ProcessInfo.processInfo.environment["SONGS_LOOK"] ?? "light"
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(device)-\(look)-\(name).png".replacingOccurrences(of: " ", with: "_")))
    }

    /// Scrolls the songs list until an element shows.
    @discardableResult
    func reveal(_ element: XCUIElement, up: Bool = true, tries: Int = 8) -> XCUIElement {
        var n = 0
        while !(element.exists && element.isHittable), n < tries {
            let list = app.collectionViews.firstMatch
            up ? list.swipeUp(velocity: .slow) : list.swipeDown(velocity: .slow)
            n += 1
        }
        XCTAssertTrue(element.exists, "\(element) never showed")
        if n > 0 { settle(element) }
        return element
    }

    /// Whether a row of the grid's album sleeves shows, after scrolling past the shelves above the albums (Recordings,
    /// Sessions), which can fill the first screen.
    func albumRowShows(swipes: Int = 3) -> Bool {
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album-tile.'"))
        let shows = { tiles.allElementsBoundByIndex.contains { $0.isHittable } }
        if poll(2, shows) { return true }
        for _ in 0 ..< swipes {
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
            if poll(1, shows) { return true }
        }
        return false
    }

    /// Opens an album's songs under its row with a long press on its sleeve, since a tap plays the album.
    @discardableResult
    func openAlbum(_ title: String, tries: Int = 8) -> XCUIElement {
        let tile = reveal(app.buttons["album-tile.\(title)"], tries: tries)
        // A sleeve that the swipes left at the bottom edge, under the mini player, is dragged up into full view.
        let list = app.collectionViews.firstMatch
        var drags = 0
        while tile.frame.maxY > list.frame.maxY - 140, drags < 4 {
            let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.7))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -220)), withVelocity: .slow, thenHoldForDuration: 0.2)
            settle(tile)
            drags += 1
        }
        tile.press(forDuration: 0.7)
        return tile
    }

    /// Waits until an element stays in one place. A tap that lands while the list still coasts from a swipe only
    /// stops the scroll.
    func settle(_ element: XCUIElement) {
        var last = element.frame
        for _ in 0 ..< 12 {
            Thread.sleep(forTimeInterval: 0.15)
            let now = element.frame
            if now == last { return }
            last = now
        }
    }

    /// Taps a switch until its value changes, at most three times.
    func flip(_ toggle: XCUIElement) {
        let before = toggle.value as? String ?? ""
        for _ in 0 ..< 3 {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            if poll(1.5, { toggle.value as? String ?? "" != before }) { return }
            // On a small iPhone the last row can sit over the home indicator, where the system takes the tap.
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
            settle(toggle)
        }
        XCTFail("\(toggle) never changed from \(before)")
    }

    func backToSongs() {
        let songs = app.buttons["Songs"]
        XCTAssertTrue(songs.appears(within: 5))
        songs.tap()
        // Mid-turn, the button has no point to tap and asking whether it is hittable fails the test. The tests turn
        // animations off, so the page has turned by the time the tap returns.
        XCTAssertTrue(poll(5) { !self.songsButtonHittable }, "the Songs button still shows")
        // A folder that was open stays open, so the search bar of the top level isn't always there, but the glass
        // button shows over every folder.
        _ = poll(2) { self.songsFaceUp }
    }

    /// Waits until an element's label has some text, like a red pill inside a row's button.
    func waitForLabel(_ element: XCUIElement, _ text: String, timeout: TimeInterval = 6) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.label.contains(text) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }

    var songsButtonHittable: Bool {
        app.buttons["Songs"].takesTouch
    }

    /// Waits for the player face: the songs face is gone and the player's Songs button takes a touch.
    func onPlayerFace() -> Bool {
        poll(4.7) { !self.songsFaceUp && self.songsButtonHittable }
    }

    func swipeAndTap(_ row: XCUIElement, right: Bool, action: String) {
        right ? row.swipeRight() : row.swipeLeft()
        let button = app.buttons[action]
        if button.appears(within: 1.5), button.isHittable { button.tap() }
    }

    func openSettings() {
        tapControl("Settings")
        XCTAssertTrue(app.navigationBars["Settings"].appears(within: 5))
    }
}

// MARK: Playing from each list

/// Playing from an album, an artist, Recents and a folder, and the orders of the albums.
final class SongsPlayTests: SongsFaceTestCase {

    func testPlayFromAlbum() {
        launch("songs")
        openAlbum("Low Tide")
        let row = reveal(app.buttons["album.Northbound"])
        shot("album-open")
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Northbound|context=album:ada vale")
    }

    func testPlayFromArtist() {
        launch("songs")
        // The artist's name heads the songs of an open album, and a tap on it plays the artist.
        openAlbum("Quiet Engines")
        reveal(app.buttons["artist-play.Mira Os"]).tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Harbour Lights|context=artist:Mira Os")
    }

    func testPlayFromRecents() {
        launch("library")
        shot("library-top")
        reveal(app.buttons["recent.Harbour Lights"]).tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Harbour Lights|context=recents")
    }

    func testPlayFromFolder() {
        launch("library")
        reveal(app.buttons["folder.iPhone"]).tap()
        let row = app.buttons["folder.Night Ferry"]
        XCTAssertTrue(row.appears(within: 5))
        shot("folder-iphone")
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Night Ferry|context=folder:local:Mira Os/Quiet Engines")
    }

    /// The album tiles that show, in reading order.
    private func shownAlbums() -> [String] {
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album-tile.'")).allElementsBoundByIndex
        return tiles.filter { $0.isHittable }
            .sorted { ($0.frame.minY.rounded(), $0.frame.minX) < ($1.frame.minY.rounded(), $1.frame.minX) }
            .map(\.identifier)
    }

    /// The albums' order as CarPlay has it: A–Z by default, Smart and Random from the menu on the first heading, and
    /// a shuffle button in those two that draws another order.
    func testAlbumOrders() {
        launch("library", ["--albums=30"])
        let order = reveal(app.buttons["albums-order"])
        XCTAssertEqual(order.value as? String, "A–Z")
        XCTAssertFalse(app.buttons["albums-shuffle"].exists)
        shot("albums-order-az")

        order.tap()
        let random = app.buttons["Random"]
        XCTAssertTrue(random.appears(within: 3))
        shot("albums-order-menu")
        random.tap()
        // Random and Smart fill the face with the sleeves, without the list, and the glass controls carry the order and
        // the shuffle button.
        XCTAssertTrue(sleeveFlow.appears(within: 3))
        XCTAssertTrue(shownAlbums().isEmpty)
        XCTAssertFalse(app.staticTexts["Recents"].exists)
        openControls()
        XCTAssertEqual(app.buttons["albums-order"].value as? String, "Random")
        XCTAssertTrue(app.buttons["albums-shuffle"].exists)
        closeControls()
        let before = flowValue()
        XCTAssertEqual(flowPlace(before)?.index, 1, before)
        // A new draw riffles back to its first album. Three draws in a row that start with the same one of about 40 albums
        // would mean the button does nothing.
        var changed = false
        for _ in 0 ..< 3 where !changed {
            tapControl("albums-shuffle")
            let now = flowValue()
            XCTAssertEqual(flowPlace(now)?.index, 1, now)
            changed = now != before
        }
        XCTAssertTrue(changed, "the shuffle button kept \(before)")
        shot("albums-order-random")

        tapControl("albums-order")
        XCTAssertTrue(app.buttons["Smart"].appears(within: 3))
        app.buttons["Smart"].tap()
        XCTAssertTrue(sleeveFlow.appears(within: 3))
        openControls()
        XCTAssertEqual(app.buttons["albums-order"].value as? String, "Smart")
        shot("albums-order-smart")

        // A–Z from the glass controls goes back to the list, with the order on the albums' heading again.
        app.buttons["albums-order"].tap()
        XCTAssertTrue(app.buttons["A–Z"].appears(within: 3))
        app.buttons["A–Z"].tap()
        XCTAssertTrue(sleeveFlow.disappears(within: 3))
        XCTAssertTrue(albumRowShows())
        XCTAssertFalse(shownAlbums().isEmpty)
        XCTAssertEqual(reveal(app.buttons["albums-order"]).value as? String, "A–Z")
        XCTAssertFalse(app.buttons["albums-shuffle"].exists)
    }
}

// MARK: Sleeve flow

extension SongsFaceTestCase {
    var sleeveFlow: XCUIElement { app.descendants(matching: .any)["sleeve-flow"] }

    /// The flow's VoiceOver value once it stands still: the album in front, its artist and its place.
    func flowValue(timeout: TimeInterval = 5) -> String {
        var last = sleeveFlow.value as? String ?? ""
        var since = Date()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            let now = sleeveFlow.value as? String ?? ""
            if now != last {
                last = now
                since = Date()
            } else if Date().timeIntervalSince(since) > 0.6 {
                break
            }
        }
        return last
    }

    /// The place at the end of the flow's value, like 3 of 120.
    func flowPlace(_ value: String) -> (index: Int, count: Int)? {
        guard let match = value.firstMatch(of: /(\d+) of (\d+)$/), let index = Int(match.1), let count = Int(match.2) else { return nil }
        return (index, count)
    }

    /// A point of the screen, from its top left corner as 0, 0 to its bottom right corner as 1, 1.
    func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    /// The front sleeve's middle, a little above the middle of the screen in portrait.
    var frontSleeve: XCUICoordinate { point(0.5, 0.45) }
}

/// Riffle motion: a slow drag down moves one album for about every fingertip of travel, toward the later albums, and a
/// fast drag crosses the whole library. On an iPhone and in the column of an upright iPad, where Riffle is the default.
final class CabinetRiffleTests: SongsFaceTestCase {
    func testSlowDragMovesAlbumByAlbumAndAFastOneCrossesTheLibrary() {
        launch("library", ["--albums=60", "--album-order=random", "--cabinet-motion=riffle", "--sleeve-flow-at=8"])
        let flow = sleeveFlow
        XCTAssertTrue(flow.appears(within: 4))
        waitForProbe("motion=riffle")
        let first = flowValue()
        guard let start = flowPlace(first) else { return XCTFail("no place in \(first)") }
        shot("riffle-rest")
        let height = max(flow.frame.height, 1)
        func at(_ y: CGFloat) -> XCUICoordinate { flow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y)) }

        // 110 points down, slowly, as a riffle that reads covers: 22 points for each album.
        at(0.35).press(forDuration: 0.15, thenDragTo: at(0.35 + 110 / height), withVelocity: XCUIGestureVelocity(120),
                       thenHoldForDuration: 0.3)
        let slow = flowValue()
        guard let moved = flowPlace(slow)?.index else { return XCTFail("no place in \(slow)") }
        XCTAssertTrue((start.index + 3 ... start.index + 7).contains(moved), "110 points down went from \(start.index) to \(moved)")
        shot("riffle-slow")

        // Clear of the status bar, where a drag down opens Notification Center, and fast: the last album.
        at(0.15).press(forDuration: 0.02, thenDragTo: at(0.9), withVelocity: XCUIGestureVelocity(3000), thenHoldForDuration: 0.2)
        let bottom = flowValue()
        XCTAssertEqual(flowPlace(bottom)?.index, start.count, bottom)
        shot("riffle-bottom")

        // From above the iPhone's search bar and mini player, which take the touches at the bottom of the screen, fast up:
        // the Recordings box, which has no place among the albums, or one of the first albums. The swipe is a little shorter
        // than the one that crosses the whole library, so it can stop a few albums before the first.
        at(0.75).press(forDuration: 0.02, thenDragTo: at(0.08), withVelocity: XCUIGestureVelocity(3000), thenHoldForDuration: 0.2)
        let top = flowValue()
        XCTAssertLessThanOrEqual(flowPlace(top)?.index ?? 0, max(1, start.count / 20), top)
        shot("riffle-top")
    }
}

/// The sleeves of Smart and Random, folders, search, and playing from the Queue and the Mac's Now Playing.
final class SongsSleeveFlowTests: SongsFaceTestCase {
    /// Smart and Random fill the face with sleeves. A slow drag moves one album, the title goes to the part of the sleeve
    /// away from the finger, a fast swipe reaches the last album, and a tap on the front sleeve plays it.
    func testSleeveFlowRiffles() {
        launch("library", ["--albums=120", "--album-order=random"])
        let flow = sleeveFlow
        XCTAssertTrue(flow.appears(within: 4))
        XCTAssertFalse(app.staticTexts["Recents"].exists)
        XCTAssertFalse(app.buttons["folder.iPhone"].exists)
        XCTAssertGreaterThan(flow.frame.height, app.windows.firstMatch.frame.height * 0.9)
        let first = flowValue()
        guard let start = flowPlace(first) else { return XCTFail("no place in \(first)") }
        // The made-up albums, the library's own and two folders without tags.
        XCTAssertGreaterThan(start.count, 120)
        // Before any drag, the title sits on the left.
        waitForProbe("flow=column|caption=left")
        shot("sleeve-flow-rest")

        // A slow drag on the right half moves one album or two, and the title stays on the left.
        let right = point(0.78, 0.6)
        right.press(forDuration: 0.1, thenDragTo: right.withOffset(CGVector(dx: 0, dy: -110)), withVelocity: XCUIGestureVelocity(60),
                    thenHoldForDuration: 0.3)
        let slow = flowValue()
        guard let moved = flowPlace(slow)?.index else { return XCTFail("no place in \(slow)") }
        XCTAssertTrue((start.index + 1 ... start.index + 2).contains(moved), "a slow drag went from \(start.index) to \(moved)")
        waitForProbe("caption=left")

        // A drag on the left half puts the title on the right.
        let left = point(0.2, 0.6)
        left.press(forDuration: 0.1, thenDragTo: left.withOffset(CGVector(dx: 0, dy: -110)), withVelocity: XCUIGestureVelocity(60),
                   thenHoldForDuration: 0.3)
        waitForProbe("caption=right")
        _ = flowValue()
        shot("sleeve-flow-right")

        // One fast swipe over most of the screen reaches the last album.
        point(0.5, 0.85).press(forDuration: 0.02, thenDragTo: point(0.5, 0.15), withVelocity: XCUIGestureVelocity(3000), thenHoldForDuration: 0)
        let last = flowValue()
        XCTAssertEqual(flowPlace(last)?.index, start.count, last)
        shot("sleeve-flow-last")

        // A tap on the front sleeve plays its album.
        frontSleeve.tap()
        XCTAssertTrue(onPlayerFace())
        waitForProbe("context=album:")
    }

    /// A long press on the front sleeve opens the album's songs in a sheet, with Queue and More, and a song of it plays
    /// and closes the sheet.
    func testLongPressOnTheFrontSleeveOpensItsSongs() {
        launch("songs", ["--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        let album = flowValue().components(separatedBy: ", ").first ?? ""
        frontSleeve.press(forDuration: 0.8)
        let title = app.staticTexts["album-sheet-title"]
        XCTAssertTrue(title.appears(within: 3))
        XCTAssertEqual(title.label, album)
        XCTAssertTrue(app.buttons["album-queue"].exists)
        let more = app.buttons["album-more"]
        XCTAssertTrue(more.exists)
        shot("album-sheet")
        more.tap()
        XCTAssertTrue(app.buttons["Hide Album"].appears(within: 3))
        XCTAssertTrue(app.buttons["Delete Album"].exists)
        shot("album-sheet-more")
        // On a smaller phone the menu covers the title, so the tap that closes it lands near the top left corner.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.12)).tap()
        XCTAssertTrue(app.buttons["Hide Album"].disappears(within: 3))
        let song = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album.'")).firstMatch
        XCTAssertTrue(song.appears(within: 3))
        song.tap()
        XCTAssertTrue(onPlayerFace())
        waitForProbe("context=album:")
        backToSongs()
        XCTAssertFalse(title.exists)
        XCTAssertTrue(sleeveFlow.exists)
    }

    #if APPSTORE
    /// A link pasted in Random shows its song in the list, and closing the search bar brings the sleeves back.
    func testPastedLinkInRandomShowsTheLinkSection() {
        launch("songs", ["--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        paste("https://songs.example/music/Lighthouse%20Keeper.mp3")
        XCTAssertTrue(app.buttons["link-song"].appears(within: 6))
        XCTAssertFalse(sleeveFlow.exists)
        shot("link-random")
        app.buttons["search-close"].tap()
        XCTAssertTrue(sleeveFlow.appears(within: 3))
        XCTAssertTrue(controls.appears(within: 3))
    }
    #else
    /// A link pasted in Random shows what it holds in the list, Add Album included, and closing the search bar brings
    /// the sleeves back.
    func testPastedLinkInRandomShowsTheLinkSection() {
        launch("songs", ["--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        paste("https://music.youtube.com/playlist?list=OLAK5uy_mock")
        XCTAssertTrue(app.buttons["link-add-album"].appears(within: 6))
        XCTAssertTrue(app.buttons["link-play-all"].exists)
        XCTAssertFalse(sleeveFlow.exists)
        shot("link-random")
        app.buttons["search-close"].tap()
        XCTAssertTrue(sleeveFlow.appears(within: 3))
        XCTAssertTrue(controls.appears(within: 3))
    }
    #endif

    /// The notes turn sideways while the songs lie behind them. The sleeves then fit the screen, sideways and upright again.
    func testSleevesFitTheScreenAfterTheNotesTurnedSideways() {
        app = XCUIApplication.mock(["--scenario=playing", "--paused", "--notes=guitar", "--notes-view=tab", "--albums=40", "--album-order=random"])
        app.launch()
        let window = app.windows.firstMatch
        func turned(_ sideways: Bool) -> Bool {
            let done = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (window.frame.width > window.frame.height) == sideways }, object: nil)
            return XCTWaiter.wait(for: [done], timeout: 5) == .completed
        }
        func fits(_ when: String) {
            XCTAssertTrue(poll(3) { abs(self.sleeveFlow.frame.width - window.frame.width) < 1 && abs(self.sleeveFlow.frame.height - window.frame.height) < 1 },
                          "\(when): the flow is \(sleeveFlow.frame) in a window of \(window.frame)")
            shot("sleeves-\(when)")
        }
        let close = app.descendants(matching: .any)["notesClose"].firstMatch
        XCTAssertTrue(app.descendants(matching: .any)["notesPage"].firstMatch.appears(within: 8))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(turned(true))
        XCTAssertTrue(close.appears(within: 4))
        // By its place: XCUITest's own tap on the element misses it on a screen that turned.
        window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: close.frame.midX, dy: close.frame.midY)).tap()
        XCTAssertTrue(turned(false))
        let songs = app.descendants(matching: .any)["songsButton"].firstMatch
        XCTAssertTrue(songs.appears(within: 5))
        songs.tap()
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        // Still held sideways, the songs face turns the screen again.
        XCTAssertTrue(turned(true))
        waitForProbe("flow=row", timeout: 5)
        fits("sideways")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(turned(false))
        waitForProbe("flow=column", timeout: 5)
        fits("upright")
    }

    /// The songs face turns to landscape, where Smart and Random stand the sleeves in a row with the title under the
    /// front cover. The player stays upright, and a page turn to it stands the screen up again.
    func testRiffleTurnsToLandscapeAndThePlayerStaysUpright() {
        launch("library", ["--albums=40", "--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        XCUIDevice.shared.orientation = .landscapeLeft
        waitForProbe("flow=row|caption=below", timeout: 8)
        // The probe can change before the rotation's animation ends, while the window is still nearly square.
        let window = app.windows.firstMatch
        let wide = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in window.frame.width > window.frame.height }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [wide], timeout: 3), .completed, "\(window.frame.size)")
        _ = flowValue()
        shot("landscape-riffle")
        openControls()
        shot("landscape-controls")
        closeControls()
        let search = openSearch()
        XCTAssertTrue(app.keyboards.firstMatch.appears(within: 3))
        search.typeText("echoes")
        XCTAssertTrue(app.buttons["search.Échoes"].appears(within: 3))
        shot("landscape-search")
        app.buttons["search-close"].tap()
        XCTAssertTrue(sleeveFlow.appears(within: 3))
        openSettings()
        shot("landscape-settings")
        app.buttons["Close"].tap()
        XCTAssertTrue(controls.appears(within: 3))

        // A tap on the front cover plays its album, and the player comes up upright.
        point(0.48, 0.41).tap()
        XCTAssertTrue(onPlayerFace())
        let deadline = Date().addingTimeInterval(5)
        while window.frame.width > window.frame.height, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertLessThan(window.frame.width, window.frame.height, "the player stayed sideways")
        shot("landscape-player-upright")
        backToSongs()
        waitForProbe("flow=row", timeout: 8)
    }

    func testFolderLetterHeadings() {
        launch("library")
        reveal(app.buttons["folder.iPhone"]).tap()
        XCTAssertTrue(app.buttons["folder.Night Ferry"].appears(within: 5))
        app.collectionViews.firstMatch.swipeUp(velocity: .fast)
        XCTAssertTrue(app.staticTexts["Singles"].appears(within: 3) || app.staticTexts["B"].exists)
        shot("folder-letters")
    }

    func testMacFolder() {
        launch("library")
        reveal(app.buttons["folder.Music"]).tap()
        XCTAssertTrue(app.navigationBars["Music (Studio Mac)"].appears(within: 5))
        XCTAssertTrue(app.buttons["folder.Copper Sky"].exists)
        shot("folder-mac")
    }

    func testPlayFromSearch() {
        launch("songs")
        let search = openSearch()
        search.typeText("cedar")
        let row = app.buttons["search.Salt and Cedar"]
        XCTAssertTrue(row.appears(within: 3))
        shot("search")
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Salt and Cedar|context=search")
    }

    func testSearchIgnoresCaseAndAccents() {
        launch("library")
        let search = openSearch()
        search.typeText("ECHOES")
        XCTAssertTrue(app.buttons["search.Échoes"].appears(within: 3))
        search.typeText("zzz")
        XCTAssertTrue(app.staticTexts["No songs, albums or artists match"].appears(within: 3))
    }

    /// The results are in a section for each kind: artists, albums and then songs.
    func testSearchListsArtistsAlbumsAndSongs() {
        launch("library")
        let search = openSearch()
        search.typeText("mira")
        let titles = ["Artists", "Albums", "Songs"].map { app.staticTexts["search-section.\($0)"] }
        XCTAssertTrue(titles[1].appears(within: 3))
        shot("search-sections")
        let shown = titles.filter(\.exists).map(\.frame.minY)
        XCTAssertEqual(shown.count, 3)
        XCTAssertEqual(shown, shown.sorted(), "artists, albums and then songs")
    }

    /// The empty search has searches by sound, and the songs that they find say what fits.
    func testSearchBySound() {
        launch("library", ["--mock-presets"])
        openSearch()
        let example = app.buttons["search-example.Piano"]
        XCTAssertTrue(example.appears(within: 5))
        shot("search-examples")
        example.tap()
        let found = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search.' AND label CONTAINS 'Piano '")).firstMatch
        XCTAssertTrue(found.appears(within: 3), "a song with a piano says how much of it")
        shot("search-sound")
        app.buttons["search-clear"].tap()
        XCTAssertTrue(example.appears(within: 3))
        app.textFields["search"].typeText("under 100 bpm")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search.' AND label CONTAINS ' BPM'")).firstMatch.appears(within: 3))
        shot("search-tempo")
    }

    func testPlayFromQueue() {
        launch("library")
        reveal(app.buttons["queue.Wireless"]).tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Wireless|context=queue")
    }

    func testMacNowPlayingStreams() {
        launch("library")
        let row = app.buttons["nowplaying.Midnight Radio"]
        XCTAssertTrue(row.appears(within: 8))
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Midnight Radio|context=single")
    }
}

// MARK: The back of the front cover

/// Turning the riffle's front cover over to its songs and back.
final class SongsCoverBackTests: SongsFaceTestCase {
    private var coverBackTitle: XCUIElement { app.staticTexts["cover-back-title"] }
    private var albumSongs: XCUIElementQuery { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album.'")) }

    /// A drag from one point of the screen to another, as a finger that moves at a steady speed and lifts at once.
    private func swipe(from: XCUICoordinate, to: XCUICoordinate, velocity: XCUIGestureVelocity = .fast) {
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: velocity, thenHoldForDuration: 0)
    }

    /// A swipe across the front cover in portrait turns it over to its songs: the album's title, the artist with Queue
    /// and More, and its songs, of which one plays with the album. The cover stays turned while the record shows, and a
    /// swipe across the back's heading turns it back.
    func testSwipeOnTheFrontCoverShowsItsSongs() {
        launch("library", ["--albums=40", "--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        let album = flowValue().components(separatedBy: ", ").first ?? ""
        waitForProbe("cover=front")
        swipe(from: point(0.25, 0.45), to: point(0.85, 0.45))
        waitForProbe("cover=back")
        XCTAssertTrue(coverBackTitle.appears(within: 3))
        XCTAssertEqual(coverBackTitle.label, album)
        XCTAssertTrue(app.buttons["album-queue"].exists)
        XCTAssertTrue(app.buttons["album-more"].exists)
        let song = albumSongs.firstMatch
        XCTAssertTrue(song.appears(within: 3))
        XCTAssertTrue(song.isHittable)
        // The title and artist that float over the front hide while the back has them.
        shot("cover-back")

        // A drag up and down on the back doesn't riffle.
        let before = flowValue()
        point(0.5, 0.6).press(forDuration: 0.05, thenDragTo: point(0.5, 0.5), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertEqual(flowValue(), before)
        waitForProbe("cover=back")

        // A swipe across the heading turns it back, and another swipe across the front turns it over the other way.
        let heading = coverBackTitle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        swipe(from: heading, to: heading.withOffset(CGVector(dx: 220, dy: 0)))
        waitForProbe("cover=front")
        XCTAssertTrue(coverBackTitle.disappears(within: 3))
        swipe(from: point(0.8, 0.45), to: point(0.2, 0.45))
        waitForProbe("cover=back")

        // A song plays with its album, and the cover is still turned when the songs face comes back.
        let title = albumSongs.firstMatch.identifier.replacingOccurrences(of: "album.", with: "")
        albumSongs.firstMatch.tap()
        XCTAssertTrue(onPlayerFace())
        waitForProbe("song=\(title)|context=album:")
        backToSongs()
        waitForProbe("cover=back")
        XCTAssertTrue(coverBackTitle.appears(within: 3))
    }

    /// Shuffle on the back of the front cover plays the album in a new smart shuffle and lists its songs in that order,
    /// on the songs face. Another tap shuffles again from the song that plays, which plays on at the top of the list.
    func testShuffleOnTheCoverBackPlaysAndListsTheNewOrder() {
        launch("library", ["--albums=40", "--album-order=random", "--cover-flipped"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        waitForProbe("cover=back")
        let shuffle = app.buttons["shuffle"]
        XCTAssertTrue(shuffle.appears(within: 3))
        shuffle.tap()
        waitForProbe("context=album:")
        waitForProbe("shuffled=true")
        waitForProbe("cover=back")
        XCTAssertTrue(songsFaceUp, "Shuffle in the heading stays on the songs face")
        let playing = probe.components(separatedBy: "|").first?.replacingOccurrences(of: "song=", with: "") ?? ""
        XCTAssertFalse(playing.isEmpty)
        shuffle.tap()
        sleep(1)
        waitForProbe("song=\(playing)|")
        XCTAssertEqual(albumSongs.firstMatch.identifier, "album.\(playing)", "the song that plays leads the new order")
        shot("cover-back-shuffled")
    }

    /// Under a short list, a swipe across the empty part of the back turns the cover back, as one across its heading
    /// does.
    func testSwipeUnderAShortListTurnsTheCoverBack() {
        launch("library", ["--albums=40", "--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        waitForProbe("cover=front")
        swipe(from: point(0.25, 0.45), to: point(0.85, 0.45))
        waitForProbe("cover=back")
        XCTAssertTrue(albumSongs.firstMatch.appears(within: 3))
        let last = albumSongs.element(boundBy: albumSongs.count - 1)
        let back = app.descendants(matching: .any)["cover-back"].frame
        XCTAssertGreaterThan(back.maxY - last.frame.maxY, 40, "no empty part under the songs")
        let y = (last.frame.maxY + back.maxY) / 2
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: back.minX + back.width * 0.2, dy: y))
        swipe(from: start, to: start.withOffset(CGVector(dx: back.width * 0.6, dy: 0)))
        waitForProbe("cover=front")
        XCTAssertTrue(coverBackTitle.disappears(within: 3))
    }

    /// While the front cover shows its back, a riffle from the stacks brings another album to the front, which shows its
    /// cover. A tap on a stacked sleeve does the same.
    func testRiffleFromTheStackWhileTurnedShowsTheNewFront() {
        launch("library", ["--albums=40", "--album-order=random", "--sleeve-flow-at=6", "--cover-flipped"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        waitForProbe("cover=back")
        let first = flowValue()
        guard let start = flowPlace(first)?.index else { return XCTFail("no place in \(first)") }
        let below = point(0.5, 0.86)
        below.press(forDuration: 0.1, thenDragTo: below.withOffset(CGVector(dx: 0, dy: -90)), withVelocity: XCUIGestureVelocity(60),
                    thenHoldForDuration: 0.3)
        let moved = flowValue()
        XCTAssertNotEqual(flowPlace(moved)?.index, start, "the drag on the stack didn't riffle")
        waitForProbe("cover=front")
        XCTAssertFalse(coverBackTitle.exists)
        shot("cover-riffled-front")

        // Turned again, a tap on the stack above brings the album before it to the front, with its cover.
        swipe(from: point(0.25, 0.45), to: point(0.85, 0.45))
        waitForProbe("cover=back")
        let now = flowPlace(flowValue())?.index ?? 0
        point(0.5, 0.2).tap()
        let tapped = flowValue()
        XCTAssertLessThan(flowPlace(tapped)?.index ?? now, now, tapped)
        waitForProbe("cover=front")
    }

    /// In landscape the riffle takes drags from side to side, so a swipe up the front cover turns it over, and a swipe
    /// down its back's heading turns it back.
    func testLandscapeTurnsTheCoverWithASwipeUp() {
        launch("library", ["--albums=40", "--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        XCUIDevice.shared.orientation = .landscapeLeft
        waitForProbe("flow=row|caption=below", timeout: 8)
        let before = flowValue()
        swipe(from: point(0.48, 0.62), to: point(0.48, 0.12))
        waitForProbe("cover=back")
        XCTAssertEqual(flowValue(), before, "the swipe up riffled")
        XCTAssertTrue(coverBackTitle.appears(within: 3))
        XCTAssertTrue(albumSongs.firstMatch.appears(within: 3))
        shot("landscape-cover-back")
        let heading = coverBackTitle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        swipe(from: heading, to: heading.withOffset(CGVector(dx: 0, dy: 200)))
        waitForProbe("cover=front")
    }

    /// The front cover reaches both edges of the screen in portrait, and a swipe from the very edge still turns the page
    /// to the record rather than the cover.
    func testEdgeSwipeOverTheCoverTurnsThePage() {
        launch("library", ["--albums=40", "--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        for start in [0.003, 0.997] {
            swipe(from: point(start, 0.45), to: point(start < 0.5 ? 0.6 : 0.4, 0.45))
            XCTAssertTrue(onPlayerFace())
            backToSongs()
            waitForProbe("cover=front")
        }
    }

    /// On Now Playing, a swipe that starts at either side or a little in from it, at the height of the title or of the
    /// record, turns the page back to the albums and keeps the song.
    func testEdgeSwipeOverTheTitleTurnsThePageWithoutSkipping() {
        launch("library", ["--albums=40", "--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        let song = probe.components(separatedBy: "|").first ?? ""
        XCTAssertTrue(song.hasPrefix("song=") && song.count > 5, probe)
        let screen = app.windows.firstMatch.frame
        let starts: [(CGFloat, CGFloat)] = [(screen.width - 20, 0.3), (20, 0.7), (screen.width - 1, 0.3), (1, 0.7)]
        for target in ["title", "record"] {
            for (start, end) in starts {
                swipe(from: point(0.997, 0.45), to: point(0.4, 0.45))
                XCTAssertTrue(onPlayerFace())
                let element = app.descendants(matching: .any)[target]
                XCTAssertTrue(element.appears(within: 3))
                let y = element.frame.midY / screen.height
                let from = point(0, y).withOffset(CGVector(dx: start, dy: 0))
                from.press(forDuration: 0.02, thenDragTo: point(end, y), withVelocity: .fast, thenHoldForDuration: 0)
                XCTAssertTrue(poll(4) { self.songsFaceUp }, "the swipe on the \(target) from \(start) points didn't turn the page")
                XCTAssertTrue(probe.hasPrefix(song + "|"), "the swipe on the \(target) from \(start) points changed the song: \(probe)")
            }
        }
    }
}

// MARK: Swipes and the Queue

/// Swipes on rows, the Queue, and what a swipe's buttons say when they fail.
final class SongsQueueTests: SongsFaceTestCase {

    func testSwipeRightQueues() {
        launch("songs")
        XCTAssertFalse(app.staticTexts["queue-heading"].exists)
        openAlbum("Low Tide")
        swipeAndTap(reveal(app.buttons["album.Salt and Cedar"]), right: true, action: "Queue")
        waitForProbe("queue=Salt and Cedar")
        app.collectionViews.firstMatch.swipeDown(velocity: .fast)
        XCTAssertTrue(reveal(app.staticTexts["queue-heading"], up: false).exists)
        shot("queue")
    }

    func testQueueRemoveBySwipe() {
        launch("library")
        swipeAndTap(reveal(app.buttons["queue.Wireless"]), right: false, action: "Remove")
        waitForProbe("queue=Northbound,Glass Orchard|")
    }

    func testQueueSelectRemovesThePickedSongs() {
        launch("library")
        reveal(app.buttons["queue-select"]).tap()
        app.buttons["queue.Northbound"].tap()
        app.buttons["queue.Glass Orchard"].tap()
        // A tap on a row while Select is on picks it instead of playing it.
        waitForProbe("queue=Northbound,Wireless,Glass Orchard|")
        XCTAssertFalse(probe.contains("song=Northbound"))
        app.buttons["queue-remove"].tap()
        waitForProbe("queue=Wireless|")
        XCTAssertTrue(app.buttons["queue-select"].appears(within: 3))
        app.buttons["Undo"].tap()
        waitForProbe("queue=Northbound,Wireless,Glass Orchard|")
    }

    func testQueueSelectDoneLeavesTheQueue() {
        launch("library")
        reveal(app.buttons["queue-select"]).tap()
        XCTAssertFalse(app.buttons["queue-remove"].isEnabled)
        app.buttons["queue-done"].tap()
        XCTAssertTrue(app.buttons["queue-clear"].appears(within: 3))
        app.buttons["queue.Wireless"].tap()
        XCTAssertTrue(onPlayerFace())
        waitForProbe("song=Wireless")
    }

    func testQueueClearWithUndo() {
        launch("library")
        reveal(app.buttons["queue-clear"]).tap()
        waitForProbe("queue=|")
        XCTAssertFalse(app.staticTexts["queue-heading"].exists)
        app.buttons["Undo"].tap()
        waitForProbe("queue=Northbound,Wireless,Glass Orchard|")
    }

    func testSwipeFromTheEdgesTurnsToTheRecord() {
        launch("songs")
        for start in [0.003, 0.997] {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.5))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: start < 0.5 ? 0.6 : 0.4, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
            XCTAssertTrue(onPlayerFace())
            backToSongs()
        }
    }

    func testQueueReorderByDrag() {
        launch("library")
        let first = reveal(app.buttons["queue.Northbound"])
        let last = app.buttons["queue.Glass Orchard"]
        // The list lifts the row a while after the long press starts, later still on a busy Mac, and the part of the
        // drag before the lift doesn't move the row. So the press is long, and the drop is near the bottom of the
        // last row, well past its middle.
        let center = CGVector(dx: 0.5, dy: 0.5)
        first.coordinate(withNormalizedOffset: center).press(forDuration: 1.5,
            thenDragTo: last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)),
            withVelocity: .slow, thenHoldForDuration: 0.4)
        waitForProbe("queue=Wireless,Glass Orchard,Northbound|")
    }

    /// An album whose songs each name their own artist stays one album under its album artist, and its rows show each
    /// song's artist.
    func testAnAlbumOfSeveralArtistsStaysTogether() {
        launch("songs", ["--compilation"])
        openAlbum("Field Notes")
        let copper = reveal(app.buttons["album.Copper Sky"])
        XCTAssertTrue(app.buttons["album.Small Hours"].exists)
        XCTAssertTrue(app.buttons["album.Wireless"].exists)
        shot("album-several-artists")
        XCTAssertTrue(copper.label.contains("June Harlow") || app.staticTexts["June Harlow"].exists, copper.label)
    }

    func testSwipeLeftKeepsMacSong() {
        launch("songs")
        openAlbum("Field Notes")
        swipeAndTap(reveal(app.buttons["album.Copper Sky"]), right: false, action: "Keep on iPhone")
        XCTAssertTrue(app.images["Kept on iPhone"].appears(within: 4))
        shot("kept")
    }

    func testKeepOfAGoneSongSaysNotOnTheMac() {
        launch("songs", ["--fail=gone"])
        openAlbum("Field Notes")
        let row = reveal(app.buttons["album.Copper Sky"])
        swipeAndTap(row, right: false, action: "Keep on iPhone")
        XCTAssertTrue(waitForLabel(row, "Not on the Mac"), row.label)
        XCTAssertFalse(app.buttons["row-retry"].exists)
        shot("keep-gone")
        app.buttons["row-dismiss"].tap()
        XCTAssertTrue(app.buttons["album.Copper Sky"].disappears(within: 3))
    }

    func testKeepWithAChangedKeySaysPairAgain() {
        launch("songs", ["--fail=refused"])
        openAlbum("Field Notes")
        let row = reveal(app.buttons["album.Copper Sky"])
        swipeAndTap(row, right: false, action: "Keep on iPhone")
        XCTAssertTrue(waitForLabel(row, "Pair again"), row.label)
        // The glass button and the gear get a red dot, and Settings has the reminder with Scan.
        XCTAssertTrue(app.descendants(matching: .any)["controls-badge"].appears(within: 3))
        XCTAssertEqual(controls.value as? String, "Pair again")
        openControls()
        XCTAssertTrue(app.descendants(matching: .any)["settings-badge"].appears(within: 3))
        XCTAssertEqual(app.buttons["Settings"].value as? String, "Pair again")
        shot("pair-again")
        openSettings()
        let scan = app.buttons["mac-scan"]
        XCTAssertTrue(scan.appears(within: 3))
        shot("pair-again-settings")
        scan.tap()
        XCTAssertTrue(app.navigationBars["Pair a Mac"].appears(within: 4))
    }

    func testPlayThatDoesNotStartSaysSo() {
        launch("songs", ["--fail=play"])
        openAlbum("Field Notes")
        reveal(app.buttons["album.Copper Sky"]).tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        let row = reveal(app.buttons["album.Copper Sky"])
        XCTAssertTrue(waitForLabel(row, "Didn't start"), row.label)
        XCTAssertTrue(app.buttons["row-retry"].exists)
        shot("play-failed")
        app.buttons["row-dismiss"].tap()
        XCTAssertTrue(app.buttons["row-retry"].disappears(within: 1))
    }
}

// MARK: Hide and delete

/// Hide and Delete on rows, albums and the Mac's folders, and what a tap or a long press on a sleeve does.
final class SongsHideTests: SongsFaceTestCase {

    func testSwipeLeftHidesWithUndo() {
        launch("songs")
        openAlbum("Low Tide")
        reveal(app.buttons["album.Glass Orchard"]).swipeLeft()
        let hide = app.buttons["Hide"]
        XCTAssertTrue(hide.appears(within: 2))
        shot("swipe-actions")
        hide.tap()
        XCTAssertTrue(app.staticTexts["Hidden"].appears(within: 3))
        waitForProbe("hidden=1")
        XCTAssertFalse(app.buttons["album.Glass Orchard"].exists)
        shot("hidden-pill")
        app.buttons["Undo"].tap()
        waitForProbe("hidden=0")
        XCTAssertTrue(app.buttons["album.Glass Orchard"].appears(within: 3))
        waitForProbe("local=6")
    }

    /// An album hidden from its heading's More menu leaves the grid and is listed in Settings > Hidden, and Show brings it
    /// back.
    func testHiddenListInSettings() {
        launch("songs")
        openAlbum("Quiet Engines")
        reveal(app.buttons["album-more"]).tap()
        XCTAssertTrue(app.buttons["Hide Album"].appears(within: 2))
        shot("album-more-menu")
        app.buttons["Hide Album"].tap()
        waitForProbe("hidden=1")
        XCTAssertTrue(app.buttons["album-tile.Quiet Engines"].disappears(within: 3), "the hidden album still shows")
        XCTAssertFalse(app.staticTexts["bottom-shelf-heading"].exists)
        openSettings()
        let show = app.buttons["hidden-show.Quiet Engines"]
        var n = 0
        while !(show.exists && show.isHittable), n < 8 {
            app.collectionViews.firstMatch.swipeUp(velocity: .slow)
            n += 1
        }
        XCTAssertTrue(show.exists)
        XCTAssertTrue(app.staticTexts["Album · Mira Os"].exists)
        shot("settings-hidden")
        show.tap()
        waitForProbe("hidden=0")
        XCTAssertTrue(show.disappears(within: 1))
        app.buttons["Close"].tap()
        XCTAssertTrue(reveal(app.buttons["album-tile.Quiet Engines"]).exists)
    }

    func testDeleteAsksFirst() {
        launch("songs")
        openAlbum("Low Tide")
        swipeAndTap(reveal(app.buttons["album.Glass Orchard"]), right: false, action: "Delete")
        let delete = app.buttons["Delete Song"].firstMatch
        XCTAssertTrue(delete.appears(within: 3))
        XCTAssertTrue(app.staticTexts["Delete “Glass Orchard”?"].exists)
        XCTAssertTrue(app.staticTexts["1 song on iPhone."].exists)
        shot("delete-song-dialog")
        // The dialog is a popover here, with no Cancel button: a tap outside it cancels.
        if app.buttons["Cancel"].exists { app.buttons["Cancel"].firstMatch.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.25)).tap() }
        XCTAssertTrue(delete.disappears(within: 3))
        waitForProbe("local=6")
        XCTAssertTrue(app.buttons["album.Glass Orchard"].exists)
        swipeAndTap(reveal(app.buttons["album.Glass Orchard"]), right: false, action: "Delete")
        XCTAssertTrue(delete.appears(within: 3))
        delete.tap()
        XCTAssertTrue(app.staticTexts["1 song deleted"].appears(within: 3))
        waitForProbe("local=5")
        XCTAssertFalse(app.buttons["album.Glass Orchard"].exists)
    }

    /// Delete on an album whose songs are in another album too says that the other album keeps its copies, and it does.
    func testDeleteSaysWhereCopiesStay() {
        launch("songs", ["--kept-copies"])
        waitForProbe("local=9")
        openAlbum("Low Tide")
        reveal(app.buttons["album-more"]).tap()
        app.buttons["Delete Album"].tap()
        let delete = app.buttons["Delete 4 Songs"].firstMatch
        XCTAssertTrue(delete.appears(within: 3))
        let words = "4 songs on iPhone.\n\nCopies of 3 songs stay in “Harbour Mix”. “Glass Orchard” has no other copy."
        XCTAssertTrue(app.staticTexts[words].exists)
        shot("delete-kept-copies")
        delete.tap()
        XCTAssertTrue(app.staticTexts["4 songs deleted"].appears(within: 4))
        waitForProbe("local=5")
        XCTAssertFalse(app.buttons["album-tile.Low Tide"].exists)
        XCTAssertTrue(reveal(app.buttons["album-tile.Harbour Mix"]).exists)
    }

    /// With a Synced folder, the Mac's copies of the iPhone songs are a single iPhone row in Folders, and deleting an
    /// album deletes them on the Mac too.
    func testSyncedFolderIsOneRowAndDeletesOnBoth() {
        launch("songs", ["--synced-folder"])
        waitForProbe("macsongs=9|")
        XCTAssertTrue(reveal(app.buttons["folder.iPhone"]).exists)
        XCTAssertTrue(app.buttons["folder.Music"].exists)
        XCTAssertFalse(app.buttons["folder.Music 2"].exists)
        shot("folders-synced")
        reveal(app.buttons["folder.iPhone"], up: false)
        openAlbum("Low Tide")
        reveal(app.buttons["album-more"]).tap()
        app.buttons["Delete Album"].tap()
        let delete = app.buttons["Delete 4 Songs"].firstMatch
        XCTAssertTrue(delete.appears(within: 3))
        XCTAssertTrue(app.staticTexts["4 songs on iPhone and Studio Mac. Studio Mac moves its copies to the Trash."].exists)
        shot("delete-album-dialog")
        delete.tap()
        XCTAssertTrue(app.staticTexts["4 songs deleted"].appears(within: 4))
        waitForProbe("local=2|macsongs=5|")
        XCTAssertFalse(app.buttons["album-tile.Low Tide"].exists)
    }

    func testDeleteWhileTheMacIsAwaySaysNotReachable() {
        launch("songs", ["--mac-offline"])
        openAlbum("Field Notes")
        let row = reveal(app.buttons["album.Copper Sky"])
        swipeAndTap(row, right: false, action: "Delete")
        let delete = app.buttons["Delete Song"].firstMatch
        XCTAssertTrue(delete.appears(within: 3))
        XCTAssertTrue(app.staticTexts["1 song on Studio Mac. Studio Mac moves it to the Trash."].exists)
        delete.tap()
        XCTAssertTrue(waitForLabel(row, "Not reachable"), row.label)
        XCTAssertTrue(app.buttons["row-retry"].exists)
        waitForProbe("macsongs=3|")
        shot("delete-not-reachable")
    }

    func testDeleteAlbumThatTheMacRefusesShowsOnTheHeading() {
        launch("songs", ["--fail=trash"])
        openAlbum("Field Notes")
        reveal(app.buttons["album-more"]).tap()
        app.buttons["Delete Album"].tap()
        let delete = app.buttons["Delete 3 Songs"].firstMatch
        XCTAssertTrue(delete.appears(within: 3))
        delete.tap()
        let pill = app.descendants(matching: .any)["control-failure"]
        XCTAssertTrue(pill.appears(within: 4))
        XCTAssertTrue(pill.label.contains("Delete failed"), pill.label)
        XCTAssertTrue(app.buttons["control-retry"].exists)
        shot("delete-failed-heading")
        app.buttons["control-dismiss"].tap()
        XCTAssertTrue(app.buttons["album-more"].appears(within: 2))
        waitForProbe("macsongs=3|")
    }

    func testRemoveMacFolderAsksFirst() {
        launch("songs")
        let row = reveal(app.buttons["folder.Music"])
        swipeAndTap(row, right: false, action: "Remove")
        let remove = app.buttons["Remove Folder"].firstMatch
        XCTAssertTrue(remove.appears(within: 3))
        XCTAssertTrue(app.staticTexts["Remove “Music”?"].exists)
        XCTAssertTrue(app.staticTexts["Studio Mac stops sharing this folder. Its 3 songs stay on Studio Mac."].exists)
        shot("remove-folder-dialog")
        remove.tap()
        XCTAssertTrue(app.staticTexts["Folder removed"].appears(within: 4))
        waitForProbe("macsongs=0|")
        XCTAssertFalse(app.buttons["folder.Music"].exists)
        XCTAssertTrue(app.buttons["folder.iPhone"].exists)
    }

    func testHideMacFolder() {
        launch("songs")
        swipeAndTap(reveal(app.buttons["folder.Music"]), right: false, action: "Hide")
        waitForProbe("hidden=1")
        XCTAssertTrue(app.buttons["folder.Music"].disappears(within: 1))
        XCTAssertFalse(app.buttons["album-tile.Field Notes"].exists)
        app.buttons["Undo"].tap()
        waitForProbe("hidden=0")
        XCTAssertTrue(reveal(app.buttons["folder.Music"]).exists)
    }

    func testQueueButtonQueuesTheOpenAlbum() {
        launch("songs")
        openAlbum("Quiet Engines")
        reveal(app.buttons["album-queue"]).tap()
        XCTAssertTrue(app.staticTexts["Album queued"].appears(within: 3))
        waitForProbe("queue=Harbour Lights,Night Ferry|")
        shot("album-queued")
    }

    func testTapOnSleevePlaysTheAlbum() {
        launch("songs")
        waitForProbe("song=Paper Lanterns")
        reveal(app.buttons["album-tile.Quiet Engines"]).tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Harbour Lights|context=album:")
        XCTAssertFalse(app.buttons["album.Harbour Lights"].exists, "the tap opened the album too")
    }

    func testTapOnThePlayingAlbumOnlyTurnsBack() {
        launch("songs")
        waitForProbe("song=Paper Lanterns")
        reveal(app.buttons["album-tile.Low Tide"]).tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Paper Lanterns")
    }

    func testOpenAlbumScrollsItsSongsOnScreen() {
        // Without its animation, the scroll to the opened album stops short of the sleeve's row, which never happens
        // with animations on, so this test keeps them.
        launch("library", ["--albums=40", "--animations"])
        // An album open near the top closes when one further down opens, and the list must not leave the new
        // album's first songs above the top.
        openAlbum("Low Tide")
        XCTAssertTrue(app.buttons["album.Paper Lanterns"].appears(within: 3))
        let tile = openAlbum("Satellites", tries: 20)
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'album.'")).firstMatch
        XCTAssertTrue(first.appears(within: 3))
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        let list = app.collectionViews.firstMatch.frame
        XCTAssertTrue(first.isHittable, "the album's first song is on screen")
        XCTAssertGreaterThanOrEqual(tile.frame.minY, list.minY - 1, "the sleeve's row starts on screen")
        XCTAssertLessThan(first.frame.maxY, list.maxY)
        shot("album-scrolled")
    }
}

// MARK: The sleeves

/// The rows of sleeves, the page turns back to the record, and the Macs in Settings.
final class SongsPageTests: SongsFaceTestCase {
    func testSaveChangesUnderASessionAlbum() {
        launch("library", ["--session-albums", "--studio=session-saved"])
        openAlbum("Monday session")
        _ = app.descendants(matching: .any)["session-album-line"].appears(within: 6)
        shot("session-album-opened")
        XCTAssertTrue(app.descendants(matching: .any)["session-album-line"].exists, "the album opens with its session line")
        let save = app.buttons["session-album-save"]
        XCTAssertTrue(save.appears(within: 6), "the recording has changes since its last Save")
        XCTAssertEqual(save.label, "Save changes")
        XCTAssertTrue(app.buttons["session-album-edit"].exists)
        shot("session-album-save-changes")
        save.tap()
        XCTAssertTrue(poll(8) { !save.exists }, "the button goes once the recording and the album are written again")
    }

    func testSleevesFillARowAndOpenUnderIt() {
        launch("songs")
        let low = reveal(app.buttons["album-tile.Low Tide"]), quiet = app.buttons["album-tile.Quiet Engines"],
            field = app.buttons["album-tile.Field Notes"]
        // Three albums share one row.
        XCTAssertEqual(low.frame.minY, quiet.frame.minY, accuracy: 1)
        XCTAssertEqual(low.frame.minY, field.frame.minY, accuracy: 1)
        XCTAssertEqual(field.value as? String, "The Wending")
        quiet.press(forDuration: 0.7)
        let song = app.buttons["album.Harbour Lights"]
        XCTAssertTrue(song.appears(within: 3))
        XCTAssertGreaterThan(song.frame.minY, quiet.frame.maxY, "the songs open under the row of sleeves")
        XCTAssertTrue(quiet.isSelected)
        shot("sleeve-open")
        quiet.press(forDuration: 0.7)
        XCTAssertTrue(song.disappears(within: 1.5), "a second long press closes the album")
    }

    func testLargeLibraryIsSplitUnderLetters() {
        launch("library", ["--albums=40"])
        let tile = reveal(app.buttons["album-tile.Satellites"], tries: 20)
        XCTAssertEqual(tile.value as? String, "Ivory Tide")
        // The letter shows as a heading and in the index on the right edge.
        XCTAssertGreaterThanOrEqual(app.staticTexts.matching(NSPredicate(format: "label == 'I'")).count, 1)
        shot("sleeves-letters")
        // Folders of songs without tags come last, with their song counts under them.
        let folder = reveal(app.buttons["album-tile.Voice memos"], tries: 30)
        XCTAssertEqual(folder.value as? String, "4 songs")
        XCTAssertTrue(app.staticTexts["Untagged"].exists)
        // An album opens under its row in the middle of a letter too.
        folder.press(forDuration: 0.7)
        XCTAssertTrue(reveal(app.buttons["album.Take 1"]).exists)
    }

    // MARK: Turning the page

    func testPullDownPastTheTopTurnsBack() {
        launch("songs")
        waitForProbe("song=Paper Lanterns")
        let list = app.collectionViews.firstMatch
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 420)), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Paper Lanterns|context=album:")
    }

    func testMiniPlayerTurnsBackToTheRecord() {
        launch("songs")
        waitForProbe("song=Paper Lanterns")
        let mini = app.buttons["miniPlayer"]
        XCTAssertTrue(mini.appears(within: 4))
        XCTAssertEqual(mini.label, "Now Playing")
        XCTAssertEqual(mini.value as? String, "Paper Lanterns")
        shot("mini-player")
        mini.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()

        // The record floats over a folder's songs too.
        reveal(app.buttons["folder.iPhone"]).tap()
        XCTAssertTrue(app.buttons["folder.Night Ferry"].appears(within: 5))
        XCTAssertTrue(mini.appears(within: 2))
        mini.tap()
        XCTAssertTrue(onPlayerFace())
        waitForProbe("song=Paper Lanterns|context=album:")
    }

    func testNoMiniPlayerWithNothingLoaded() {
        launch("empty")
        XCTAssertTrue(app.buttons["empty-choose-folder"].appears(within: 4))
        XCTAssertFalse(app.buttons["miniPlayer"].exists)
    }

    /// With no song loaded, the swipes from the edges and the pull past the top leave the songs up: the record would
    /// be empty.
    func testNothingLoadedKeepsTheSongsUp() {
        launch("idle")
        XCTAssertTrue(controls.isHittable)
        // The swipes can open the buttons of the row under them, which take the glass button away, so the check is on
        // the player face's Songs button instead.
        let back = app.buttons["Songs"]
        func turned() -> Bool {
            back.exists && !back.frame.isEmpty && app.windows.firstMatch.frame.intersects(back.frame) && back.isHittable
        }
        for start in [0.003, 0.997] {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.5))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: start < 0.5 ? 0.6 : 0.4, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            XCTAssertFalse(turned(), "a swipe from the edge at \(start) turned to the record")
        }
        let list = app.collectionViews.firstMatch
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 420)), withVelocity: .slow, thenHoldForDuration: 0.3)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        XCTAssertFalse(turned(), "the pull past the top turned to the record")
        XCTAssertTrue(controls.appears(within: 3))
    }

    // MARK: The Mac, in Settings

    func testSettingsSwitchesMac() {
        launch("library")
        openSettings()
        app.buttons["settings-mac.Laptop"].tap()
        XCTAssertFalse(app.segmentedControls["output-picker"].exists)
        shot("settings-macs")
        app.buttons["Close"].tap()
        waitForProbe("output=iPhone|mac=Laptop")
        XCTAssertFalse(app.buttons["folder.Music"].exists)
        openSettings()
        app.buttons["settings-mac.Studio Mac"].tap()
        app.buttons["Close"].tap()
        waitForProbe("output=iPhone|mac=Studio Mac")
    }

    /// The Mac that the folder syncs with is picked apart from the Mac that is browsed: a tap on another Mac in Macs
    /// leaves the sync where it was. Another Mac in the Synced folder row asks which side's files to keep, Cancel keeps
    /// the Mac that syncs, a choice moves the sync, and None stops it without asking.
    func testSyncMacIsPickedApartFromTheBrowsedMac() {
        launch("library", ["--synced-folder"])
        openSettings()
        app.buttons["settings-mac.Laptop"].tap()
        app.buttons["Close"].tap()
        waitForProbe("mac=Laptop|syncmac=Studio Mac")
        openSettings()
        let picker = app.buttons["sync-mac"]
        if !picker.isHittable { app.swipeUp() }
        XCTAssertTrue(picker.appears(within: 3))
        shot("settings-sync-row")
        picker.tap()
        XCTAssertTrue(app.buttons["Laptop"].firstMatch.appears(within: 3))
        shot("settings-sync-mac-menu")
        app.buttons["Laptop"].firstMatch.tap()
        XCTAssertTrue(app.buttons["replace-iphone"].appears(within: 3))
        XCTAssertTrue(app.buttons["replace-mac"].exists && app.buttons["backup-replace-iphone"].exists && app.buttons["backup-replace-mac"].exists)
        shot("settings-sync-mac-dialog")
        app.buttons["replace-cancel"].tap()
        app.buttons["Close"].tap()
        waitForProbe("mac=Laptop|syncmac=Studio Mac")
        openSettings()
        if !app.buttons["sync-mac"].isHittable { app.swipeUp() }
        app.buttons["sync-mac"].tap()
        app.buttons["Laptop"].firstMatch.tap()
        XCTAssertTrue(app.buttons["replace-iphone"].appears(within: 3))
        app.buttons["replace-iphone"].tap()
        app.buttons["Close"].tap()
        waitForProbe("mac=Laptop|syncmac=Laptop")
        openSettings()
        if !app.buttons["sync-mac"].isHittable { app.swipeUp() }
        app.buttons["sync-mac"].tap()
        app.buttons["None"].firstMatch.tap()
        XCTAssertFalse(app.buttons["replace-iphone"].waitForExistence(timeout: 1))
        app.buttons["Close"].tap()
        waitForProbe("mac=Laptop|syncmac=|")
    }

    /// Delete on the Library on this iPhone row asks first, then deletes the songs, stops the sync and shows Deleted with
    /// the free storage. The recording stays, so the alert says so.
    func testLibraryDeleteStopsTheSyncAndDeletesTheSongs() {
        launch("library", ["--synced-folder", "--seed-library"])
        openSettings()
        let delete = app.buttons["library-delete"]
        // The row shows once the folder is measured, at the bottom of the card. On a small screen the list makes it only
        // when it is scrolled there, in steps that don't pass it.
        for _ in 0 ..< 6 where !delete.waitForExistence(timeout: 3) || !delete.isHittable {
            let middle = app.collectionViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -160)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(delete.appears(within: 3))
        shot("settings-library-row")
        delete.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.appears(within: 3))
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Recordings stay on this'")).firstMatch.exists)
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS 'The sync with “Studio Mac” stops.'")).firstMatch.exists)
        shot("settings-library-alert")
        alert.buttons.matching(NSPredicate(format: "label MATCHES 'Delete [0-9 ]+ Songs'")).firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["library-deleted"].appears(within: 10))
        XCTAssertFalse(app.buttons["library-delete"].exists)
        shot("settings-library-deleted")
        app.buttons["Close"].tap()
        waitForProbe("syncmac=|")
    }

    /// Only the Mac that the folder syncs with has a Sync button on its row. A sync that fails turns the row's status to
    /// Sync failed and the button to Retry, with nothing to put away, and the Mac that doesn't answer has its own Retry.
    func testSyncButtonIsOnTheMacWithTheSyncedFolder() {
        launch("library", ["--synced-folder", "--fail=sync"])
        openSettings()
        let sync = app.buttons["settings-mac-sync"]
        XCTAssertTrue(sync.appears(within: 3))
        XCTAssertEqual(app.buttons.matching(identifier: "settings-mac-sync").count, 1)
        XCTAssertTrue(app.buttons["mac-retry"].exists)
        shot("settings-mac-sync")
        sync.tap()
        XCTAssertTrue(app.staticTexts["settings-mac-sync-failed"].appears(within: 3))
        XCTAssertTrue(app.buttons["settings-mac-sync-retry"].exists)
        XCTAssertFalse(sync.exists)
        XCTAssertFalse(app.buttons["Dismiss"].exists)
        shot("settings-mac-sync-failed")
    }

    /// The folder of the Synced folder row opens the Mac's folders at its home folder, which can't be picked. A tap goes
    /// into a folder, the back button goes up, and Use This Folder asks which side's files to keep. A choice shows
    /// Syncing until the picked folder syncs.
    func testSyncedFolderIsPickedFromTheMacsFolders() {
        launch("library", ["--synced-folder"])
        openSettings()
        let folder = app.buttons["sync-folder"]
        if !folder.isHittable { app.swipeUp() }
        XCTAssertTrue(folder.appears(within: 3))
        XCTAssertEqual(folder.value as? String, "Music")
        folder.tap()
        let music = app.buttons["mac-folder.Music"]
        XCTAssertTrue(music.appears(within: 3))
        XCTAssertFalse(app.buttons["use-folder"].isEnabled)
        shot("settings-sync-folders-home")
        music.tap()
        let albums = app.buttons["mac-folder.Albums"]
        XCTAssertTrue(albums.appears(within: 3))
        albums.tap()
        XCTAssertTrue(app.buttons["mac-folder.Daft Punk"].appears(within: 3))
        // The back button, which iOS may name after the folder above or just Back.
        let back = app.navigationBars.buttons["Music"]
        (back.exists ? back : app.navigationBars.buttons.element(boundBy: 0)).tap()
        XCTAssertTrue(albums.appears(within: 3))
        albums.tap()
        XCTAssertTrue(app.buttons["mac-folder.Röyksopp"].appears(within: 3))
        XCTAssertTrue(app.buttons["use-folder"].isEnabled)
        app.buttons["use-folder"].tap()
        let backup = app.buttons["backup-replace-iphone"]
        XCTAssertTrue(backup.appears(within: 3))
        shot("settings-sync-folder-dialog")
        backup.tap()
        XCTAssertTrue(app.staticTexts["Syncing"].appears(within: 2))
        XCTAssertEqual(folder.value as? String, "Albums")
        let synced = NSPredicate(format: "value == %@", "Albums")
        XCTAssertTrue(app.staticTexts["Syncing"].waitForNonExistence(timeout: 6))
        XCTAssertTrue(synced.evaluate(with: folder))
    }
}

// MARK: Glass controls

/// The glass button beside the record and the controls that it opens.
final class SongsGlassControlsTests: SongsFaceTestCase {

    /// The glass button sits beside the record on its middle line. A tap opens Search, Record and Settings to its left,
    /// a tap elsewhere closes them, and Search opens the search bar over the keyboard.
    func testGlassControlsOpenBesideTheRecordAndSearch() {
        launch("library")
        let mini = app.buttons["miniPlayer"]
        XCTAssertTrue(mini.appears(within: 3))
        XCTAssertEqual(controls.frame.midY, mini.frame.midY, accuracy: 2)
        XCTAssertLessThan(controls.frame.maxX, mini.frame.minX)
        XCTAssertFalse(app.textFields["search"].exists)
        XCTAssertFalse(app.buttons["mac-pill"].exists)
        shot("controls-closed")

        let closed = controls.frame
        controls.tap()
        let search = app.buttons["songs-search"], record = app.buttons["songs-record"], settings = app.buttons["Settings"]
        XCTAssertTrue(search.appears(within: 3))
        settle(settings)
        // Left of the glass button, in a row on its middle line, with Record next to it as while the controls are closed.
        var right = closed.minX
        for button in [record, settings, search] {
            XCTAssertEqual(button.frame.midY, closed.midY, accuracy: 2)
            XCTAssertLessThan(button.frame.maxX, right, "\(button.label) \(button.frame) left of \(right)")
            right = button.frame.minX
        }
        XCTAssertEqual(controls.label, "Close controls")
        // Over the grid, as over the vinyl cabinet, the album view and the order show in a row above the others, ending
        // where the glass button ends. The albums' heading keeps its own pair, further up and further right. A–Z has no
        // Shuffle.
        let glassOrder = app.buttons.matching(identifier: "albums-order").allElementsBoundByIndex.first {
            $0.frame.maxY < closed.minY && $0.frame.minY > closed.minY - 120 && $0.frame.maxX <= closed.maxX + 1
                && $0.frame.maxX > closed.minX
        }
        XCTAssertNotNil(glassOrder, "no album order above the glass button")
        if let glassOrder {
            let cabinet = app.buttons.matching(identifier: "albums-view-cabinet").allElementsBoundByIndex
            XCTAssertTrue(cabinet.contains { abs($0.frame.midY - glassOrder.frame.midY) <= 3 && $0.frame.maxX < glassOrder.frame.minX },
                          "no vinyl cabinet switch beside the album order")
        }
        XCTAssertFalse(app.buttons["albums-shuffle"].exists)
        shot("controls-open")

        point(0.3, 0.35).tap()
        XCTAssertTrue(search.disappears(within: 3))
        XCTAssertEqual(controls.label, "Controls")
        XCTAssertEqual(controls.frame, closed)

        tapControl("songs-search")
        let field = app.textFields["search"]
        XCTAssertTrue(field.appears(within: 3))
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.appears(within: 3))
        XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY + 1)
        field.typeText("echoes")
        XCTAssertTrue(app.buttons["search.Échoes"].appears(within: 3))
        shot("search-open")
        app.buttons["search-close"].tap()
        XCTAssertTrue(field.disappears(within: 3))
        XCTAssertTrue(controls.appears(within: 3))
        XCTAssertFalse(app.buttons["search.Échoes"].exists)
    }

    /// In Random the glass controls also carry the album order and Shuffle, above the others.
    func testGlassControlsInRandomHaveTheOrderAndShuffle() {
        launch("library", ["--album-order=random"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        let closed = controls.frame
        openControls()
        let order = app.buttons["albums-order"], shuffle = app.buttons["albums-shuffle"]
        XCTAssertTrue(order.exists)
        XCTAssertTrue(shuffle.exists)
        settle(shuffle)
        // A row above the others, which stay on the glass button's line.
        XCTAssertLessThan(order.frame.maxY, closed.minY, "\(order.frame) above \(closed)")
        XCTAssertLessThan(shuffle.frame.maxY, closed.minY)
        XCTAssertLessThanOrEqual(shuffle.frame.maxX, closed.maxX + 1)
        XCTAssertEqual(app.buttons["Settings"].frame.midY, closed.midY, accuracy: 2)
        XCTAssertLessThan(closed.maxX, app.buttons["miniPlayer"].frame.minX)
        shot("controls-open-random")
        tapControl("songs-search")
        XCTAssertTrue(app.textFields["search"].appears(within: 3))
        XCTAssertTrue(app.keyboards.firstMatch.appears(within: 3))
        // The sleeves stay behind the empty search bar.
        XCTAssertTrue(sleeveFlow.exists)
        shot("search-open-random")
    }

    /// While a row's swipe buttons show, the record and the glass button fade out, so the record doesn't cover Delete
    /// on a row at its height. They come back once the buttons close.
    func testSwipeButtonsFadeTheRecord() {
        launch("library")
        let mini = app.buttons["miniPlayer"]
        XCTAssertTrue(mini.appears(within: 3))
        // The iPhone's folder lists every song on it, enough rows to pass under the record.
        reveal(app.buttons["folder.iPhone"]).tap()
        XCTAssertTrue(app.buttons["folder.Night Ferry"].appears(within: 5))
        let list = app.collectionViews.firstMatch
        let recordY = mini.frame.midY
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'folder.'"))
        /// The row at the record's height, found again by its name since the list's rows move.
        func rowAtRecord() -> XCUIElement? {
            let row = rows.allElementsBoundByIndex.first { $0.frame.minY + 4 < recordY && $0.frame.maxY - 4 > recordY }
            return row.map { app.buttons[$0.identifier] }
        }
        guard let row = rowAtRecord() else { return XCTFail("no row at the record's height") }
        let delete = app.buttons["Delete"]

        let recordFrame = mini.frame
        /// Waits until the record and the glass button are gone or back.
        func corner(shown: Bool) -> Bool {
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                if mini.exists == shown, controls.exists == shown { return true }
                RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            }
            return false
        }

        func open() {
            // A short swipe from the left part of the row, which a full swipe would turn into Delete.
            let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5))
            start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: -150, dy: 0)), withVelocity: .default, thenHoldForDuration: 0.1)
            XCTAssertTrue(delete.appears(within: 3), "no Delete on \(row.identifier)")
            waitForProbe("swipe=open|")
            XCTAssertTrue(corner(shown: false), "the record still shows over the row's buttons")
            XCTAssertTrue(delete.isHittable)
            XCTAssertGreaterThan(delete.frame.maxX, recordFrame.minX, "the row's buttons are not under the record")
        }
        func back(_ what: String, line: UInt = #line) {
            waitForProbe("swipe=closed|", line: line)
            XCTAssertTrue(corner(shown: true), "the record didn't come back after \(what)")
            XCTAssertTrue(mini.isHittable)
        }

        open()
        shot("swipe-record-faded")
        // A tap beside the rows closes the buttons.
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 6, dy: recordY)).tap()
        back("a tap elsewhere")

        // A scroll of the list.
        open()
        let mid = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        mid.press(forDuration: 0.05, thenDragTo: mid.withOffset(CGVector(dx: 0, dy: 40)), withVelocity: .slow, thenHoldForDuration: 0.2)
        back("a scroll")

        // Delete, which asks first.
        guard let again = rowAtRecord() else { return XCTFail("no row at the record's height after the scroll") }
        let swipe = again.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5))
        swipe.press(forDuration: 0.02, thenDragTo: swipe.withOffset(CGVector(dx: -150, dy: 0)), withVelocity: .default, thenHoldForDuration: 0.1)
        XCTAssertTrue(delete.appears(within: 3))
        delete.tap()
        let confirm = app.buttons["Delete Song"].firstMatch
        XCTAssertTrue(confirm.appears(within: 3))
        shot("swipe-delete-dialog")
        // The dialog is a popover, with no Cancel button: a tap outside it cancels.
        if app.buttons["Cancel"].exists { app.buttons["Cancel"].firstMatch.tap() } else { point(0.8, 0.25).tap() }
        XCTAssertTrue(confirm.disappears(within: 3))
        back("Delete")

        // A swipe back the other way, on a queue row of the songs: in a folder, a swipe to the right turns back a page.
        point(0.01, 0.5).press(forDuration: 0.05, thenDragTo: point(0.8, 0.5), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(app.buttons["folder.Night Ferry"].disappears(within: 3))
        let queued = reveal(app.buttons["queue.Northbound"], up: false)
        let left = queued.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5))
        left.press(forDuration: 0.02, thenDragTo: left.withOffset(CGVector(dx: -120, dy: 0)), withVelocity: .default, thenHoldForDuration: 0.1)
        XCTAssertTrue(app.buttons["Remove"].appears(within: 3))
        waitForProbe("swipe=open|")
        XCTAssertTrue(corner(shown: false))
        let right = queued.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        right.press(forDuration: 0.02, thenDragTo: right.withOffset(CGVector(dx: 140, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.1)
        back("a swipe back")
        XCTAssertFalse(app.buttons["Remove"].exists)
    }

    func testUnreachableMacPutsADotOnTheGear() {
        launch("library")
        let badge = app.descendants(matching: .any)["controls-badge"]
        XCTAssertFalse(badge.exists)
        openSettings()
        app.buttons["settings-mac.Laptop"].tap()
        let retry = app.buttons["mac-retry"]
        XCTAssertTrue(retry.appears(within: 4))
        shot("mac-unreachable-settings")
        app.buttons["Close"].tap()
        XCTAssertTrue(badge.appears(within: 3))
        XCTAssertEqual(controls.value as? String, "Not reachable")
        openControls()
        XCTAssertTrue(app.descendants(matching: .any)["settings-badge"].exists)
        XCTAssertEqual(app.buttons["Settings"].value as? String, "Not reachable")
        shot("mac-unreachable")
        // Opening Settings puts the dot away, and the Mac's row keeps Retry for as long as the Mac doesn't answer.
        openSettings()
        XCTAssertTrue(retry.appears(within: 3))
        app.buttons["Close"].tap()
        XCTAssertTrue(badge.disappears(within: 1))
    }
}

// MARK: A Mac that doesn't answer

/// Songs, Recents and streams of a Mac that doesn't answer.
final class SongsOfflineTests: SongsFaceTestCase {

    /// The songs of a Mac that doesn't answer and have no copy are dimmed, and a tap says Not reachable at once,
    /// without turning to the record. Retry asks the Mac again.
    func testSongOfAMacThatDoesNotAnswerSaysNotReachable() {
        launch("songs", ["--mac-offline"])
        shot("offline-songs")
        openAlbum("Field Notes")
        let row = reveal(app.buttons["album.Copper Sky"])
        XCTAssertEqual(row.value as? String, "Not reachable")
        shot("offline-album-open")
        let start = Date()
        row.tap()
        XCTAssertTrue(waitForLabel(row, "Not reachable", timeout: 2), row.label)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertTrue(songsFaceUp, "the songs face stays")
        XCTAssertTrue(app.buttons["row-retry"].exists)
        shot("offline-row-tap")
        app.buttons["row-retry"].tap()
        XCTAssertTrue(app.buttons["row-retry"].appears(within: 4), "still away after the check")
        app.buttons["row-dismiss"].tap()
        XCTAssertTrue(app.buttons["row-retry"].disappears(within: 1))
        waitForProbe("song=Paper Lanterns")
    }

    func testRetryPlaysOnceTheMacAnswers() {
        launch("songs", ["--mac-offline", "--mac-online-after=1"])
        openAlbum("Field Notes")
        let row = reveal(app.buttons["album.Copper Sky"])
        row.tap()
        XCTAssertTrue(waitForLabel(row, "Not reachable", timeout: 2), row.label)
        app.buttons["row-retry"].tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Copper Sky|context=album:the wending")
        XCTAssertNotEqual(app.buttons["album.Wireless"].value as? String, "Not reachable", "the songs of the Mac are not dimmed anymore")
    }

    /// Kept and cached songs of the Mac play from the iPhone while the Mac doesn't answer.
    func testKeptSongPlaysWhileTheMacIsAway() {
        launch("library", ["--mac-offline"])
        openAlbum("Field Notes")
        let kept = reveal(app.buttons["album.Small Hours"])
        XCTAssertNotEqual(kept.value as? String, "Not reachable")
        kept.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Small Hours")
    }

    /// The song that plays at launch needs the Mac: the record says Not reachable, with Retry, which asks the Mac.
    func testPlayerSaysNotReachable() {
        launch("library", ["--mac-offline"])
        let mini = app.buttons["miniPlayer"]
        XCTAssertTrue(mini.appears(within: 4))
        mini.tap()
        XCTAssertTrue(onPlayerFace())
        // The pill is a group, so its text is read from inside it.
        let activity = app.descendants(matching: .any)["activity"]
        XCTAssertTrue(activity.staticTexts["Not reachable"].appears(within: 3))
        shot("offline-player")
        app.buttons["activityRetry"].tap()
        XCTAssertTrue(activity.staticTexts["Connecting"].appears(within: 2))
        shot("offline-player-connecting")
        XCTAssertTrue(activity.staticTexts["Not reachable"].appears(within: 4))
    }

    func testRecentOfAMacThatDoesNotAnswer() {
        launch("library", ["--mac-offline"])
        let recent = reveal(app.buttons["recent.Copper Sky"])
        XCTAssertTrue((recent.value as? String ?? "").contains("Not reachable"))
        recent.tap()
        XCTAssertTrue(app.descendants(matching: .any)["recent-failure"].appears(within: 2))
        XCTAssertTrue(songsFaceUp, "the songs face stays")
        shot("offline-recents")
        reveal(app.buttons["folder.Music"])
        XCTAssertEqual(app.buttons["folder.Music"].value as? String, "Not reachable")
        shot("offline-folders")
    }

    /// The Mac stops answering while its song streams: the stream ends and the record says Not reachable.
    func testStreamEndsWhenTheMacStopsAnswering() {
        launch("library", ["--mac-offline-after=7"])
        let row = app.buttons["nowplaying.Midnight Radio"]
        XCTAssertTrue(row.appears(within: 8))
        row.tap()
        XCTAssertTrue(onPlayerFace())
        let activity = app.descendants(matching: .any)["activity"]
        XCTAssertTrue(activity.staticTexts["Not reachable"].appears(within: 14))
        shot("offline-stream-lost")
    }
}

// MARK: Link, microphone

extension SongsFaceTestCase {
    /// Types a link into the search bar.
    func paste(_ text: String) {
        openSearch().typeText(text)
    }
}

#if !APPSTORE
/// Links pasted in the search bar: a song, a playlist, and Add Album.
final class SongsLinkTests: SongsFaceTestCase {
    func testPastedSongLinkShowsItsDetailsAndPlays() {
        launch("songs")
        paste("https://www.youtube.com/watch?v=abc")
        let song = app.buttons["link-song"]
        XCTAssertTrue(song.appears(within: 5))
        XCTAssertTrue(song.label.contains("Lighthouse Keeper"), song.label)
        XCTAssertTrue(song.label.contains("Ferris Lane"), song.label)
        XCTAssertTrue(song.label.contains("3:33"), song.label)
        shot("link-song")
        song.tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-progress"].appears(within: 3))
        shot("link-song-progress")
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Lighthouse Keeper|context=single")
        // The search bar is empty once the song plays.
        XCTAssertFalse(app.buttons["link-song"].exists)
    }

    func testLinkDownloadsWhileTheMacReadsIt() {
        launch("songs", ["--link-reading"])
        paste("https://www.youtube.com/watch?v=abc")
        let row = app.buttons["link-row"]
        XCTAssertTrue(row.appears(within: 3))
        XCTAssertTrue(row.label.contains("Download on Studio Mac"), row.label)
        XCTAssertTrue(app.descendants(matching: .any)["link-reading"].appears(within: 3))
        shot("link-reading")
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Lighthouse Keeper|context=single")
    }

    func testSpotifyLinkWaitsForTheRead() {
        launch("songs", ["--link-reading"])
        paste("https://open.spotify.com/track/abc")
        let row = app.buttons["link-row"]
        XCTAssertTrue(row.appears(within: 3))
        XCTAssertFalse(row.isEnabled)
    }

    /// The count of songs and the length sit on the artist's line, and get shorter beside a long artist: the full
    /// words beside Coastal Radio, a note and the number beside a long name. VoiceOver reads the full words.
    func testTheCountGetsShorterBesideALongArtist() {
        launch("songs")
        paste("https://music.youtube.com/playlist?list=OLAK5uy_mock")
        let count = app.descendants(matching: .any)["link-count"]
        XCTAssertTrue(count.appears(within: 6))
        let artist = app.staticTexts["Coastal Radio"].frame
        XCTAssertEqual(count.label, "6 songs, 24 minutes")
        XCTAssertEqual(count.frame.midY, artist.midY, accuracy: 2)
        XCTAssertGreaterThan(count.frame.minX, artist.maxX)
        XCTAssertGreaterThan(count.frame.width, 100, "\(count.frame)")
        launch("songs")
        paste("https://music.youtube.com/playlist?list=OLAK5uy_longartist")
        XCTAssertTrue(count.appears(within: 6))
        XCTAssertEqual(count.label, "6 songs, 24 minutes")
        XCTAssertLessThan(count.frame.width, 40, "\(count.frame)")
        shot("link-count-long-artist")
    }

    func testPastedPlaylistPlaysAllAndQueuesTheRest() {
        launch("songs")
        paste("https://www.youtube.com/playlist?list=PLmock")
        let head = app.descendants(matching: .any)["link-list"]
        XCTAssertTrue(head.appears(within: 6))
        XCTAssertTrue(app.staticTexts["Night Drive"].exists)
        XCTAssertTrue(app.staticTexts["Coastal Radio"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["link-count"].label.contains("6 songs"))
        XCTAssertTrue(app.buttons["link-entry.Slow Signal"].exists)
        XCTAssertTrue(app.buttons["link-entry.Tail Lights"].label.contains("4:05"), app.buttons["link-entry.Tail Lights"].label)
        shot("link-playlist")
        app.buttons["link-play-all"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-progress"].appears(within: 3))
        shot("link-playlist-progress")
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Slow Signal|context=single")
        // The next two songs download while the first plays, and wait in the Queue.
        waitForProbe("queue=Tail Lights,Midnight Static", timeout: 12)
        XCTAssertFalse(probe.contains("Motorway Hymn"), probe)
    }

    func testPastedAlbumIsAddedThroughTheMac() {
        launch("songs")
        paste("https://music.youtube.com/playlist?list=OLAK5uy_mock")
        let add = app.buttons["link-add-album"]
        XCTAssertTrue(add.appears(within: 6))
        XCTAssertTrue(app.buttons["link-play-all"].exists)
        shot("link-album")
        add.tap()
        let progress = app.descendants(matching: .any)["link-album-progress"]
        XCTAssertTrue(progress.appears(within: 3))
        XCTAssertTrue(waitForLabel(progress, "2 of 6"), progress.label)
        XCTAssertEqual(app.descendants(matching: .any)["link-album-place"].label, "On Studio Mac · Safe to leave")
        shot("link-album-progress")
        // Once it is added, the search bar closes and the album opens in the grid.
        waitForProbe("query=|open=Night Drive", timeout: 10)
        XCTAssertFalse(app.descendants(matching: .any)["link-album-downloads"].exists)
        shot("link-album-added")
    }

    func testAddAlbumFailureOffersRetry() {
        launch("songs", ["--fail=album-once"])
        paste("https://www.youtube.com/playlist?list=PLmock")
        let add = app.buttons["link-add-album"]
        XCTAssertTrue(add.appears(within: 6))
        add.tap()
        let failure = app.descendants(matching: .any)["link-album-failure"]
        XCTAssertTrue(failure.appears(within: 8))
        XCTAssertEqual(failure.label, "2 songs failed")
        XCTAssertTrue(app.buttons["link-album-retry"].exists)
        shot("link-album-failed")
        // Retry adds the songs that are still missing, and this time they download.
        app.buttons["link-album-retry"].tap()
        waitForProbe("query=|open=Night Drive", timeout: 10)
        XCTAssertFalse(failure.exists)
    }

    func testAddAlbumFailureDismisses() {
        launch("songs", ["--fail=album"])
        paste("https://www.youtube.com/playlist?list=PLmock")
        XCTAssertTrue(app.buttons["link-add-album"].appears(within: 6))
        app.buttons["link-add-album"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-album-failure"].appears(within: 8))
        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertTrue(app.buttons["link-add-album"].appears(within: 3))
        XCTAssertFalse(app.descendants(matching: .any)["link-album-failure"].exists)
    }

    func testAlbumOnMacWithoutSyncedFolderSaysDownloads() {
        launch("songs", ["--album-unsynced"])
        paste("https://open.spotify.com/album/mock")
        let add = app.buttons["link-add-album"]
        XCTAssertTrue(add.appears(within: 6))
        add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-album-added"].appears(within: 10))
        let downloads = app.descendants(matching: .any)["link-album-downloads"]
        XCTAssertTrue(downloads.exists)
        XCTAssertEqual(downloads.label, "In Downloads on Studio Mac")
        shot("link-album-downloads")
    }

    func testAddAlbumOnTheIPhoneWhileTheMacIsAway() {
        launch("songs", ["--mac-offline"])
        paste("https://music.youtube.com/playlist?list=OLAK5uy_mock")
        let add = app.buttons["link-add-album"]
        XCTAssertTrue(add.appears(within: 8))
        add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-album-progress"].appears(within: 3))
        // The Simulator has no background tasks, so the songs download while Muskey is open.
        let place = app.descendants(matching: .any)["link-album-place"]
        XCTAssertEqual(place.label, "On this iPhone · Keep Muskey open")
        // The progress pill sits beside Play all, and the dim line starts under Play all.
        let playAll = app.buttons["link-play-all"].frame
        let progress = app.descendants(matching: .any)["link-album-progress"].frame
        XCTAssertEqual(progress.midY, playAll.midY, accuracy: 2)
        XCTAssertLessThan(playAll.maxX, progress.minX)
        // The line starts with the iPhone's symbol, which draws a point or two inside its box.
        XCTAssertEqual(place.frame.minX, playAll.minX, accuracy: 3)
        shot("link-album-place-iphone")
        waitForProbe("query=|open=Night Drive", timeout: 12)
    }

    func testAddAlbumIsLeftOutForASpotifyPlaylist() {
        launch("songs")
        paste("https://open.spotify.com/playlist/mock")
        XCTAssertTrue(app.buttons["link-play-all"].appears(within: 6))
        XCTAssertFalse(app.buttons["link-add-album"].exists)
    }

    func testAddAlbumIsLeftOutWithoutAMacOrYTDLP() {
        launch("songs", ["--mac-offline", "--no-phone-links"])
        paste("https://music.youtube.com/playlist?list=OLAK5uy_mock")
        XCTAssertTrue(app.descendants(matching: .any)["link-list"].appears(within: 8) || app.buttons["link-row"].appears(within: 2))
        XCTAssertFalse(app.buttons["link-add-album"].exists)
    }
}
#endif

// MARK: Link rows and their failures

/// A link's rows, and the reminders on them when a read or a download fails or no Mac is paired.
final class SongsLinkRowTests: SongsFaceTestCase {
    #if !APPSTORE
    func testPlaylistRowPlaysThatSong() {
        launch("songs")
        paste("https://www.youtube.com/playlist?list=PLmock")
        let row = app.buttons["link-entry.Motorway Hymn"]
        XCTAssertTrue(row.appears(within: 6))
        // Under the list's head, the fourth song sits behind the search bar over the keyboard. A short drag on the list
        // puts the keyboard away and brings the search bar down, so the tap reaches the row.
        let list = app.collectionViews.firstMatch
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -30)), withVelocity: .slow, thenHoldForDuration: 0.1)
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 2)
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Motorway Hymn|context=single")
    }
    #endif

    #if APPSTORE
    func testLinkInsideTextIsFound() {
        launch("songs")
        paste("Listen to this: https://songs.example/music/Lighthouse%20Keeper.mp3 ")
        XCTAssertTrue(app.buttons["link-song"].appears(within: 6))
        XCTAssertFalse(app.staticTexts["No songs, albums or artists match"].exists)
    }
    #else
    func testLinkInsideTextIsFound() {
        launch("songs")
        paste("Listen to this: youtu.be/abc ")
        XCTAssertTrue(app.buttons["link-song"].appears(within: 6))
        XCTAssertFalse(app.staticTexts["No songs, albums or artists match"].exists)
    }
    #endif

    #if !APPSTORE
    func testUnreadableLinkShowsRetry() {
        launch("songs", ["--fail=details"])
        paste("https://example.com/page")
        XCTAssertTrue(app.buttons["Retry"].appears(within: 6))
        XCTAssertTrue(waitForLabel(app.buttons["link-row"], "No songs found"), app.buttons["link-row"].label)
        shot("link-unreadable")
        // The ✕ leaves the row that downloads the link as it is.
        app.buttons["Dismiss"].tap()
        XCTAssertFalse(app.buttons["Retry"].exists)
        XCTAssertTrue(app.buttons["link-row"].isEnabled)
    }

    func testLinkWithoutYtDlp() {
        launch("songs", ["--fail=yt-dlp", "--no-phone-links"])
        paste("https://www.youtube.com/watch?v=abc")
        XCTAssertTrue(waitForLabel(app.buttons["link-row"], "Needs yt-dlp"), app.buttons["link-row"].label)
        XCTAssertTrue(app.buttons["Retry"].exists)
    }

    func testFailedLinkShowsRetry() {
        launch("songs", ["--fail=download"])
        paste("https://www.youtube.com/watch?v=abc")
        let song = app.buttons["link-song"]
        XCTAssertTrue(song.appears(within: 6))
        song.tap()
        XCTAssertTrue(app.buttons["Retry"].appears(within: 6))
        XCTAssertTrue(waitForLabel(song, "Download failed"), song.label)
        shot("link-failed")
        app.buttons["Dismiss"].tap()
        XCTAssertFalse(app.buttons["Retry"].exists)
    }

    func testLinkWithoutAPairedMac() {
        launch("songs", ["--no-mac", "--no-phone-links"])
        paste("https://www.youtube.com/watch?v=abc")
        let pair = app.buttons["link-pair"]
        XCTAssertTrue(pair.appears(within: 3))
        XCTAssertTrue(app.staticTexts["www.youtube.com"].exists)
        shot("link-no-mac")
        pair.tap()
        XCTAssertTrue(app.navigationBars["Pair a Mac"].appears(within: 4))
    }

    func testSpotifyPlaylistWithoutAMac() {
        launch("songs", ["--no-mac", "--no-phone-links"])
        paste("https://open.spotify.com/playlist/abc")
        let head = app.descendants(matching: .any)["link-list"]
        XCTAssertTrue(head.appears(within: 6))
        XCTAssertTrue(app.buttons["link-pair"].exists)
        // Only the song that is in the library can play without a Mac.
        XCTAssertFalse(app.buttons["link-entry.Slow Signal"].isEnabled)
        XCTAssertTrue(app.buttons["link-play-all"].isEnabled)
        shot("link-spotify-no-mac")
        // The library's song is the last of the list, under the keyboard.
        let inLibrary = app.buttons["link-entry.Salt and Cedar"]
        // The row counts as hittable while the search bar at the bottom covers it, so it scrolls until it is above the bar.
        let bar = app.textFields["search"]
        for _ in 0 ..< 4 where !inLibrary.isHittable || (bar.exists && inLibrary.frame.maxY > bar.frame.minY) {
            app.swipeUp()
        }
        XCTAssertTrue(inLibrary.exists)
        XCTAssertTrue(inLibrary.isEnabled)
        XCTAssertTrue(inLibrary.label.contains("In library"), inLibrary.label)
        shot("link-spotify-no-mac-library")
        inLibrary.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Salt and Cedar|context=single")
    }
    #endif
}

// MARK: Links on the iPhone

/// Links that yt-dlp reads and downloads on the iPhone, and the face with no songs.
final class SongsPhoneLinkTests: SongsFaceTestCase {

    #if !APPSTORE
    /// Without a paired Mac, yt-dlp on the iPhone reads the link and downloads its song, with the same rows.
    func testLinkDownloadsOnTheiPhoneWithoutAMac() {
        launch("songs", ["--no-mac"])
        paste("https://www.youtube.com/watch?v=abc")
        let song = app.buttons["link-song"]
        XCTAssertTrue(song.appears(within: 6))
        XCTAssertTrue(song.label.contains("Lighthouse Keeper"), song.label)
        XCTAssertTrue(song.isEnabled)
        XCTAssertFalse(app.buttons["link-pair"].exists)
        shot("phone-link-song")
        song.tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-progress"].appears(within: 3))
        shot("phone-link-progress")
        XCTAssertTrue(onPlayerFace(), "the song plays once it downloads")
        backToSongs()
        waitForProbe("song=Lighthouse Keeper|context=single")
    }

    /// While the iPhone reads the link, its row downloads on the iPhone.
    func testLinkRowSaysiPhoneWhileTheMacIsAway() {
        launch("songs", ["--mac-offline", "--link-reading"])
        paste("https://www.youtube.com/watch?v=abc")
        let row = app.buttons["link-row"]
        XCTAssertTrue(row.appears(within: 3))
        XCTAssertTrue(waitForLabel(row, "Download on iPhone"), row.label)
        XCTAssertTrue(app.descendants(matching: .any)["link-reading"].appears(within: 3))
        shot("phone-link-reading")
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Lighthouse Keeper|context=single")
    }

    /// A read on the iPhone that can't reach the site turns the row red, with Retry and an ✕.
    func testPhoneReadFailureShowsRetry() {
        launch("songs", ["--no-mac", "--fail=phone-details"])
        paste("https://www.youtube.com/watch?v=abc")
        let row = app.buttons["link-row"]
        XCTAssertTrue(app.buttons["Retry"].appears(within: 6))
        XCTAssertTrue(waitForLabel(row, "Site not reachable"), row.label)
        shot("phone-link-unreachable")
        app.buttons["Dismiss"].tap()
        XCTAssertFalse(app.buttons["Retry"].exists)
        XCTAssertTrue(row.isEnabled)
    }

    /// A download on the iPhone that fails shows Download failed with Retry, and Retry downloads it again.
    func testPhoneDownloadFailureRetries() {
        launch("songs", ["--mac-offline", "--fail=phone-once"])
        paste("https://www.youtube.com/watch?v=abc")
        let song = app.buttons["link-song"]
        XCTAssertTrue(song.appears(within: 6))
        song.tap()
        XCTAssertTrue(app.buttons["Retry"].appears(within: 8))
        XCTAssertTrue(waitForLabel(song, "Download failed"), song.label)
        shot("phone-link-failed")
        app.buttons["Retry"].tap()
        XCTAssertTrue(onPlayerFace(), "the second download plays")
        backToSongs()
        waitForProbe("song=Lighthouse Keeper|context=single")
    }

    /// Spotify songs that aren't in the library download on the iPhone, through their YouTube search, and Play all
    /// queues the next ones.
    func testSpotifyPlaylistOnTheiPhone() {
        launch("songs", ["--no-mac"])
        paste("https://open.spotify.com/playlist/abc")
        let head = app.descendants(matching: .any)["link-list"]
        XCTAssertTrue(head.appears(within: 6))
        XCTAssertFalse(app.buttons["link-pair"].exists)
        XCTAssertTrue(app.buttons["link-entry.Slow Signal"].isEnabled, "not dimmed")
        shot("phone-link-spotify")
        app.buttons["link-play-all"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-progress"].appears(within: 3))
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Slow Signal|context=single")
        waitForProbe("queue=Tail Lights,Midnight Static", timeout: 16)
    }

    /// A Mac that answers stays first: the row downloads on the Mac even with yt-dlp on the iPhone.
    func testMacThatAnswersStaysFirst() {
        launch("songs", ["--link-reading"])
        paste("https://www.youtube.com/watch?v=abc")
        let row = app.buttons["link-row"]
        XCTAssertTrue(row.appears(within: 3))
        XCTAssertTrue(row.label.contains("Download on Studio Mac"), row.label)
    }
    #endif

    // MARK: Empty

    func testEmptyStateSaysWhatToDo() {
        launch("empty")
        XCTAssertTrue(app.buttons["empty-choose-folder"].appears(within: 4))
        XCTAssertTrue(app.buttons["empty-open-files"].exists)
        // Add a Link opens the search bar for a link, with the card that has the Paste button.
        app.buttons["empty-add-link"].tap()
        XCTAssertTrue(app.textFields["search"].appears(within: 3))
        XCTAssertTrue(app.buttons["link-paste"].exists)
        shot("empty")
    }

    #if !APPSTORE
    /// A link in the search bar reads as its title over its site and what it holds while nobody edits it, and a tap shows
    /// the address.
    func testLinkInTheBarReadsAsKindAndSite() {
        launch("library")
        // Return closes the keyboard and leaves the link in the bar.
        openSearch().typeText("https://music.youtube.com/playlist?list=OLAK5uy_mock\n")
        let field = app.textFields["search"]
        var value: String { (field.value as? String) ?? "" }
        XCTAssertTrue(poll(6) { value.hasSuffix("YouTube Music, Album") && !value.hasPrefix("Reading") }, value)
        shot("link-bar")
        // A touch on the bar, as a finger makes it. The element's own tap leaves the field as it is while the title
        // covers its text, though a touch at the same point opens it.
        XCTAssertTrue(poll(3) { self.app.keyboards.count == 0 })
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(poll(3) { value.contains("music.youtube.com") }, value)
    }
    #endif

    /// A search that played a song is listed under Recent searches when the search bar opens again with no text, and a
    /// tap on it searches again. Clear empties the list.
    func testRecentSearchesComeBack() {
        launch("library")
        let field = openSearch()
        field.typeText("Low Tide\n")
        backToSongs()
        openSearch()
        if app.buttons["search-clear"].exists { app.buttons["search-clear"].tap() }
        let recent = app.buttons.matching(identifier: "recent-search").firstMatch
        XCTAssertTrue(recent.appears(within: 3))
        shot("recent-searches")
        recent.tap()
        XCTAssertTrue(poll(3) { (self.app.textFields["search"].value as? String) == "Low Tide" })
        app.buttons["search-clear"].tap()
        app.buttons["recent-searches-clear"].tap()
        XCTAssertTrue(recent.disappears(within: 3))
    }

    /// A swipe from the edge of the screen closes search and leaves the songs face up, rather than turning to the record.
    func testEdgeSwipeClosesSearch() {
        launch("library")
        openSearch()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.4))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 220, dy: 0)))
        XCTAssertTrue(app.textFields["search"].disappears(within: 3))
        XCTAssertTrue(poll(3) { self.controls.exists || self.app.buttons["songs-search"].exists })
        XCTAssertFalse(songsButtonHittable)
    }

    #if !APPSTORE
        /// Add a Link lists the albums and songs that came from links, and a tap brings the album to the front.
        func testRecentlyDownloadedOpensTheAlbum() {
            launch("library", ["--playlist-sync=off"])
            openControls()
            app.buttons["songs-add-link"].tap()
            let row = app.buttons.matching(identifier: "link-recent-row").firstMatch
            XCTAssertTrue(row.appears(within: 4))
            XCTAssertTrue(row.label.contains("Road Trip"), row.label)
            shot("recently-downloaded")
            row.tap()
            XCTAssertTrue(app.buttons["link-paste"].disappears(within: 3))
            XCTAssertTrue(poll(3) { self.controls.exists || self.app.buttons["songs-search"].exists })
        }
    #endif

    func testAddALinkBesideSearch() {
        launch("library")
        openControls()
        XCTAssertTrue(app.buttons["songs-add-link"].exists)
        app.buttons["songs-add-link"].tap()
        XCTAssertTrue(app.otherElements["link-prompt"].appears(within: 3) || app.buttons["link-paste"].appears(within: 1))
        XCTAssertTrue(app.textFields["search"].exists)
        // Text without a link keeps the card, and says so.
        app.textFields["search"].tap()
        app.textFields["search"].typeText("not a link")
        XCTAssertTrue(app.staticTexts["link-none"].appears(within: 3))
        app.buttons["search-close"].tap()
        XCTAssertTrue(app.buttons["link-paste"].disappears(within: 3))
    }

    func testCopiedLinkPillDownloads() {
        #if !APPSTORE
            launch("library", ["--copied-link=https://www.youtube.com/watch?v=lighthouse"])
            let pill = app.buttons["copied-download"]
            XCTAssertTrue(pill.appears(within: 5))
            XCTAssertTrue(pill.label.contains("Lighthouse Keeper"))
            pill.tap()
            // The mock download takes a few seconds, then the song plays and the pill goes.
            XCTAssertTrue(pill.disappears(within: 12))
        #endif
    }

    func testCopiedPlaylistPillOpensAddALink() {
        #if !APPSTORE
            // Road Trip isn't in the library without `--playlist-sync`, so the pill offers the playlist.
            launch("songs", ["--copied-link=https://www.youtube.com/playlist?list=PLroadtripexample01"])
            let pill = app.buttons["copied-download"]
            XCTAssertTrue(pill.appears(within: 5))
            XCTAssertTrue(pill.label.hasPrefix("Show"), pill.label)
            shot("copied-playlist-pill")
            pill.tap()
            // The playlist shows in Add a Link with its Sync from YouTube Playlist and Add Album, and nothing downloads yet.
            XCTAssertTrue(pill.disappears(within: 3))
            let sync = app.switches["link-playlist-sync"]
            XCTAssertTrue(sync.appears(within: 8))
            XCTAssertEqual(sync.value as? String, "0")
            XCTAssertTrue(app.buttons["link-add-album"].exists)
            sync.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            XCTAssertTrue(poll(3) { (sync.value as? String) == "1" })
            XCTAssertTrue(app.buttons["link-add-album"].exists)
            shot("copied-playlist-opens")
        #endif
    }

    func testCopiedPlaylistInLibraryOpensItsAlbum() {
        #if !APPSTORE
            // `--playlist-sync=off` puts Road Trip, added from this playlist, in the library.
            launch("songs", ["--playlist-sync=off", "--copied-link=https://www.youtube.com/playlist?list=PLroadtripexample01"])
            let pill = app.buttons["copied-download"]
            XCTAssertTrue(pill.appears(within: 5))
            XCTAssertTrue(poll(5) { pill.label.hasPrefix("Open") }, pill.label)
            shot("copied-album-in-library")
            pill.tap()
            // The album shows in the library, and Add a Link doesn't open to add it again.
            XCTAssertTrue(pill.disappears(within: 3))
            XCTAssertFalse(app.switches["link-playlist-sync"].appears(within: 2))
            XCTAssertFalse(app.buttons["link-add-album"].exists)
        #endif
    }

    func testCopiedSongInLibraryPlays() {
        #if !APPSTORE
            // Gas Station Lights of Road Trip was downloaded from this video.
            launch("library", ["--playlist-sync=off", "--copied-link=https://www.youtube.com/watch?v=roadtrip001"])
            let pill = app.buttons["copied-download"]
            XCTAssertTrue(pill.appears(within: 5))
            XCTAssertTrue(poll(5) { pill.label.hasPrefix("Play") }, pill.label)
            shot("copied-song-in-library")
            pill.tap()
            XCTAssertTrue(pill.disappears(within: 3))
            XCTAssertTrue(app.staticTexts["Gas Station Lights"].appears(within: 5))
        #endif
    }

    func testCopiedLinkPillSwipesAway() {
        #if !APPSTORE
            launch("library", ["--copied-link=https://www.youtube.com/watch?v=lighthouse"])
            let pill = app.buttons["copied-download"]
            XCTAssertTrue(pill.appears(within: 5))
            pill.swipeLeft()
            XCTAssertTrue(pill.disappears(within: 3))
            // The swipe never taps the pill: nothing downloads, so Lighthouse Keeper never plays.
            XCTAssertFalse(app.staticTexts["Lighthouse Keeper"].appears(within: 10))
        #endif
    }

    func testCopiedLinkPillDismisses() {
        #if !APPSTORE
            launch("library", ["--copied-link=https://www.youtube.com/playlist?list=PLnight"])
            XCTAssertTrue(app.buttons["copied-download"].appears(within: 5))
            // The ✕ is drawn off the pill's corner, and a plain tap() aims where SwiftUI laid the button out, inside the
            // pill, so the tap goes to the middle of the frame that it reports.
            app.buttons["copied-dismiss"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(app.buttons["copied-download"].disappears(within: 3))
        #endif
    }
}

// MARK: Settings

/// Settings and Pair a Mac.
final class SongsSettingsTests: SongsFaceTestCase {

    func testSettingsHasEverySection() {
        launch("library")
        openSettings()
        shot("settings-top")
        #if APPSTORE
            let sections = ["Macs", "Synced folder", "Appearance", "Integrations", "Noiseblend integration", "Models", "Voice range detection"]
        #else
            let sections = ["Macs", "Synced folder", "Appearance", "Integrations", "Noiseblend integration", "Models", "Voice range detection",
                            "Lyrics in the car"]
        #endif
        for label in sections {
            let header = app.staticTexts[label]
            var n = 0
            while !header.exists, n < 6 { app.swipeUp(velocity: .slow); n += 1 }
            XCTAssertTrue(header.exists, "no \(label) section")
        }
        #if APPSTORE
            // Help follows Voice range detection, with no section between them.
            let setup = app.descendants(matching: .any)["help-tour-row"]
            var down = 0
            while !setup.exists, down < 4 { app.swipeUp(velocity: .slow); down += 1 }
            XCTAssertTrue(setup.exists)
            XCTAssertFalse(app.staticTexts["Lyrics in the car"].exists)
            XCTAssertFalse(app.switches["Lyrics screen"].exists)
        #endif
        shot("settings-bottom")
        // Settings is longer than one fast swipe, so the Macs section can still be out of sight after one.
        var swipes = 0
        while !app.staticTexts["Connected"].exists, swipes < 4 { app.swipeDown(velocity: .fast); swipes += 1 }
        XCTAssertTrue(app.staticTexts["Connected"].exists)
        XCTAssertTrue(app.staticTexts["Not reachable"].exists)
    }

    func testSettingsModelDownloadShowsProgress() {
        launch("songs")
        openSettings()
        let row = app.descendants(matching: .any)["model.winds"]
        reveal(row)
        row.buttons["Download"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["model-progress.winds"].appears(within: 2))
        shot("model-progress")
        XCTAssertTrue(row.buttons["Remove"].appears(within: 4))
        row.buttons["Remove"].tap()
        XCTAssertTrue(row.buttons["Download"].appears(within: 2))
    }

    func testSettingsFailedModelDownloadShowsRetry() {
        launch("songs", ["--fail=models"])
        openSettings()
        let row = app.descendants(matching: .any)["model.notes"]
        reveal(row)
        row.buttons["Download"].tap()
        XCTAssertTrue(row.buttons["Retry"].appears(within: 4))
        XCTAssertTrue(row.staticTexts["Download failed"].exists)
        shot("model-failed")
    }

    func testSettingsSizeLimit() {
        launch("songs")
        openSettings()
        app.buttons["size-limit"].tap()
        app.buttons["25 MB"].tap()
        app.buttons["Close"].tap()
        waitForProbe("limit=25")
    }

    func testSettingsSongTitleTiles() {
        launch("songs")
        openSettings()
        for place in ["grooves", "top", "cover", "below"] {
            let tile = app.buttons["title-tile.\(place)"]
            reveal(tile)
            tile.tap()
            XCTAssertTrue(tile.isSelected)
        }
        app.buttons["title-tile.grooves"].tap()
        shot("title-tiles")
        app.buttons["Close"].tap()
        waitForProbe("title=grooves")
    }

    func testSettingsSkipButtons() {
        launch("songs")
        openSettings()
        let picker = app.buttons["skip-buttons"]
        reveal(picker)
        picker.tap()
        // The player face's Songs button has the same name, behind the sheet.
        let item = app.buttons.matching(identifier: "Songs").allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(item)
        item?.tap()
        shot("skip-buttons")
        app.buttons["Close"].tap()
        waitForProbe("skip=songs")
    }

    /// Vinyl cabinet motion shows the iPhone's Scroll until it is picked, and keeps the pick.
    func testSettingsCabinetMotion() {
        launch("songs")
        openSettings()
        let picker = app.buttons["cabinet-motion"]
        reveal(picker)
        // The row can stop at the bottom edge with its middle off the screen.
        for _ in 0 ..< 3 where picker.frame.maxY > app.windows.firstMatch.frame.height - 40 {
            app.collectionViews.allElementsBoundByIndex.last?.swipeUp(velocity: .slow)
            settle(picker)
        }
        XCTAssertTrue((picker.label + " " + (picker.value as? String ?? "")).contains("Scroll"), picker.debugDescription)
        picker.tap()
        let item = app.buttons["Riffle"]
        XCTAssertTrue(item.appears(within: 3), app.debugDescription)
        item.tap()
        shot("cabinet-motion")
        app.buttons["Close"].tap()
        waitForProbe("motion=riffle")
    }

    #if !APPSTORE
    func testSettingsToggles() {
        launch("songs")
        openSettings()
        flip(reveal(app.switches["toggle.lyrics"]))
        flip(reveal(app.switches["toggle.live"]))
        app.buttons["Close"].tap()
        waitForProbe("lyrics=false|live=false")
    }
    #endif

    /// The switch is the Studio Mac's Noiseblend integration: it starts at the Mac's value, and a flip changes it on the
    /// Mac and stays.
    func testOnlineKeyLookupChangesTheMacSetting() {
        launch("songs")
        openSettings()
        let toggle = reveal(app.switches["toggle.online"])
        XCTAssertEqual(toggle.value as? String, "0")
        let details = app.descendants(matching: .any)["noiseblend-details"]
        XCTAssertTrue(details.staticTexts["Song title · Artist · Album · Length"].exists)
        XCTAssertTrue(details.staticTexts["Song keys"].exists)
        flip(toggle)
        // The Mac answers after a moment, and the switch keeps the value that it answered with.
        XCTAssertFalse(poll(1.5) { toggle.value as? String == "0" })
        XCTAssertEqual(toggle.value as? String, "1")
        shot("online-lookup")
    }

    func testOnlineKeyLookupStartsAtTheMacValue() {
        launch("songs", ["--online-lookup"])
        openSettings()
        XCTAssertEqual(reveal(app.switches["toggle.online"]).value as? String, "1")
    }

    /// While the Mac doesn't answer, the row is dimmed with Not reachable, and a flip goes back with Retry, which stays
    /// while the Mac doesn't answer.
    func testOnlineKeyLookupWithTheMacAwaySaysNotReachable() {
        launch("songs", ["--mac-offline"])
        openSettings()
        let toggle = reveal(app.switches["toggle.online"])
        let row = app.descendants(matching: .any)["online-row"]
        XCTAssertTrue(row.staticTexts["Not reachable"].exists)
        XCTAssertFalse(row.buttons["online-retry"].exists)
        shot("online-lookup-away")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let retry = row.buttons["online-retry"]
        XCTAssertTrue(retry.appears(within: 4))
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertTrue(row.staticTexts["Not reachable"].exists)
        shot("online-lookup-away-failed")
        retry.tap()
        XCTAssertTrue(retry.appears(within: 4))
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertFalse(row.buttons["Dismiss"].exists)
    }

    /// A Mac that answers the change with an error, as a Mac with an older Muskey does.
    func testOnlineKeyLookupRefusedSaysChangeFailed() {
        launch("songs", ["--fail=online"])
        openSettings()
        let toggle = reveal(app.switches["toggle.online"])
        let row = app.descendants(matching: .any)["online-row"]
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(row.staticTexts["Change failed"].appears(within: 4))
        XCTAssertTrue(row.buttons["online-retry"].exists)
        XCTAssertEqual(toggle.value as? String, "0")
        shot("online-lookup-change-failed")
    }

    /// Without a Mac, the switch is the iPhone's.
    func testOnlineKeyLookupWithoutAMacIsTheIPhoneSetting() {
        launch("songs", ["--no-mac"])
        openSettings()
        let toggle = reveal(app.switches["toggle.online"])
        // Keys and tempos come only from a Mac.
        let details = app.descendants(matching: .any)["noiseblend-details"]
        XCTAssertTrue(details.staticTexts["Tag suggestions"].exists)
        XCTAssertFalse(details.staticTexts["Song keys"].exists)
        flip(toggle)
        XCTAssertEqual(toggle.value as? String, "1")
        shot("online-lookup-no-mac")
    }

    /// The songs with a saved shift and a melody range are listed with the range they are sung in and their key, and
    /// the Range row shows once there are three.
    func testSettingsVoiceRangeListsTheSongs() {
        launch("library")
        openSettings()
        let salt = app.descendants(matching: .any)["voice-song.Salt and Cedar"]
        reveal(salt)
        XCTAssertTrue(salt.exists)
        // Its melody, MIDI 52 to 69, moved up 2.
        XCTAssertTrue(salt.label.contains("F#3 to B4"), salt.label)
        XCTAssertTrue(app.descendants(matching: .any)["voice-song.Copper Sky"].exists)
        XCTAssertFalse(app.staticTexts["voice-range"].exists)
        app.terminate()

        launch("library", ["--voice-learned"])
        openSettings()
        let range = app.staticTexts["voice-range"]
        reveal(range)
        // The middle of F#3 to B4, E3 to A4 and C#3 to F4.
        XCTAssertTrue(range.label.hasSuffix("E3 to A4"), range.label)
        shot("settings-voice-range")
    }

    /// The minus at the start of a row deletes the song from the list, and the Range row goes with it below three
    /// songs. A swipe left deletes too.
    func testSettingsVoiceRangeDeletesASong() {
        launch("library", ["--voice-learned"])
        openSettings()
        reveal(app.staticTexts["voice-range"])
        let salt = app.descendants(matching: .any)["voice-song.Salt and Cedar"]
        reveal(salt)
        let minus = app.buttons["voice-delete.Salt and Cedar"]
        XCTAssertTrue(minus.exists)
        minus.tap()
        XCTAssertTrue(salt.disappears(within: 2))
        XCTAssertTrue(app.staticTexts["voice-range"].disappears(within: 2))
        let copper = app.descendants(matching: .any)["voice-song.Copper Sky"]
        XCTAssertTrue(copper.exists)
        shot("settings-voice-deleted")

        swipeAndTap(copper, right: false, action: "Delete")
        XCTAssertTrue(copper.disappears(within: 2))
        XCTAssertTrue(app.descendants(matching: .any)["voice-song.Night Ferry"].exists)
    }

    func testSettingsForgetMac() {
        launch("songs")
        openSettings()
        let laptop = app.buttons["settings-mac.Laptop"]
        XCTAssertTrue(laptop.appears(within: 3))
        swipeAndTap(laptop, right: false, action: "Forget")
        XCTAssertTrue(app.buttons["settings-mac.Laptop"].disappears(within: 1))
    }

    func testPairingWithPastedLink() {
        launch("songs")
        openSettings()
        // Two Macs are paired already.
        let pairButton = app.buttons["settings-pair"]
        XCTAssertTrue(pairButton.appears(within: 3))
        XCTAssertEqual(pairButton.label, "Pair another Mac")
        shot("settings-pair-another")
        pairButton.tap()
        XCTAssertTrue(app.navigationBars["Pair a Mac"].appears(within: 4))
        XCTAssertTrue(app.staticTexts["No camera"].appears(within: 3))
        let field = app.textFields["pairing-link"]
        field.tap()
        field.typeText("muskey://pair?host=studio.local&key=abc")
        app.buttons["Pair"].tap()
        XCTAssertTrue(app.staticTexts["paired"].appears(within: 4))
        XCTAssertEqual(app.staticTexts["paired"].label, "Paired with Studio Mac")
        shot("paired")
    }

    func testFailedPairingShowsRetry() {
        launch("songs", ["--fail=pair"])
        openSettings()
        app.buttons["settings-pair"].tap()
        let field = app.textFields["pairing-link"]
        XCTAssertTrue(field.appears(within: 4))
        field.tap()
        field.typeText("muskey://pair?key=abc")
        app.buttons["Pair"].tap()
        XCTAssertTrue(app.buttons["pair-retry"].appears(within: 4))
        XCTAssertEqual(app.buttons["pair-failure"].label, "Not reachable")
        shot("pair-failed")
    }

    func testPairingWithAnotherCodeSaysSo() {
        launch("songs", ["--fail=code"])
        openSettings()
        app.buttons["settings-pair"].tap()
        let field = app.textFields["pairing-link"]
        XCTAssertTrue(field.appears(within: 4))
        field.tap()
        field.typeText("https://example.com/menu")
        app.buttons["Pair"].tap()
        let failure = app.buttons["pair-failure"]
        XCTAssertTrue(failure.appears(within: 4))
        XCTAssertEqual(failure.label, "Not a pairing code")
        XCTAssertFalse(app.buttons["pair-retry"].exists)
        shot("pair-wrong-code")
        failure.tap()
        XCTAssertTrue(field.appears(within: 2))
        XCTAssertEqual(field.value as? String, "https://example.com/menu")
    }
}

/// The top shelf: the saved sessions and the albums put there stand behind the soft stop of the vinyl cabinet and
/// above the albums of the grid, and stay out of the orders.
final class SongsTopShelfTests: SongsFaceTestCase {
    /// The flow starts on the first album after the shelf. A fast swipe back from far stops there, and a slow drag back
    /// from there passes the stop to the albums of the shelf.
    func testTopShelfStandsBehindTheStop() {
        launch("library", ["--albums=40", "--album-order=random", "--top-shelf=Low Tide", "--session-albums"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        // Behind the stop: the two sessions and Low Tide.
        let first = flowValue()
        XCTAssertEqual(flowPlace(first)?.index, 4, first)
        XCTAssertFalse(first.hasPrefix("Low Tide"), first)
        shot("top-shelf-start")
        // To the last album and back in two fast swipes, the second of which stops on the first album after the shelf.
        point(0.5, 0.85).press(forDuration: 0.02, thenDragTo: point(0.5, 0.15), withVelocity: XCUIGestureVelocity(3000), thenHoldForDuration: 0)
        XCTAssertGreaterThan(flowPlace(flowValue())?.index ?? 0, 20)
        point(0.5, 0.15).press(forDuration: 0.02, thenDragTo: point(0.5, 0.85), withVelocity: XCUIGestureVelocity(3000), thenHoldForDuration: 0)
        XCTAssertEqual(flowPlace(flowValue())?.index, 4)
        // A slow drag back passes the stop, to the albums of the shelf.
        let start = point(0.78, 0.35)
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 150)), withVelocity: XCUIGestureVelocity(60),
                    thenHoldForDuration: 0.3)
        let back = flowValue()
        XCTAssertLessThan(flowPlace(back)?.index ?? 99, 4, back)
        shot("top-shelf-behind-the-stop")
    }

    /// The bottom shelf stands behind a stop after the last album. Fast swipes to the end stop on the last album, and a slow
    /// drag on from there passes the stop to the album of the shelf.
    func testBottomShelfStandsBehindTheStop() {
        launch("library", ["--albums=40", "--album-order=random", "--bottom-shelf=Low Tide"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        // Swipes until the flow stands on the last album. A swipe that begins there may pass the stop, so none follows.
        var end = flowValue()
        for _ in 0 ..< 4 {
            if let place = flowPlace(end), place.index >= place.count - 1 { break }
            point(0.5, 0.85).press(forDuration: 0.02, thenDragTo: point(0.5, 0.15), withVelocity: XCUIGestureVelocity(3000), thenHoldForDuration: 0)
            end = flowValue()
        }
        guard let place = flowPlace(end) else { return XCTFail(end) }
        XCTAssertEqual(place.index, place.count - 1, end)
        XCTAssertFalse(end.hasPrefix("Low Tide"), end)
        shot("bottom-shelf-end")
        // A slow drag on passes the stop, to the album of the shelf.
        let start = point(0.78, 0.65)
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -150)), withVelocity: XCUIGestureVelocity(60),
                    thenHoldForDuration: 0.3)
        let low = flowValue()
        XCTAssertTrue(low.hasPrefix("Low Tide"), low)
        XCTAssertEqual(flowPlace(low)?.index, place.count, low)
        shot("bottom-shelf-behind-the-stop")
    }

    /// In the grid, the top shelf is the first section, newest first, and More puts an album on it and takes it off.
    func testMoreMenuPutsAnAlbumOnTheTopShelf() {
        launch("library", ["--album-view=grid", "--album-order=random", "--session-albums"])
        // The two saved sessions are on the shelf, after the Recordings box on the same row.
        let heading = reveal(app.staticTexts["Top shelf"])
        let list = app.collectionViews.firstMatch
        let from = list.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.8))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -max(0, heading.frame.minY - 90))), withVelocity: .slow,
                   thenHoldForDuration: 0.3)
        let box = app.buttons["recordings-box"], newest = app.buttons["album-tile.Monday session"]
        XCTAssertTrue(poll(3) { box.isHittable && newest.isHittable })
        XCTAssertEqual(box.frame.minY, newest.frame.minY, accuracy: 2)
        XCTAssertLessThan(box.frame.minX, newest.frame.minX)
        shot("top-shelf-grid-top")
        openAlbum("Low Tide")
        reveal(app.buttons["album-more"]).tap()
        let add = app.buttons["Add to top shelf"]
        XCTAssertTrue(add.appears(within: 3))
        add.tap()
        // Newest first, so Low Tide comes before the sessions, on the row under the heading.
        let tile = app.buttons["album-tile.Low Tide"], monday = app.buttons["album-tile.Monday session"]
        XCTAssertTrue(poll(4) { tile.isHittable && monday.isHittable })
        XCTAssertEqual(tile.frame.minY, monday.frame.minY, accuracy: 2)
        XCTAssertLessThan(tile.frame.minX, monday.frame.minX)
        shot("top-shelf-grid")
        reveal(app.buttons["album-more"]).tap()
        let remove = app.buttons["Remove from top shelf"]
        XCTAssertTrue(remove.appears(within: 3))
        remove.tap()
        // Back among the albums, off the row of the sessions.
        XCTAssertTrue(poll(4) { tile.exists && !(monday.isHittable && abs(tile.frame.minY - monday.frame.minY) < 2) })
    }

    /// Add to bottom shelf moves an album under the last heading of the grid.
    func testMoreMenuPutsAnAlbumOnTheBottomShelf() {
        launch("songs")
        openAlbum("Quiet Engines")
        reveal(app.buttons["album-more"]).tap()
        let add = app.buttons["Add to bottom shelf"]
        XCTAssertTrue(add.appears(within: 3))
        shot("album-more-shelves")
        add.tap()
        let heading = reveal(app.staticTexts["bottom-shelf-heading"]), tile = app.buttons["album-tile.Quiet Engines"]
        XCTAssertTrue(poll(4) { heading.exists && tile.exists && tile.frame.minY > heading.frame.minY })
        shot("bottom-shelf-grid")
    }

    /// Recently added puts the album that came last first, after the shelf, and the order's pill names it.
    func testRecentlyAddedPutsTheNewestAlbumFirst() {
        launch("library", ["--albums=30", "--albums-added", "--album-order=added", "--session-albums"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        let first = flowValue()
        // The last of the made-up albums came last, and the two sessions on the shelf stand before it.
        XCTAssertTrue(first.hasPrefix("Afterglow 2,"), first)
        XCTAssertEqual(flowPlace(first)?.index, 3, first)
        shot("recently-added-cabinet")
        // The glass controls over the cabinet name the order, without the shuffle button.
        controls.tap()
        let order = app.buttons["albums-order"]
        XCTAssertTrue(order.appears(within: 3))
        XCTAssertEqual(order.value as? String, "Recently added")
        XCTAssertFalse(app.buttons["albums-shuffle"].exists)
        XCTAssertGreaterThan(order.frame.minX, 0)
        shot("recently-added-glass")
    }

    func testRecentlyAddedNamesItselfInTheGrid() {
        launch("library", ["--albums=30", "--albums-added", "--album-order=added", "--album-view=grid"])
        let order = reveal(app.buttons["albums-order"])
        XCTAssertEqual(order.value as? String, "Recently added")
        XCTAssertFalse(app.buttons["albums-shuffle"].exists)
        XCTAssertLessThan(order.frame.maxX, app.windows.firstMatch.frame.maxX)
        shot("recently-added-grid")
    }
}
