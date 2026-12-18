import XCTest

/// The long-press menu of a song in Road Trip, a mock album made from a YouTube playlist (`--playlist-sync`), and
/// Select with the bar that acts on the songs picked.
final class PlaylistSongsMenuTests: SongsFaceTestCase {
    func testSelectFromTheMenuPicksSongsForTheBar() {
        launch("songs", ["--playlist-sync=off", "--album-view=grid"])
        openAlbum("Road Trip")
        reveal(app.buttons["album.Open Road"]).press(forDuration: 0.8)
        XCTAssertTrue(app.buttons["Take Out of Playlist"].appears(within: 3), "Road Trip is a playlist")
        XCTAssertTrue(app.buttons["Edit Song"].exists)
        shot("playlist-song-menu")
        app.buttons["Select"].tap()
        let count = app.staticTexts["select-count"]
        XCTAssertTrue(count.appears(within: 3))
        XCTAssertEqual(count.label, "1 song")
        app.buttons["album.Gas Station Lights"].tap()
        XCTAssertTrue(poll(2) { count.label == "2 songs" }, "a tap picks a song instead of playing it")
        XCTAssertTrue(app.buttons["select-take-out"].exists)
        shot("playlist-select-bar")
        app.buttons["album.Open Road"].tap()
        XCTAssertTrue(poll(2) { count.label == "1 song" }, "a second tap unpicks it")
        app.buttons["select-done"].tap()
        XCTAssertTrue(poll(2) { !count.exists })
    }

    /// An album that isn't a playlist offers no Take Out of Playlist.
    func testAnAlbumThatIsntAPlaylistHasNoTakeOut() {
        launch("songs", ["--playlist-sync=off", "--album-view=grid"])
        openAlbum("Low Tide")
        reveal(app.buttons["album.Northbound"]).press(forDuration: 0.8)
        XCTAssertTrue(app.buttons["Edit Song"].appears(within: 3))
        XCTAssertFalse(app.buttons["Take Out of Playlist"].exists)
    }
}
