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

    /// The record and the backdrop show the cover of the playing song, and a playlist's songs have no row of an artist's
    /// albums under them.
    func testTheRecordShowsTheCoverOfEachSongOfAPlaylist() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("An upright iPad lists the songs in its own column") }
        launch("songs", ["--playlist-sync=off", "--mock-song-covers", "--album-view=grid"])
        openAlbum("Road Trip")
        let first = reveal(app.buttons["album.Open Road"])
        XCTAssertFalse(app.staticTexts["artist-albums-heading"].exists)
        first.tap()
        XCTAssertTrue(onPlayerFace())
        sleep(2)
        shot("playlist-record-first")
        backToSongs()
        reveal(app.buttons["album.Mile Marker"]).tap()
        XCTAssertTrue(onPlayerFace())
        sleep(2)
        shot("playlist-record-second")
    }

    /// A song of a playlist shows Playlist where the Release menu goes, as a value that can't be changed, and a song of
    /// an album keeps the menu.
    func testASongOfAPlaylistShowsPlaylistForItsRelease() {
        launch("songs", ["--playlist-sync=off", "--album-view=grid"])
        openAlbum("Road Trip")
        reveal(app.buttons["album.Open Road"]).press(forDuration: 0.8)
        let edit = app.buttons["Edit Song"]
        XCTAssertTrue(edit.appears(within: 3))
        edit.tap()
        let release = app.descendants(matching: .any)["album-shelf"]
        XCTAssertTrue(release.appears(within: 5))
        XCTAssertEqual(release.value as? String, "Playlist")
        XCTAssertFalse(app.buttons["album-shelf"].exists, "Playlist can't be changed, so it isn't a button")
        shot("playlist-release")
    }

    /// An album that isn't a playlist offers no Take Out of Playlist, in the menu or in the bar of Select, which has Add
    /// to Playlist and Move to Playlist.
    func testAnAlbumThatIsntAPlaylistHasNoTakeOut() {
        launch("songs", ["--playlist-sync=off", "--album-view=grid"])
        openAlbum("Low Tide")
        reveal(app.buttons["album.Northbound"]).press(forDuration: 0.8)
        XCTAssertTrue(app.buttons["Edit Song"].appears(within: 3))
        XCTAssertFalse(app.buttons["Take Out of Playlist"].exists)
        app.buttons["Select"].tap()
        XCTAssertTrue(app.staticTexts["select-count"].appears(within: 3))
        XCTAssertTrue(app.buttons["select-add"].exists)
        XCTAssertTrue(app.buttons["select-move"].exists)
        XCTAssertFalse(app.buttons["select-take-out"].exists)
        shot("playlist-select-not-playlist")
    }
}

/// Add to Playlist with a second playlist album (`--second-playlist`), and Select on the back of the riffle's front
/// cover and in the album's sheet.
final class PlaylistSongsAddTests: SongsFaceTestCase {
    /// The menu's Add to Playlist lists the other playlist. The self-tests check that the song's own album isn't offered,
    /// since its tile has the same label as a row of the menu would.
    func testAddToPlaylistListsTheOtherPlaylists() {
        launch("songs", ["--playlist-sync=off", "--second-playlist", "--album-view=grid"])
        openAlbum("Road Trip")
        reveal(app.buttons["album.Open Road"]).press(forDuration: 0.8)
        let add = app.buttons["Add to Playlist"]
        XCTAssertTrue(add.appears(within: 3))
        XCTAssertTrue(app.buttons["Move to Playlist"].exists)
        add.tap()
        XCTAssertTrue(app.buttons["Night Drive"].appears(within: 3))
        shot("playlist-add-menu")
    }

    /// Select on the back of the front cover shows the bar with its three actions.
    func testSelectOnTheBackOfTheCover() {
        launch("songs", ["--playlist-sync=off", "--second-playlist", "--album-order=random", "--album-seed=7", "--album-at=0:Road Trip"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        XCTAssertTrue(flowValue().hasPrefix("Road Trip"))
        point(0.25, 0.45).press(forDuration: 0.05, thenDragTo: point(0.85, 0.45), withVelocity: .fast, thenHoldForDuration: 0)
        waitForProbe("cover=back")
        let song = app.buttons["album.Open Road"]
        XCTAssertTrue(song.appears(within: 3))
        song.press(forDuration: 0.8)
        let select = app.buttons["Select"]
        XCTAssertTrue(select.appears(within: 3))
        select.tap()
        XCTAssertTrue(app.staticTexts["select-count"].appears(within: 3))
        XCTAssertTrue(app.buttons["select-take-out"].exists)
        XCTAssertTrue(app.buttons["select-add"].exists)
        XCTAssertTrue(app.buttons["select-move"].exists)
        shot("playlist-select-cover-back")
    }

    /// Select in the album's sheet, after a long press on the front sleeve.
    func testSelectInTheAlbumSheet() {
        launch("songs", ["--playlist-sync=off", "--second-playlist", "--album-order=random", "--album-seed=7", "--album-at=0:Road Trip"])
        XCTAssertTrue(sleeveFlow.appears(within: 4))
        frontSleeve.press(forDuration: 0.8)
        XCTAssertTrue(app.staticTexts["album-sheet-title"].appears(within: 3))
        let song = app.buttons["album.Mile Marker"]
        XCTAssertTrue(song.appears(within: 3))
        song.press(forDuration: 0.8)
        let select = app.buttons["Select"]
        XCTAssertTrue(select.appears(within: 3))
        select.tap()
        let count = app.staticTexts["select-count"]
        XCTAssertTrue(count.appears(within: 3))
        app.buttons["album.Open Road"].tap()
        XCTAssertTrue(poll(2) { count.label == "2 songs" })
        shot("playlist-select-sheet")
    }
}
