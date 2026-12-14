import notify
import XCTest

/// Record on the songs face while CarPlay is connected: the button is dimmed and opens nothing, and a recording screen
/// that is open closes. The mock app takes CarPlay's connect and disconnect as Darwin notifications.
final class SongsCarPlayRecordTests: SongsFaceTestCase {
    private func car(_ command: String) {
        notify_post("com.lowtechguys.Muskey.test.carplay.\(command)")
    }

    private var recordingScreen: XCUIElement { app.descendants(matching: .any)["rec-clock"] }

    /// Record in the glass controls, which open when they are closed.
    private var record: XCUIElement {
        let record = app.buttons["songs-record"]
        if !record.exists { openControls() }
        XCTAssertTrue(record.appears(within: 3))
        return record
    }

    func testRecordIsDisabledWhileCarPlayIsConnected() {
        launch("songs")
        XCTAssertTrue(record.isEnabled)

        car("connect")
        XCTAssertTrue(poll(5) { !self.record.isEnabled }, "Record still takes a tap with CarPlay connected")
        shot("record-carplay")
        record.tap()
        XCTAssertFalse(recordingScreen.appears(within: 2), "a tap opened the recording screen")
        record.press(forDuration: 0.8)
        XCTAssertFalse(recordingScreen.appears(within: 2), "a long press opened the recordings")

        car("disconnect")
        XCTAssertTrue(poll(5) { self.record.isEnabled }, "Record stays dimmed after CarPlay disconnected")
        record.tap()
        XCTAssertTrue(recordingScreen.appears(within: 5))
    }

    func testCarPlayClosesTheRecordingScreen() {
        app = XCUIApplication.mock(["--scenario=songs", "--studio=paused", "--recording-screen"])
        app.launch()
        XCTAssertTrue(recordingScreen.appears(within: 8))

        car("connect")
        XCTAssertTrue(recordingScreen.disappears(within: 5), "the recording screen stayed open with CarPlay connected")
        // The screen closes onto the face that was under it, which can be the player's.
        if poll(3, { self.songsFaceUp || self.songsButtonHittable }), !songsFaceUp { app.buttons["Songs"].tap() }
        XCTAssertTrue(poll(5) { self.songsFaceUp }, "the songs face shows again")
        XCTAssertFalse(record.isEnabled)
        car("disconnect")
        XCTAssertTrue(poll(5) { self.record.isEnabled })
    }
}
