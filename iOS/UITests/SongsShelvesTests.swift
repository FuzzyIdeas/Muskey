import XCTest

/// Singles and Live in the songs face, and Full Album on an album made of songs downloaded one at a time.
final class SongsShelvesTests: SongsFaceTestCase {
    func testSinglesLiveAndFullAlbum() {
        launch("songs", ["--shelves", "--album-view=grid"])
        XCTAssertTrue(reveal(app.buttons["album-tile.Singles"]).exists)
        XCTAssertTrue(reveal(app.buttons["album-tile.Live"]).exists)
        XCTAssertFalse(app.buttons["album-tile.Harbour Song"].exists, "a single song's album is in Singles")
        XCTAssertFalse(app.buttons["album-tile.iPhone"].exists, "songs without an album are in Singles")
        XCTAssertFalse(app.buttons["album-tile.Bright Coast"].exists, "the only song of an album is in Singles, also numbered")
        XCTAssertTrue(reveal(app.buttons["album-tile.Lantern Days"]).exists, "an album of one song marked Album stays an album")
        shot("shelves-grid")

        openAlbum("Singles")
        XCTAssertTrue(reveal(app.buttons["album-queue"]).exists)
        XCTAssertFalse(app.buttons["album-full"].exists, "Singles has no Full Album")
        shot("shelves-singles")
        app.collectionViews.firstMatch.swipeDown(velocity: .fast)

        openAlbum("Open Water")
        #if APPSTORE
            XCTAssertTrue(reveal(app.buttons["album-queue"]).exists)
            XCTAssertFalse(app.buttons["album-full"].exists, "no Full Album")
        #else
        let full = reveal(app.buttons["album-full"])
        XCTAssertTrue(full.exists)
        shot("shelves-full-album")
        full.tap()
        // The search finds a playlist that holds none of Open Water's songs, and then Open Water, which the iPhone adds
        // although the Studio Mac answers, since the Mac would download the four songs again.
        let place = app.descendants(matching: .any)["link-album-place"]
        XCTAssertTrue(place.appears(within: 10))
        XCTAssertTrue(place.label.hasPrefix("On this iPhone"), place.label)
        shot("shelves-full-album-found")
        // Once the add ends, the search closes and the songs face shows the added album. The songs that it added
        // have stopped moving the albums by then.
        XCTAssertTrue(place.disappears(within: 20))
        XCTAssertTrue(app.buttons["search-close"].disappears(within: 5))
        // The songs of the album take their track numbers from the album that was found, so Full Album hides.
        openAlbum("Open Water")
        XCTAssertTrue(reveal(app.buttons["album-queue"]).exists)
        XCTAssertTrue(reveal(app.staticTexts["Breakwater"]).exists, "Open Water is the album that opened")
        XCTAssertFalse(app.buttons["album-full"].exists)
        shot("shelves-full-album-numbered")
        #endif
    }

    /// The sheet of an album ends with the artist's other albums, and a tap on one shows its songs in the same sheet.
    func testTheSheetOfAnAlbumLeadsToTheArtistsOtherAlbums() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("An upright iPad shows the artist's albums beside the cover flow") }
        launch("songs", ["--shelves", "--mock-song-covers", "--album-view=cabinet", "--album-order=alphabetical"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        var other = app.buttons["none"]
        // The first albums may be an artist's only one, which has no row.
        for _ in 0 ..< 5 {
            frontSleeve.press(forDuration: 0.8)
            XCTAssertTrue(app.staticTexts["album-sheet-title"].appears(within: 3))
            app.collectionViews.firstMatch.swipeUp(velocity: .fast)
            app.collectionViews.firstMatch.swipeUp(velocity: .fast)
            other = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'artist-album.'")).firstMatch
            if other.appears(within: 1) { break }
            app.collectionViews.firstMatch.swipeDown(velocity: .fast)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).tap()
            sleep(1)
            sleeveFlow.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(other.exists)
        shot("artist-albums-row")
        let name = other.label
        other.tap()
        let title = app.staticTexts["album-sheet-title"]
        XCTAssertTrue(poll(4) { title.exists && title.label == name }, "\(title.label) in place of \(name)")
        shot("artist-albums-opened")
    }

    /// In the grid, the row stands under the open album's songs.
    func testTheGridShowsTheArtistsOtherAlbumsUnderTheSongs() {
        launch("songs", ["--shelves", "--mock-song-covers", "--album-view=grid"])
        openAlbum("Singles")
        let other = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'artist-album.'")).firstMatch
        XCTAssertTrue(reveal(other).exists)
        sleep(1)
        shot("artist-albums-grid")
    }

    /// Singles and Live without cover art show the artist's pictures, a different one on each when there are two.
    func testShelvesWithoutCoversShowTheArtistPicture() {
        launch("songs", ["--shelves", "--album-view=grid", "--artist-pictures"])
        XCTAssertTrue(reveal(app.buttons["album-tile.Singles"]).exists)
        XCTAssertTrue(reveal(app.buttons["album-tile.Live"]).exists)
        sleep(1)
        shot("shelves-artist-pictures")
    }

    /// Singles shows the cover of any of its songs, or an image of its own, which leaves the songs' covers alone.
    func testCoverOfSinglesIsPickedAmongItsSongsOrFromAnImage() {
        launch("songs", ["--shelves", "--mock-song-covers", "--album-view=grid"])
        openAlbum("Singles")
        reveal(app.buttons["album-more"]).tap()
        let edit = app.buttons["Edit Album"]
        XCTAssertTrue(edit.appears(within: 3))
        edit.tap()
        let tile = app.buttons["tag-cover"]
        XCTAssertTrue(tile.appears(within: 5))
        XCTAssertTrue(poll(5) { tile.label == "Album cover" }, "the covers were read: \(tile.label)")
        shot("shelf-cover-sheet")
        tile.tap()
        XCTAssertTrue(app.staticTexts["Current cover"].appears(within: 5), "the picker opens on the cover that Singles shows")
        app.descendants(matching: .any)["sleeve-flow"].firstMatch.swipeUp(velocity: .slow)
        let use = app.buttons["album-cover-use"]
        XCTAssertTrue(use.appears(within: 5))
        sleep(1)
        shot("shelf-cover-picker")
        use.tap()
        XCTAssertTrue(use.disappears(within: 4))
        app.buttons["tag-save"].tap()
        XCTAssertTrue(app.buttons["tag-undo"].appears(within: 5))
        sleep(1)
        shot("shelf-cover-saved")

        UIPasteboard.general.image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 400)).image { context in
            UIColor.brown.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 100, y: 100, width: 200, height: 200))
        }
        tile.tap()
        app.buttons["album-cover-images"].tap()
        let paste = app.buttons["Paste Image"]
        XCTAssertTrue(paste.appears(within: 3))
        paste.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        XCTAssertTrue(poll(5) { self.app.buttons["tag-save"].isHittable && self.app.buttons["tag-save"].isEnabled }, "the image waits for Save")
        app.buttons["tag-save"].tap()
        XCTAssertTrue(poll(5) { !self.app.buttons["tag-save"].isEnabled })
        sleep(1)
        shot("shelf-picture-saved")
        app.buttons["tag-close"].tap()
        sleep(1)
        shot("shelf-picture-album")
    }

    /// The Edit sheet of an album of one song has Single, Live and Album in the menu at the end of its Album field, and
    /// Single moves the song to Singles.
    func testAlbumOfOneSongMovesToSingles() {
        launch("songs", ["--shelves", "--album-view=grid"])
        openAlbum("Lantern Days")
        let more = reveal(app.buttons["album-more"])
        XCTAssertTrue(more.exists)
        more.tap()
        let edit = app.buttons["Edit Album"]
        XCTAssertTrue(edit.appears(within: 3))
        edit.tap()
        let menu = app.buttons["album-shelf"]
        XCTAssertTrue(menu.appears(within: 5))
        XCTAssertEqual(menu.value as? String, "Album", "the song's mark")
        shot("shelves-release-album")
        menu.tap()
        let single = app.buttons["Single"]
        XCTAssertTrue(single.appears(within: 3))
        shot("shelves-release-menu")
        single.tap()
        XCTAssertTrue(poll(3) { (menu.value as? String) == "Single" })
        shot("shelves-release-single")
        app.buttons["tag-save"].tap()
        XCTAssertTrue(app.buttons["tag-undo"].appears(within: 5))
        app.buttons["tag-close"].tap()
        XCTAssertTrue(menu.disappears(within: 4))
        app.collectionViews.firstMatch.swipeDown(velocity: .fast)
        XCTAssertTrue(poll(5) { !self.app.buttons["album-tile.Lantern Days"].exists }, "the song left its album for Singles")
        openAlbum("Singles")
        XCTAssertTrue(reveal(app.staticTexts["Kept Light"]).exists)
    }

    #if !APPSTORE
    func testFullAlbumThatFindsNothing() {
        launch("songs", ["--shelves", "--album-view=grid", "--fail=phone-search"])
        openAlbum("Open Water")
        reveal(app.buttons["album-full"]).tap()
        XCTAssertTrue(app.descendants(matching: .any)["control-failure"].appears(within: 5))
        XCTAssertEqual(app.descendants(matching: .any)["control-failure"].label, "Album not found")
        shot("shelves-full-album-not-found")
        app.buttons["control-dismiss"].tap()
        XCTAssertTrue(app.buttons["album-full"].appears(within: 3))
    }
    #endif

    /// Full Album fits beside Queue and More in the heading of an album whose songs have no keys, since Analyze songs
    /// waits in the More menu under Edit Album, and the artist's name keeps the width that it has in the heading of
    /// Singles.
    func testFullAlbumBesideAnalyze() {
        launch("songs", ["--shelves", "--album-view=grid", "--keys-missing"])
        openAlbum("Singles")
        let artist = app.buttons["artist-play.Ada Vale"].firstMatch
        XCTAssertTrue(reveal(artist).exists)
        let width = artist.frame.width

        openAlbum("Open Water")
        #if APPSTORE
            let queue = reveal(app.buttons["album-queue"])
            XCTAssertFalse(app.buttons["album-full"].exists)
            XCTAssertFalse(app.buttons["analyze"].exists)
            XCTAssertTrue(queue.isHittable)
        #else
        let full = reveal(app.buttons["album-full"])
        let queue = app.buttons["album-queue"]
        XCTAssertFalse(app.buttons["analyze"].exists)
        XCTAssertTrue(full.isHittable && queue.isHittable)
        XCTAssertLessThan(full.frame.maxX, queue.frame.minX)
        #endif
        XCTAssertLessThan(app.buttons["album-more"].frame.maxX, app.windows.firstMatch.frame.maxX)
        XCTAssertEqual(app.buttons["artist-play.Ada Vale"].firstMatch.frame.width, width, accuracy: 1)
        shot("shelves-full-album-analyze")

        app.buttons["album-more"].tap()
        let edit = app.buttons["Edit Album"]
        XCTAssertTrue(edit.appears(within: 3))
        let analyze = app.buttons["Analyze songs"]
        XCTAssertTrue(analyze.exists)
        XCTAssertLessThan(edit.frame.minY, analyze.frame.minY)
        XCTAssertLessThan(analyze.frame.minY, app.buttons["Hide Album"].frame.minY)
        shot("shelves-full-album-more")
    }
}
