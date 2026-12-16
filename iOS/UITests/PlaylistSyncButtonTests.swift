import XCTest

/// Sync with Playlist on the page of Road Trip, a mock album made from a YouTube playlist (`--playlist-sync`).
final class PlaylistSyncButtonTests: SongsFaceTestCase {
    /// The More menu turns sync on, and the Sync button shows beside the artist.
    func testSyncWithPlaylistTurnsOnFromTheMoreMenu() {
        launch("songs", ["--playlist-sync=off", "--album-view=grid"])
        openAlbum("Road Trip")
        let more = reveal(app.buttons["album-more"])
        XCTAssertFalse(app.buttons["album-sync"].exists, "sync is off")
        more.tap()
        // A toggle in a menu shows as a button or a switch, and keeps its label but not always its identifier.
        let toggle = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'album-playlist-sync' OR label == 'Sync with Playlist'")).firstMatch
        XCTAssertTrue(toggle.appears(within: 3))
        shot("playlist-sync-menu")
        toggle.tap()
        XCTAssertTrue(app.buttons["album-sync"].appears(within: 5))
        shot("playlist-sync-turned-on")
    }

    /// The Sync button asks the Studio Mac to sync the album, and a pill says what the sync added.
    func testTheSyncButtonSaysWhatTheSyncAdded() {
        launch("songs", ["--playlist-sync", "--album-view=grid"])
        openAlbum("Road Trip")
        let sync = reveal(app.buttons["album-sync"])
        shot("playlist-sync-button")
        sync.tap()
        let toast = app.staticTexts["toast"]
        XCTAssertTrue(toast.appears(within: 10))
        XCTAssertEqual(toast.label, "Added 2 songs to “Road Trip”")
        shot("playlist-sync-added")
    }

    /// Without a Mac, the iPhone syncs the album, with the count of the new songs on the button while they download.
    func testTheIPhoneSyncsWithoutAMac() {
        #if !APPSTORE
            launch("songs", ["--playlist-sync", "--album-view=grid", "--no-mac"])
            openAlbum("Road Trip")
            reveal(app.buttons["album-sync"]).tap()
            XCTAssertTrue(poll(5) { (self.app.buttons["album-sync"].value as? String) == "1 of 2" })
            shot("playlist-sync-adding")
            let toast = app.staticTexts["toast"]
            XCTAssertTrue(toast.appears(within: 10))
            XCTAssertEqual(toast.label, "Added 2 songs to “Road Trip”")
        #endif
    }

    /// A check that failed turns the Sync button red, with Retry beside it and the ✕ that dismisses the failure.
    func testAFailedCheckShowsRetry() {
        launch("songs", ["--playlist-sync=failed", "--album-view=grid"])
        openAlbum("Road Trip")
        XCTAssertTrue(reveal(app.buttons["album-sync-retry"]).exists)
        shot("playlist-sync-failed")
        app.buttons["album-sync-dismiss"].tap()
        XCTAssertTrue(app.buttons["album-sync-retry"].disappears(within: 3))
        XCTAssertTrue(app.buttons["album-sync"].exists)
    }
}
