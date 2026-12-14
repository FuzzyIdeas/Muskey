import XCTest

/// Mark in the dock, the markers on the waveform, and New Recording from the Home Screen's quick action.
final class RecordingMarkersTests: RecordingTestCase {

    // The mock's first take is 1:42 long and the waveform shows 1:46.08 across its width, under a strip of 16 points
    // for the loop's tabs and the markers' numbers, out of 108.
    private static let span = 106.08

    /// A point on a marker's number, in the strip over the waveform's rows.
    private func numberPoint(_ seconds: Double) -> XCUICoordinate {
        element("rec-wave").coordinate(withNormalizedOffset: CGVector(dx: seconds / Self.span, dy: 8.0 / 108))
    }

    private func waveValue() -> String { (element("rec-wave").value as? String) ?? "" }

    private func wait(markers text: String, timeout: TimeInterval = 4, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if waveValue().contains(text) { return }
            pause(0.1)
        }
        XCTFail("rec-wave never had \(text): \(waveValue())", file: file, line: line)
    }

    func testMarkDropsMarkersWhileRecording() {
        launch(["--studio=recording", "--recording-screen"])
        let mark = app.buttons["rec-mark"]
        XCTAssertTrue(mark.appears(within: 5))
        XCTAssertTrue(mark.isEnabled)
        mark.tap()
        wait(markers: "1 marker")
        pause(0.6)
        mark.tap()
        wait(markers: "2 markers")
        shot("markers-recording")
    }

    func testMarkIsOffWhilePaused() {
        launch(["--studio=paused", "--recording-screen"])
        XCTAssertTrue(app.buttons["rec-mark"].appears(within: 5))
        XCTAssertFalse(app.buttons["rec-mark"].isEnabled)
        app.buttons["rec-play"].tap()
        XCTAssertTrue(poll(3) { self.app.buttons["rec-mark"].isEnabled }, "Mark works while the recording plays")
    }

    func testHoldOnAMarkerRemovesItAndUndoBringsItBack() {
        launch(["--studio=markers", "--recording-screen"])
        wait(markers: "3 markers")
        shot("markers-ticks")
        numberPoint(47.5).press(forDuration: 0.8)
        wait(markers: "2 markers")
        wait(for: "Marker removed", in: "rec-toast")
        app.buttons["rec-undo"].tap()
        wait(markers: "3 markers")
    }

    func testTapOnAMarkerMovesThePlayheadThere() {
        launch(["--studio=markers", "--recording-screen"])
        XCTAssertEqual(element("rec-time").label, "0:30")
        numberPoint(81).tap()
        wait(for: "1:21", in: "rec-time")
        XCTAssertTrue(waveValue().contains("3 markers"), waveValue())
    }

    func testQuickActionOpensTheScreenRecording() {
        app = XCUIApplication.mock(["--scenario=songs", "--quick-action=new-recording"])
        app.launch()
        XCTAssertTrue(element("rec-clock").appears(within: 8))
        wait(for: "Recording", in: "rec-status")
        XCTAssertEqual(app.buttons["rec-record"].label, "Pause")
        shot("quick-action-recording")
    }
}
