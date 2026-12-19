import XCTest

/// The library sync in the songs face's pill (`--sync-activity`): a tap opens it in place with Pause and Settings, and
/// Pause holds the sync until Resume, in the pill and in Settings.
final class SyncPillTests: SongsFaceTestCase {
    func testATapOpensTheSyncInPlaceAndPauseHoldsIt() {
        launch("songs", ["--sync-activity"])
        let pill = app.buttons["work-sync"]
        XCTAssertTrue(pill.appears(within: 10))
        XCTAssertTrue(pill.label.hasPrefix("Syncing library"), pill.label)
        pill.tap()
        XCTAssertTrue(app.otherElements["sync-card"].appears(within: 3), "a tap opens the sync in place")
        XCTAssertFalse(app.buttons["settings-pair"].exists, "a tap doesn't open Settings")
        shot("sync-card")

        app.buttons["sync-card-pause"].tap()
        XCTAssertTrue(app.buttons["sync-card-resume"].appears(within: 3))
        XCTAssertTrue(poll(3) { (pill.value as? String)?.hasPrefix("Paused") == true }, "the pill says the sync is paused")
        shot("sync-card-paused")

        app.buttons["sync-card-settings"].tap()
        XCTAssertTrue(app.buttons["settings-mac-sync-resume"].appears(within: 5), "Settings offers Resume while paused")
        app.buttons["settings-mac-sync-resume"].tap()
        XCTAssertTrue(app.buttons["settings-mac-sync-resume"].disappears(within: 5))
    }
}
