import XCTest

/// A pasted link to an audio file shows its song and downloads it on the iPhone, and every other link is searched as
/// text.
final class SongsAudioLinkTests: SongsFaceTestCase {
    private let audioLink = "https://songs.example/music/Lighthouse%20Keeper.mp3"

    func testPastedAudioLinkDownloadsAndPlays() {
        launch("songs")
        paste(audioLink)
        let song = app.buttons["link-song"]
        XCTAssertTrue(song.appears(within: 6))
        XCTAssertTrue(song.label.contains("Lighthouse Keeper"), song.label)
        XCTAssertTrue(song.isEnabled)
        XCTAssertFalse(app.buttons["link-pair"].exists)
        XCTAssertFalse(app.buttons["link-add-album"].exists)
        shot("audio-link-song")
        song.tap()
        XCTAssertTrue(app.descendants(matching: .any)["link-progress"].appears(within: 3))
        XCTAssertTrue(onPlayerFace(), "the song plays once it downloads")
        backToSongs()
        waitForProbe("song=Lighthouse Keeper|context=single")
    }

    /// The iPhone downloads the link while a paired Mac answers.
    func testAudioLinkDownloadsOnTheiPhoneWithAMacPaired() {
        launch("songs", ["--link-reading"])
        paste(audioLink)
        let row = app.buttons["link-row"]
        XCTAssertTrue(row.appears(within: 3))
        XCTAssertTrue(waitForLabel(row, "Download on iPhone"), row.label)
        row.tap()
        XCTAssertTrue(onPlayerFace())
        backToSongs()
        waitForProbe("song=Lighthouse Keeper|context=single")
    }

    func testAudioLinkDownloadFailureRetries() {
        launch("songs", ["--fail=phone-once"])
        paste(audioLink)
        let song = app.buttons["link-song"]
        XCTAssertTrue(song.appears(within: 6))
        song.tap()
        XCTAssertTrue(app.buttons["Retry"].appears(within: 8))
        XCTAssertTrue(waitForLabel(song, "Download failed"), song.label)
        app.buttons["Retry"].tap()
        XCTAssertTrue(onPlayerFace(), "the second download plays")
        backToSongs()
        waitForProbe("song=Lighthouse Keeper|context=single")
    }

    /// A read that fails turns the row red, with Retry and an ✕.
    func testAudioLinkReadFailureShowsRetry() {
        launch("songs", ["--fail=phone-details"])
        paste(audioLink)
        let row = app.buttons["link-row"]
        XCTAssertTrue(app.buttons["Retry"].appears(within: 6))
        XCTAssertTrue(waitForLabel(row, "Not reachable"), row.label)
        app.buttons["Dismiss"].tap()
        XCTAssertFalse(app.buttons["Retry"].exists)
        XCTAssertTrue(row.isEnabled)
    }

    func testYouTubeLinkIsSearchedAsText() {
        launch("songs")
        paste("https://www.youtube.com/watch?v=abc")
        XCTAssertTrue(app.staticTexts["No songs, albums or artists match"].appears(within: 4))
        // A link would be read within a second, so its row has had the time to show.
        XCTAssertFalse(app.buttons["link-song"].appears(within: 2))
        XCTAssertFalse(app.buttons["link-row"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["link-reading"].exists)
    }

    func testSpotifyPlaylistIsSearchedAsText() {
        launch("songs")
        paste("https://open.spotify.com/playlist/abc")
        XCTAssertTrue(app.staticTexts["No songs, albums or artists match"].appears(within: 4))
        XCTAssertFalse(app.descendants(matching: .any)["link-list"].appears(within: 2))
        XCTAssertFalse(app.buttons["link-play-all"].exists)
        XCTAssertFalse(app.buttons["link-row"].exists)
    }
}
