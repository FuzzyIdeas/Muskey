import XCTest

/// Open in library, from the ↗ menu of Now Playing and from the menus of a long press: the songs face shows the album, and
/// its list shows the song.
final class OpenInLibraryTests: SongsFaceTestCase {
    /// The first row named Library in the open ↗ menu, which is the song's, or the row of another section.
    private func library(_ index: Int = 0) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label == 'Library'")).element(boundBy: index) }

    func testTheArrowMenuOfNowPlaying() throws {
        launch("songs", ["--album-view=grid"])
        try turnToPlayer()
        app.buttons["open-in"].firstMatch.tap()
        XCTAssertTrue(library().appears(within: 3))
        shot("open-in-library-arrow")
        library().tap()
        let title = playing
        waitForProbe("open=\(album)")
        XCTAssertTrue(app.buttons["album.\(title)"].appears(within: 4))
        XCTAssertTrue(poll(3) { self.inSight(title) }, "the song is in sight in its album")
        shot("open-in-library-grid")
    }

    /// Over the vinyl cabinet, the album comes to the front and its songs open over it.
    func testTheArrowMenuOverTheVinylCabinet() throws {
        launch("songs", ["--album-view=cabinet"])
        try turnToPlayer()
        app.buttons["open-in"].firstMatch.tap()
        XCTAssertTrue(library().appears(within: 3))
        library().tap()
        let title = playing
        XCTAssertTrue(app.descendants(matching: .any)["album-sheet"].appears(within: 5) || app.buttons["album.\(title)"].appears(within: 3))
        XCTAssertTrue(poll(3) { self.inSight(title) })
        shot("open-in-library-cabinet")
        waitForProbe("front=\(album)")
    }

    func testTheMenusOfALongPress() {
        // A song far down a long album, which its list scrolls to.
        launch("songs", ["--album-view=grid", "--many-songs"])
        let search = openSearch()
        search.tap()
        search.typeText("song 90")
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'search.'")).firstMatch
        XCTAssertTrue(row.appears(within: 4))
        let title = String(row.identifier.dropFirst(7))
        row.press(forDuration: 0.8)
        let open = app.buttons["Open in library"]
        XCTAssertTrue(open.appears(within: 3))
        shot("open-in-library-press")
        open.tap()
        // A submenu of the album and the artist.
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Low Tide' AND label CONTAINS 'Album'")).firstMatch
        XCTAssertTrue(first.appears(within: 3))
        shot("open-in-library-submenu")
        first.tap()
        XCTAssertTrue(poll(6) { self.inSight(title) })
        sleep(1)
        shot("open-in-library-search")
    }

    private var playing = "", album = ""

    /// The row of a song in its album's list is on the screen, clear of its edges.
    private func inSight(_ title: String) -> Bool {
        let row = app.buttons["album.\(title)"]
        return row.exists && app.windows.firstMatch.frame.insetBy(dx: 0, dy: 80).contains(CGPoint(x: row.frame.midX, y: row.frame.midY))
    }

    /// Turns to Now Playing, and keeps the title and the album of the song that plays.
    private func turnToPlayer() throws {
        playing = probe.components(separatedBy: "|").first?.replacingOccurrences(of: "song=", with: "") ?? ""
        album = "Low Tide"
        let mini = app.buttons["miniPlayer"]
        guard mini.appears(within: 3) else { throw XCTSkip("An upright iPad window has its own player") }
        mini.tap()
        XCTAssertTrue(app.buttons["open-in"].appears(within: 4))
        sleep(1)
    }
}
