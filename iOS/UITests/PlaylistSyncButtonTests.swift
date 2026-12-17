import XCTest

/// Sync from YouTube Playlist on the page of Road Trip, a mock album made from a YouTube playlist (`--playlist-sync`).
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
            .matching(NSPredicate(format: "identifier == 'album-playlist-sync' OR label == 'Sync from YouTube Playlist'")).firstMatch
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

    /// A pasted playlist offers Sync from YouTube Playlist under its head, before Add Album and while its songs download.
    func testAPastedPlaylistOffersSyncWhileItDownloads() {
        #if !APPSTORE
            launch("songs", ["--album-holds"])
            paste("https://www.youtube.com/playlist?list=PLbackingtracks01")
            let toggle = app.descendants(matching: .any)["link-playlist-sync"]
            XCTAssertTrue(app.buttons["link-add-album"].appears(within: 6))
            shot("link-sync-before-add")
            XCTAssertTrue(toggle.exists, "the toggle under a playlist's head")
            app.buttons["link-add-album"].tap()
            XCTAssertTrue(app.descendants(matching: .any)["link-album-progress"].appears(within: 3))
            Thread.sleep(forTimeInterval: 1)
            shot("link-sync-while-adding")
            XCTAssertTrue(toggle.exists, "the toggle while the songs download")
        #endif
    }

    /// The link's toggle turns sync on for an album that an earlier add made of the playlist, as its More menu does.
    func testThePastedPlaylistTurnsOnSyncForItsAlbum() {
        #if !APPSTORE
            launch("songs", ["--playlist-sync=off", "--album-view=grid"])
            paste("https://www.youtube.com/playlist?list=PLroadtripexample01")
            let toggle = app.switches["link-playlist-sync"]
            XCTAssertTrue(toggle.appears(within: 6))
            XCTAssertEqual(toggle.value as? String, "0")
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            XCTAssertTrue(poll(3) { (toggle.value as? String) == "1" })
            shot("link-sync-turned-on")
            app.buttons["search-close"].tap()
            openAlbum("Road Trip")
            XCTAssertTrue(reveal(app.buttons["album-sync"]).exists, "the album syncs")
        #endif
    }
}
