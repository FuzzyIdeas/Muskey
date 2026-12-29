import XCTest

/// The recording screen with the mock studio: Record on the songs face, the dock's transport, lanes and takes, Done
/// and the list of recordings on the back of the field. `--studio=<state>` starts the mock in a state, and the
/// `--recording-*` flags open the screen without a tap.
///
/// The tests are split into classes by the part of the screen that they cover, since parallel testing gives each
/// simulator a whole class at a time. The helpers live in this base class, which has no tests of its own.
class RecordingTestCase: XCTestCase {
    var app: XCUIApplication!

    /// The name field of the session view, which wraps a long name onto a second line.
    var sessionName: XCUIElement { app.descendants(matching: .any).matching(identifier: "session-name").firstMatch }

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: Helpers

    /// Launches on the songs face, or straight on the recording screen when `extra` has a `--recording-*` flag.
    func launch(_ extra: [String] = []) {
        app = XCUIApplication.mock(["--scenario=songs"] + extra)
        app.launch()
        if extra.contains(where: { $0.hasPrefix("--recording-") }) {
            // The Record button shows on every recording screen, also before anything is recorded.
            XCTAssertTrue(app.buttons["rec-record"].appears(within: 8))
            return
        }
        let controls = app.buttons["songs-controls"]
        XCTAssertTrue(controls.appears(within: 8))
        // Right after launch the glass button can exist before it takes a touch, so the Songs button is only tapped
        // once the player face shows.
        let songs = app.buttons["Songs"]
        if poll(3, { controls.takesTouch || songs.takesTouch }), !controls.takesTouch {
            songs.tap()
            _ = poll(3) { controls.takesTouch }
        }
    }

    /// Record, in the glass controls at the bottom right of the songs face.
    var record: XCUIElement {
        let record = app.buttons["songs-record"]
        if !record.exists {
            app.buttons["songs-controls"].tap()
            XCTAssertTrue(record.appears(within: 3))
        }
        return record
    }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }

    var status: String { element("rec-status").label }

    func wait(for text: String, in identifier: String, timeout: TimeInterval = 5,
                      file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let item = element(identifier)
            if item.exists, item.label.contains(text) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("\(identifier) never read \(text): \(element(identifier).exists ? element(identifier).label : "missing")",
                file: file, line: line)
    }

    func waitUntilGone(_ item: XCUIElement, timeout: TimeInterval = 4, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        var last: CGRect?
        while Date() < deadline {
            // Mid-turn, an element has no point to tap and asking whether it is hittable fails the test. An element that
            // went away since the last query fails it when its frame is read, so the frame comes from a snapshot. A
            // snapshot of an element that is gone waits two seconds for it first, and `exists` answers at once.
            guard item.exists, let frame = (try? item.snapshot())?.frame else { return }
            // XCTest asks for the hit point at the frame's centre, so an element whose centre has left the window
            // counts as gone before `isHittable` is asked.
            if frame.isEmpty || !app.windows.firstMatch.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) { return }
            // An element that slides away with a closing sheet has no point to tap either, so `isHittable` is asked
            // only once the element stood still for a tenth of a second.
            if frame == last, !item.isHittable { return }
            last = frame
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("\(item) is still on screen", file: file, line: line)
    }

    func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Shows the session view's controls, and says whether they sit in the iPad's column. On an iPad held upright the
    /// sidebar button opens the column; on an iPhone the controls are the toolbar's sheets.
    @discardableResult
    func showSessionControls() -> Bool {
        XCTAssertTrue(sessionName.appears(within: 4))
        let sidebar = app.buttons["session-inspector"]
        if sidebar.exists, !sidebar.isSelected { sidebar.tap() }
        return sidebar.exists || element("session-inspector-column").exists
    }

    /// Opens a group of the session view's controls: the toolbar button `id` opens its sheet on an iPhone, and on an
    /// iPad the group is already open in the column.
    func openSessionGroup(_ id: String) {
        if !showSessionControls() { app.buttons[id].tap() }
    }
}

// MARK: Opening and the transport

/// Opening the screen, the dock's transport, and Done.
final class RecordingTransportTests: RecordingTestCase {

    func testRecordOpensScreenAndClockRuns() {
        launch()
        record.tap()
        XCTAssertTrue(element("rec-clock").appears(within: 5))
        wait(for: "Recording", in: "rec-status")
        let first = element("rec-clock").label
        pause(1.2)
        XCTAssertNotEqual(element("rec-clock").label, first, "the clock didn't move")
        XCTAssertEqual(app.buttons["rec-record"].label, "Pause")
        shot("recording")
    }

    func testPauseAndRecordAgain() {
        launch()
        record.tap()
        wait(for: "Recording", in: "rec-status")
        pause(1)
        app.buttons["rec-record"].tap()
        wait(for: "Paused", in: "rec-status")
        let paused = element("rec-clock").label
        pause(0.8)
        XCTAssertEqual(element("rec-clock").label, paused, "the clock moved while paused")
        XCTAssertTrue(app.buttons["rec-play"].isEnabled)
        XCTAssertTrue(app.buttons["rec-stop"].isEnabled)
        app.buttons["rec-record"].tap()
        wait(for: "Recording", in: "rec-status")
        pause(0.8)
        XCTAssertNotEqual(element("rec-clock").label, paused)
    }

    func testDiscardPillClosesScreen() {
        launch()
        record.tap()
        wait(for: "Recording", in: "rec-status")
        pause(0.8)
        app.buttons["rec-cancel"].tap()
        XCTAssertTrue(app.buttons["rec-discard"].appears(within: 2))
        shot("discard")
        // The screen stays while the pill shows.
        XCTAssertTrue(element("rec-clock").exists)
        app.buttons["rec-discard"].tap()
        waitUntilGone(element("rec-clock"))
        XCTAssertTrue(app.buttons["songs-controls"].appears(within: 3))
    }

    func testCancelClosesAtOnceWithoutChanges() {
        launch(["--studio=paused", "--recording-screen"])
        app.buttons["rec-cancel"].tap()
        waitUntilGone(element("rec-clock"))
        XCTAssertFalse(app.buttons["rec-discard"].exists)
    }

    // MARK: Session view after Stop

    func testStopNameSaveShowsTheAlbum() {
        launch()
        record.tap()
        wait(for: "Recording", in: "rec-status")
        pause(1.5)
        // Stop opens the session view, where the recording is named and saved.
        app.buttons["rec-stop"].tap()
        let name = sessionName
        XCTAssertTrue(name.appears(within: 4))
        XCTAssertTrue(app.buttons["session-save"].exists)
        shot("stop-session")
        // A tap at the end of the name's last line, so the deletes clear all of it: a tap in its middle puts the cursor there.
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.92)).tap()
        let old = (name.value as? String) ?? ""
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count + 2))
        name.typeText("Hallway take")
        // Save opens the Save sheet with the name, the sleeves and the tracks; its Save writes the recording and the
        // album, and the Session screen stays under it.
        app.buttons["session-save"].tap()
        let go = app.buttons["export-go"]
        XCTAssertTrue(go.appears(within: 4))
        XCTAssertEqual(app.textFields["export-name"].value as? String, "Hallway take")
        go.tap()
        // Show album after an album was written, Saved when the short recording has no music track to write.
        let done = expectation(for: NSPredicate(format: "label == 'Show album' OR label == 'Saved'"), evaluatedWith: go)
        wait(for: [done], timeout: 8)
        shot("saved")
        app.buttons["export-close"].tap()
        XCTAssertTrue(sessionName.appears(within: 3))
    }

    func testShareSheetOpensFromSession() {
        launch(["--studio=paused", "--recording-session"])
        let share = app.buttons["session-share"]
        XCTAssertTrue(share.appears(within: 4))
        share.tap()
        let go = app.buttons["share-go"]
        XCTAssertTrue(go.appears(within: 3))
        XCTAssertTrue(element("share-format").exists)
        // MP3 192 kbps is picked at first, with AAC 160 kbps beside it, and the button shows the length and the size.
        let mp3 = app.buttons["share-format-mp3"], aac = app.buttons["share-format-aac"]
        XCTAssertTrue(mp3.exists)
        XCTAssertTrue(aac.exists)
        XCTAssertTrue(mp3.isSelected)
        // The length and the size are in a pill inside the button, which reads them as part of its label.
        XCTAssertTrue(go.label.contains(" MB"), go.label)
        shot("share-sheet")

        // A tap on a row's name unticks it, and a second tap ticks it again.
        let row = app.buttons["share-row-0"]
        XCTAssertTrue(row.exists)
        let ticked = row.isSelected
        row.tap()
        XCTAssertTrue(poll(2) { row.isSelected != ticked })
        row.tap()
        XCTAssertTrue(poll(2) { row.isSelected == ticked })
        // A tap on its waveform plays the track, and a second tap pauses it.
        let wave = app.buttons["share-wave-0"]
        wave.tap()
        XCTAssertTrue(poll(2) { wave.label.hasPrefix("Pause") }, wave.label)
        wave.tap()
        XCTAssertTrue(poll(2) { wave.label.hasPrefix("Play") }, wave.label)

        // Two ticked tracks or more offer one joined file or one file per track.
        if app.buttons["share-joined"].exists {
            XCTAssertTrue(app.buttons["share-joined"].isSelected)
            app.buttons["share-separate"].tap()
            XCTAssertTrue(poll(2) { self.app.buttons["share-separate"].isSelected })
        }

        aac.tap()
        XCTAssertTrue(poll(2) { aac.isSelected && !mp3.isSelected })
        // Other formats opens the codec and the bitrate. A lossless format shows as a third choice and has no bitrate.
        app.buttons["share-format-more"].tap()
        let codec = app.segmentedControls["share-codec"]
        XCTAssertTrue(codec.appears(within: 2))
        XCTAssertTrue(element("share-bitrate").exists)
        codec.buttons["ALAC"].tap()
        let other = app.buttons["share-format-other"]
        XCTAssertTrue(other.appears(within: 2))
        XCTAssertTrue(other.isSelected)
        XCTAssertFalse(aac.isSelected)
        XCTAssertTrue(element("share-bitrate").disappears(within: 2))
        shot("share-sheet-other-format")
        // Back on MP3 at the bitrate it had, the large choice is picked again and the third one goes.
        codec.buttons["MP3"].tap()
        XCTAssertTrue(other.disappears(within: 2))
        XCTAssertTrue(poll(2) { mp3.isSelected })

        app.buttons["share-close"].tap()
        waitUntilGone(go)
    }

    func testStopThenDiscardClosesTheScreen() {
        launch()
        record.tap()
        wait(for: "Recording", in: "rec-status")
        pause(1.5)
        app.buttons["rec-stop"].tap()
        // The trash at the left of the play row asks first, then deletes the recording and closes the recording screen.
        let trash = app.buttons["session-discard"]
        XCTAssertTrue(trash.appears(within: 4))
        trash.tap()
        let confirm = app.alerts.buttons["Delete Recording"].firstMatch
        XCTAssertTrue(confirm.appears(within: 2))
        shot("stop-session-delete")
        confirm.tap()
        waitUntilGone(sessionName)
        waitUntilGone(element("rec-clock"))
    }

    func testTrashAsksBeforeDeleting() {
        launch(["--studio=paused", "--recording-session"])
        let trash = app.buttons["session-discard"]
        XCTAssertTrue(trash.appears(within: 4))
        trash.tap()
        let cancel = app.alerts.buttons["Cancel"]
        XCTAssertTrue(cancel.appears(within: 2))
        cancel.tap()
        waitUntilGone(cancel)
        XCTAssertTrue(sessionName.exists)
    }

    func testSessionNameTakesTheKeyboardAfterTheControls() {
        launch(["--studio=paused", "--recording-session"])
        openSessionGroup("session-record")
        XCTAssertTrue(app.buttons["session-record-end"].appears(within: 2))
        if app.buttons["session-sheet-close"].exists {
            app.buttons["session-sheet-close"].tap()
            waitUntilGone(app.buttons["session-record-end"])
        }
        let name = sessionName
        name.tap()
        pause(1)
        shot("session-name-after-controls")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
    }

    /// Names typed in the session view start with a capital: the session's name, and a track's name from its menu.
    func testTypedNamesStartWithACapital() {
        launch(["--studio=paused", "--recording-session"])
        let name = sessionName
        XCTAssertTrue(name.appears(within: 4))
        // A tap at the end of the name's last line, so the deletes clear all of it.
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.92)).tap()
        let old = (name.value as? String) ?? ""
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count + 2))
        name.typeText("hallway take")
        XCTAssertEqual(name.value as? String, "Hallway take")
        name.typeText("\n")

        let track = app.buttons["session-track-1"]
        XCTAssertTrue(track.appears(within: 3))
        track.tap()
        let rename = app.buttons["Name track"].exists ? app.buttons["Name track"] : app.buttons["Rename track"]
        XCTAssertTrue(rename.appears(within: 2))
        rename.tap()
        // The session's own name field has the same identifier, so the placeholder picks the track's.
        let field = app.textFields.matching(NSPredicate(format: "identifier == 'session-name' AND placeholderValue == 'Track name'")).firstMatch
        XCTAssertTrue(field.appears(within: 2))
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: ((field.value as? String) ?? "").count + 2))
        field.typeText("intro")
        XCTAssertEqual(field.value as? String, "Intro")
        field.typeText("\n")
        XCTAssertTrue(app.buttons["session-track-1"].label.hasPrefix("Intro"), app.buttons["session-track-1"].label)
    }

    func testCloseLeavesTheRecordingScreenToo() {
        launch(["--studio=paused", "--recording-session", "--animations"])
        let close = app.buttons["session-close"]
        XCTAssertTrue(close.appears(within: 4))
        close.tap()
        // The session view never goes back to the recording screen: ✕ closes both, and the recording stays as it is.
        waitUntilGone(sessionName)
        waitUntilGone(element("rec-clock"))
    }

    func testDisabledPartsToggles() {
        launch(["--studio=paused", "--recording-session"])
        openSessionGroup("session-parts")
        let show = app.switches["session-show-disabled"]
        let play = app.switches["session-play-disabled"]
        XCTAssertTrue(show.appears(within: 2))
        XCTAssertEqual(show.value as? String, "1")
        XCTAssertEqual(play.value as? String, "0")
        shot("session-disabled-parts")
        // Play disabled parts works only while the disabled parts show.
        show.switches.firstMatch.tap()
        XCTAssertEqual(show.value as? String, "0")
        XCTAssertFalse(play.isEnabled)
        show.switches.firstMatch.tap()
        XCTAssertTrue(play.isEnabled)
        XCTAssertTrue(element("session-instruments").exists)
    }

    func testRecordAtTheEndFromSession() {
        launch(["--studio=paused", "--recording-session"])
        openSessionGroup("session-record")
        let end = app.buttons["session-record-end"]
        XCTAssertTrue(end.appears(within: 2))
        XCTAssertTrue(app.buttons["session-record-overdub"].exists)
        XCTAssertTrue(app.buttons["session-record-replace"].exists)
        XCTAssertTrue(app.buttons["session-input"].exists)
        shot("session-record")
        end.tap()
        waitUntilGone(sessionName)
        wait(for: "Recording", in: "rec-status")
        // Stop opens the session view again.
        app.buttons["rec-stop"].tap()
        XCTAssertTrue(sessionName.appears(within: 4))
    }

    func testOverdubFromSessionRecordsOverTheRecording() {
        launch(["--studio=paused", "--recording-session"])
        openSessionGroup("session-record")
        let overdub = app.buttons["session-record-overdub"]
        XCTAssertTrue(overdub.appears(within: 3))
        overdub.tap()
        waitUntilGone(sessionName)
        wait(for: "Overdub", in: "rec-over", timeout: 6)
        app.buttons["rec-stop"].tap()
        XCTAssertTrue(sessionName.appears(within: 4))
    }

    func testSensitivityShowsAndHidesWithOneTap() {
        launch(["--studio=paused", "--recording-session"])
        showSessionControls()
        let sensitivity = app.buttons["session-sensitivity"]
        XCTAssertTrue(sensitivity.appears(within: 4))
        sensitivity.tap()
        XCTAssertTrue(element("rec-sensitivity-silence").appears(within: 2))
        let marks = app.switches["session-sound-marks"]
        XCTAssertTrue(marks.exists)
        shot("session-sensitivity")
        sensitivity.tap()
        waitUntilGone(element("rec-sensitivity-silence"))
    }

    func testLayersSheetDeletesALayerAfterAsking() {
        launch(["--studio=lanes", "--recording-session"])
        openSessionGroup("session-layers")
        XCTAssertTrue(app.buttons["session-lane-3"].appears(within: 2))
        XCTAssertTrue(element("session-lane-volume-3").exists)
        shot("session-layers")
        app.buttons["session-lane-delete-3"].tap()
        let confirm = app.alerts.buttons["Delete Layer"].firstMatch
        XCTAssertTrue(confirm.appears(within: 2))
        confirm.tap()
        waitUntilGone(app.buttons["session-lane-3"])
        XCTAssertTrue(app.buttons["session-lane-2"].exists)
    }

    func testTakesInLayersAndLoopInRecord() {
        launch(["--studio=takes", "--recording-session"])
        openSessionGroup("session-layers")
        let third = app.buttons["session-take-3"]
        XCTAssertTrue(third.appears(within: 3))
        XCTAssertTrue(third.isSelected)
        app.buttons["session-take-1"].tap()
        let deadline = Date().addingTimeInterval(3)
        while !app.buttons["session-take-1"].isSelected, Date() < deadline { pause(0.1) }
        XCTAssertTrue(app.buttons["session-take-1"].isSelected)
        if app.buttons["session-sheet-close"].exists {
            app.buttons["session-sheet-close"].tap()
            waitUntilGone(app.buttons["session-take-1"])
        }
        openSessionGroup("session-record")
        let loop = app.switches["session-loop"]
        XCTAssertTrue(loop.appears(within: 3))
        XCTAssertEqual(loop.value as? String, "1")
    }

    /// The enabled parts of the session view's lines, as VoiceOver reads them.
    private func enabledParts() -> [String] {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS ', enabled, '")).allElementsBoundByIndex.map(\.label)
    }

    func testSlideInsideAPartMovesThePlayhead() {
        launch(["--studio=paused", "--recording-session"])
        let playhead = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Playhead, '")).firstMatch
        XCTAssertTrue(playhead.appears(within: 4))
        let before = playhead.label
        // The widest piece of a part on screen, so the slide starts and ends away from the handles at its ends.
        let pieces = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS ', enabled, '")).allElementsBoundByIndex
        let window = app.windows.firstMatch.frame
        guard let part = pieces.filter({ window.contains($0.frame) }).max(by: { $0.frame.width < $1.frame.width }) else {
            return XCTFail("No enabled part on screen")
        }
        // No hold: the finger slides at once.
        part.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 0.02, thenDragTo: part.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)),
                   withVelocity: .default, thenHoldForDuration: 0.05)
        XCTAssertTrue(poll(3) { playhead.label != before }, "The playhead stayed at \(before)")
    }

    func testSlideFromAHandleMovesThePartEdge() {
        launch(["--studio=paused", "--recording-session"])
        let handle = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Start of the enabled part'")).firstMatch
        XCTAssertTrue(handle.appears(within: 4))
        let before = enabledParts()
        let playhead = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Playhead, '")).firstMatch
        let time = playhead.label
        handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.02, thenDragTo: handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 70, dy: 0)),
                   withVelocity: .slow, thenHoldForDuration: 0.1)
        shot("session-handle-slide")
        XCTAssertTrue(poll(3) { self.enabledParts() != before }, "The parts stayed \(before)")
        XCTAssertEqual(playhead.label, time, "The playhead moved instead of the handle")
    }

    /// A split has a handle on each side, and a slide of either one leaves out the time next to it.
    func testHandlesAtASplitLeaveOutTheMiddle() {
        launch(["--studio=paused", "--recording-session"])
        let playhead = app.descendants(matching: .any)["session-playhead"]
        XCTAssertTrue(playhead.appears(within: 4))
        playhead.press(forDuration: 1)
        let split = app.buttons["Split part"]
        XCTAssertTrue(split.appears(within: 3))
        split.tap()
        XCTAssertTrue(poll(3) { self.enabledParts().contains("Music, enabled, 0:08 to 0:52") }, "\(enabledParts())")
        shot("session-split-handles")
        // The end of the first half is the nearest end handle to the left of the split.
        let line = playhead.frame.midX
        let ends = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'End of the enabled part'")).allElementsBoundByIndex
        guard let end = ends.filter({ $0.frame.midX < line && abs($0.frame.midY - playhead.frame.midY) < 80 }).max(by: { $0.frame.midX < $1.frame.midX })
        else { return XCTFail("no handle ends the first half") }
        let grip = end.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        grip.press(forDuration: 0.4, thenDragTo: grip.withOffset(CGVector(dx: -60, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.2)
        shot("session-split-middle-out")
        XCTAssertTrue(poll(3) { !self.enabledParts().contains("Music, enabled, 0:08 to 0:52") }, "\(enabledParts())")
        XCTAssertTrue(enabledParts().contains("Music, enabled, 0:52 to 0:57"), "the second half stays: \(enabledParts())")
    }

    /// Pinches out and in, with a split and with the disabled parts hidden, keep the lines on screen.
    func testPinchesAfterASplitKeepTheSession() {
        launch(["--studio=session", "--recording-session"])
        let lines = app.descendants(matching: .any)["session-lines"]
        XCTAssertTrue(lines.appears(within: 4))
        let playhead = app.descendants(matching: .any)["session-playhead"]
        playhead.press(forDuration: 1)
        if app.buttons["Split part"].appears(within: 2) { app.buttons["Split part"].tap() }
        for _ in 0 ..< 3 {
            lines.pinch(withScale: 6, velocity: 12)
            lines.swipeUp(velocity: .fast)
            lines.swipeUp(velocity: .fast)
            lines.pinch(withScale: 0.1, velocity: -12)
            lines.pinch(withScale: 0.3, velocity: -6)
        }
        // With the loupe over the lines, and while the recording plays.
        let handle = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'End of the enabled part'")).firstMatch
        if handle.exists, handle.isHittable {
            let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            grip.press(forDuration: 0.4, thenDragTo: grip.withOffset(CGVector(dx: -30, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        app.buttons["session-play"].firstMatch.tap()
        for _ in 0 ..< 3 {
            lines.pinch(withScale: 6, velocity: 12)
            lines.swipeUp(velocity: .fast)
            lines.pinch(withScale: 0.1, velocity: -12)
        }
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(lines.exists)
    }

    /// One finger slides on a part while another one zooms out, which takes the line under the first finger away.
    func testZoomOutWhileAFingerSlidesOnAPart() throws {
        launch(["--studio=session", "--recording-session"])
        let lines = app.descendants(matching: .any)["session-lines"]
        XCTAssertTrue(lines.appears(within: 4))
        let frame = lines.frame
        for round in 0 ..< 4 {
            lines.pinch(withScale: 6, velocity: 12)
            for _ in 0 ..< 3 { lines.swipeUp(velocity: .fast) }
            // The first finger slides to the right, then the other one comes from far below towards it.
            let y = frame.minY + 60 + CGFloat(round) * 45
            var first: [(CGPoint, Double)] = [], second: [(CGPoint, Double)] = []
            for step in 0 ... 40 { first.append((CGPoint(x: frame.minX + 60 + CGFloat(step) * 4, y: y), 0.04 * Double(step))) }
            for step in 0 ... 30 {
                second.append((CGPoint(x: frame.midX + 60, y: frame.maxY - 30 - (frame.maxY - 60 - y) * CGFloat(step) / 30), 0.3 + 0.04 * Double(step)))
            }
            if round % 2 == 1 {
                // The zoom starts first, and the other finger slides while it goes on.
                second = second.map { ($0.0, $0.1 - 0.3) }
                first = [(first[0].0, 0)] + first.map { (CGPoint(x: $0.0.x, y: $0.0.y), 0.35 + $0.1) }
            }
            try TwoFingers.perform([first, second])
            XCTAssertEqual(app.state, .runningForeground, "round \(round)")
        }
        XCTAssertTrue(lines.exists)
        // The lines still scroll, so no finger is taken for one that is down.
        let before = app.screenshot().pngRepresentation
        lines.swipeDown()
        XCTAssertNotEqual(app.screenshot().pngRepresentation, before)
    }

    func testHoldOnThePlayheadSplitsThePartAndJoinsItAgain() {
        launch(["--studio=paused", "--recording-session"])
        let playhead = app.descendants(matching: .any)["session-playhead"]
        XCTAssertTrue(playhead.appears(within: 4))
        XCTAssertEqual(playhead.label, "Playhead, 0:52")
        XCTAssertTrue(enabledParts().contains("Music, enabled, 0:08 to 0:57"))
        playhead.press(forDuration: 1)
        let split = app.buttons["Split part"]
        XCTAssertTrue(split.appears(within: 3))
        shot("session-split-menu")
        split.tap()
        XCTAssertTrue(poll(3) { self.enabledParts().contains("Music, enabled, 0:08 to 0:52") }, "\(enabledParts())")
        XCTAssertTrue(enabledParts().contains("Music, enabled, 0:52 to 0:57"))
        shot("session-split")
        playhead.press(forDuration: 1)
        let join = app.buttons["Join parts"]
        XCTAssertTrue(join.appears(within: 3))
        join.tap()
        XCTAssertTrue(poll(3) { self.enabledParts().contains("Music, enabled, 0:08 to 0:57") }, "\(enabledParts())")
    }

    func testLoopPartLoopsThePartAndASecondTapStopsIt() {
        launch(["--studio=paused", "--recording-session"])
        let part = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Music, enabled, 0:08 to 0:57'")).firstMatch
        XCTAssertTrue(part.appears(within: 4))
        part.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).press(forDuration: 1)
        let loop = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Loop part'")).firstMatch
        XCTAssertTrue(loop.appears(within: 3))
        shot("session-loop-menu")
        loop.tap()
        let looped = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Music, enabled, looped, 0:08 to 0:57'")).firstMatch
        XCTAssertTrue(looped.appears(within: 3), "\(enabledParts())")
        XCTAssertTrue(app.buttons["Pause"].appears(within: 3), "Loop part plays the part")
        shot("session-loop")
        looped.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).press(forDuration: 1)
        XCTAssertTrue(loop.appears(within: 3))
        loop.tap()
        XCTAssertTrue(part.appears(within: 3), "\(enabledParts())")
        XCTAssertTrue(app.buttons["Pause"].exists, "playback goes on without the loop")
    }

    func testArrowOfASessionTrackOpensItsSessionAtTheTrack() {
        app = XCUIApplication.mock(["--scenario=library", "--session-track", "--studio=session"])
        app.launch()
        let open = app.buttons["open-session"]
        XCTAssertTrue(open.appears(within: 8), "A session track has the session button")
        XCTAssertEqual(open.label, "Open session")
        open.tap()
        let playhead = app.descendants(matching: .any)["session-playhead"]
        XCTAssertTrue(playhead.appears(within: 6), "The session view opens")
        // The playhead waits at the start of the second track, whose parts are marked.
        XCTAssertTrue(poll(4) { playhead.label == "Playhead, 8:35" }, playhead.label)
        XCTAssertEqual(app.staticTexts["session-time"].label, "8:35", "the time beside Play shows the playhead's")
        shot("session-from-track")
    }

    func testArrowOfALaterSessionTrackScrollsToIt() {
        app = XCUIApplication.mock(["--scenario=library", "--session-track=3", "--studio=session"])
        app.launch()
        let open = app.buttons["open-session"]
        XCTAssertTrue(open.appears(within: 8))
        open.tap()
        let playhead = app.descendants(matching: .any)["session-playhead"]
        XCTAssertTrue(playhead.appears(within: 6), "The session view opens")
        XCTAssertTrue(poll(4) { playhead.label != "Playhead, 0:00" }, playhead.label)
        XCTAssertTrue(poll(3) { playhead.isHittable }, "the lines scroll to the track")
        shot("session-from-later-track")
    }

    func testArrowOfASavedRecordingOpensItsSession() {
        app = XCUIApplication.mock(["--scenario=library", "--session-recording", "--studio=session"])
        app.launch()
        let open = app.buttons["open-session"]
        XCTAssertTrue(open.appears(within: 8), "A recording saved from the recording screen has the session button")
        open.tap()
        let playhead = app.descendants(matching: .any)["session-playhead"]
        XCTAssertTrue(playhead.appears(within: 6), "The session view opens")
        XCTAssertEqual(playhead.label, "Playhead, 0:00", "a saved recording opens at its start")
    }

    func testOneLayerHasNoLayersButton() {
        launch(["--studio=paused", "--recording-session"])
        showSessionControls()
        XCTAssertTrue(app.buttons["session-sensitivity"].appears(within: 4))
        XCTAssertFalse(app.buttons["session-layers"].exists)
    }

    func testRecordingsOpensTheListInOneTap() {
        launch(["--studio=paused", "--recording-session"])
        showSessionControls()
        let recordings = app.buttons["session-recordings"]
        XCTAssertTrue(recordings.appears(within: 4))
        recordings.tap()
        waitUntilGone(sessionName)
        XCTAssertTrue(element("rec-list-count").appears(within: 3))
    }

    func testFailedSaveShowsRetry() {
        launch(["--studio=paused", "--recording-session", "--fail=save"])
        let save = app.buttons["session-save"]
        XCTAssertTrue(save.appears(within: 4))
        save.tap()
        let go = app.buttons["export-go"]
        XCTAssertTrue(go.appears(within: 4))
        go.tap()
        wait(for: "Retry", in: "export-go")
        app.buttons["export-close"].tap()
        // Closed, the sheet leaves the failure on the Session screen's Save.
        wait(for: "Retry", in: "session-save")
        XCTAssertTrue(app.buttons["session-save-dismiss"].exists)
        shot("save-failed")
        app.buttons["session-save-dismiss"].tap()
        wait(for: "Save", in: "session-save")
    }

    /// The access to Photos is asked for by a tap on the Photo sleeve, not by the sheet.
    func testPhotoSleeveAsksOnItsTap() {
        launch(["--studio=paused", "--recording-session", "--photos=ask"])
        let save = app.buttons["session-save"]
        XCTAssertTrue(save.appears(within: 4))
        save.tap()
        let photo = app.buttons["export-style-photo"]
        XCTAssertTrue(photo.appears(within: 4), "the Photo sleeve shows before the access")
        shot("save-photo-before-access")
        photo.tap()
        XCTAssertTrue(element("export-photos-none").appears(within: 3))
        waitUntilGone(photo)
        shot("save-photo-none")
    }

    func testPhotoSleeveWithoutAccessOffersSettings() {
        launch(["--studio=paused", "--recording-session", "--photos=refused"])
        let save = app.buttons["session-save"]
        XCTAssertTrue(save.appears(within: 4))
        save.tap()
        let photo = app.buttons["export-style-photo"]
        XCTAssertTrue(photo.appears(within: 4))
        photo.tap()
        XCTAssertTrue(element("export-photos-refused").appears(within: 3))
        XCTAssertTrue(app.buttons["Open Settings"].exists)
        XCTAssertTrue(photo.exists)
        shot("save-photo-refused")
    }

    // MARK: Save changes

    func testSaveChangesWritesAgainWithoutTheSheet() {
        // The library scenario, which has the session's album on the Sessions shelf for Open in library.
        app = XCUIApplication.mock(["--scenario=library", "--studio=session-saved", "--recording-session", "--session-albums"])
        app.launch()
        let save = app.buttons["session-save"]
        XCTAssertTrue(save.appears(within: 4))
        // Saved before, with changes since: one tap writes the recording and its album again.
        XCTAssertEqual(save.label, "Save changes")
        shot("session-save-changes")
        save.tap()
        let saved = expectation(for: NSPredicate(format: "label == 'Saved'"), evaluatedWith: save)
        wait(for: [saved], timeout: 8)
        XCTAssertFalse(app.buttons["export-go"].exists, "the Save sheet stays closed")
        // Then Save opens the album that it wrote, in the library.
        wait(for: "Open in library", in: "session-save")
        shot("session-open-in-library")
        save.tap()
        waitUntilGone(sessionName)
        // The library comes up scrolled to the album, open under its row, as Show album in the Save sheet does it.
        XCTAssertTrue(app.descendants(matching: .any)["session-album-line"].appears(within: 6), "the album opens")
        pause(1)
        shot("open-in-library-result")
    }

    func testLongPressOnSaveChangesOpensTheSheet() {
        launch(["--studio=session-saved", "--recording-session"])
        let save = app.buttons["session-save"]
        XCTAssertTrue(save.appears(within: 4))
        save.press(forDuration: 1.2)
        let sheet = app.buttons["Save with different settings"]
        XCTAssertTrue(sheet.appears(within: 3), "the menu offers the Save sheet")
        XCTAssertTrue(app.buttons["Save as separate album"].exists, "the menu offers a separate album")
        shot("save-changes-menu")
        sheet.tap()
        XCTAssertTrue(app.buttons["export-go"].appears(within: 4))
        XCTAssertTrue(app.staticTexts["Save"].exists)
    }

    func testSaveAsSeparateAlbumStartsWithTheNextName() {
        launch(["--studio=session-saved", "--recording-session"])
        let save = app.buttons["session-save"]
        XCTAssertTrue(save.appears(within: 4))
        save.press(forDuration: 1.2)
        let separate = app.buttons["Save as separate album"]
        XCTAssertTrue(separate.appears(within: 3))
        separate.tap()
        let go = app.buttons["export-go"]
        XCTAssertTrue(go.appears(within: 4))
        XCTAssertTrue(app.staticTexts["Separate album"].exists)
        let name = app.textFields["export-name"]
        XCTAssertTrue(name.appears(within: 3))
        XCTAssertEqual(name.value as? String, "Monday session 2")
        shot("save-separate-album")
        go.tap()
        wait(for: "Show album", in: "export-go", timeout: 15)
    }

    func testFailedSaveChangesShowsRetry() {
        launch(["--studio=session-saved", "--recording-session", "--fail=export"])
        let save = app.buttons["session-save"]
        XCTAssertTrue(save.appears(within: 4))
        save.tap()
        wait(for: "Retry", in: "session-save")
        XCTAssertTrue(app.buttons["session-save-dismiss"].exists)
        XCTAssertFalse(app.buttons["export-go"].exists)
        shot("save-changes-failed")
        // The album wasn't written, so the changes are still unsaved.
        app.buttons["session-save-dismiss"].tap()
        wait(for: "Save changes", in: "session-save")
    }
}

// MARK: The list

/// The list of recordings, lanes and takes, the Input sheet and the failures.
final class RecordingListTests: RecordingTestCase {

    func testALongRecordingOffersReviewUntilItIsSaved() {
        launch(["--studio=session", "--recording-list"])
        XCTAssertTrue(app.buttons["rec-review-1"].appears(within: 5))
        XCTAssertEqual(app.buttons["rec-review-1"].label, "Review")
        XCTAssertFalse(app.buttons["rec-album-1"].exists)
        shot("list-review")
    }

    func testASavedRecordingOffersEditAndItsAlbum() {
        app = XCUIApplication.mock(["--scenario=library", "--studio=session-reviewed", "--recording-list", "--session-albums"])
        app.launch()
        let edit = app.buttons["rec-review-1"]
        XCTAssertTrue(edit.appears(within: 5))
        XCTAssertEqual(edit.label, "Edit recording")
        XCTAssertTrue(app.buttons["rec-album-1"].exists)
        shot("list-edit-recording")
        // Nothing is left to save, so the session view offers the album too, and no second Save.
        edit.tap()
        let save = app.buttons["session-save"]
        XCTAssertTrue(save.appears(within: 5))
        XCTAssertEqual(save.label, "Open in library")
        shot("session-already-saved")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["rec-album-1"].appears(within: 5))
        app.buttons["rec-album-1"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["session-album-line"].appears(within: 6), "the album opens")
    }

    func testSessionOpenedFromTheListClosesBackOntoIt() {
        launch(["--recording-list", "--animations"])
        let row = element("rec-row-2")
        XCTAssertTrue(row.appears(within: 4))
        shot("list-containers")
        let close = app.buttons["session-close"]
        // The second one is the open recording by then, which takes another way in.
        for _ in 0 ..< 2 {
            row.tap()
            XCTAssertTrue(close.appears(within: 4))
            close.tap()
            waitUntilGone(close)
            XCTAssertTrue(app.buttons["rec-list"].isSelected, "the list shows, not the field")
            XCTAssertTrue(row.isHittable)
        }
        shot("list-after-session")
        // ✕ on the list closes the screen at once, with no Discard for a draft that was only looked at.
        app.buttons["rec-cancel"].tap()
        waitUntilGone(app.buttons["rec-list"])
    }

    func testRecordInASessionFromTheListShowsTheField() {
        launch(["--recording-list"])
        let row = element("rec-row-2")
        XCTAssertTrue(row.appears(within: 4))
        row.tap()
        openSessionGroup("session-record")
        app.buttons["session-record-end"].tap()
        waitUntilGone(app.buttons["session-close"])
        wait(for: "Recording", in: "rec-status")
        XCTAssertFalse(app.buttons["rec-list"].isSelected)
    }

    func testDeleteInASessionFromTheListShowsTheListWithUndo() {
        launch(["--recording-list"])
        let row = element("rec-row-2")
        XCTAssertTrue(row.appears(within: 4))
        row.tap()
        XCTAssertTrue(app.buttons["session-discard"].appears(within: 4))
        app.buttons["session-discard"].tap()
        XCTAssertTrue(app.alerts.buttons["Delete Recording"].firstMatch.appears(within: 3))
        app.alerts.buttons["Delete Recording"].firstMatch.tap()
        XCTAssertTrue(app.buttons["rec-undo"].appears(within: 4))
        wait(for: "Bridge idea", in: "rec-row-2")
        app.buttons["rec-undo"].tap()
        wait(for: "Hallway chords", in: "rec-row-2")
    }

    func testShareOverARowDoesNotOpenIt() {
        launch(["--studio=session-reviewed", "--recording-list"])
        let share = app.buttons["rec-after-share"]
        XCTAssertTrue(share.appears(within: 5))
        XCTAssertTrue(share.isHittable)
        XCTAssertEqual(app.buttons["rec-after-stems"].label, "Separate instruments")
        share.tap()
        pause(1.5)
        XCTAssertFalse(app.buttons["session-close"].exists, "the share button opened the recording")
        shot("list-shared")
    }

    func testRowSwipeDeletesWithUndo() {
        launch(["--recording-list"])
        let row = element("rec-row-2")
        XCTAssertTrue(row.appears(within: 3))
        XCTAssertTrue(row.label.contains("Hallway chords"), row.label)
        row.swipeLeft()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.appears(within: 2))
        delete.tap()
        XCTAssertTrue(app.staticTexts["Recording deleted"].appears(within: 3))
        wait(for: "Bridge idea", in: "rec-row-2")
        app.buttons["rec-undo"].tap()
        wait(for: "Hallway chords", in: "rec-row-2")
    }

    func testFieldTurnsOverAndBack() {
        launch(["--studio=paused", "--recording-screen"])
        let count = element("rec-list-count")
        XCTAssertFalse(count.exists && count.isHittable)
        app.buttons["rec-list"].tap()
        XCTAssertTrue(count.appears(within: 3))
        wait(for: "4", in: "rec-list-count")
        XCTAssertTrue(app.buttons["rec-list"].isSelected)
        app.buttons["rec-list"].tap()
        waitUntilGone(count)
        // A slide up on the field turns it over too.
        let field = element("rec-field")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            .press(forDuration: 0.05, thenDragTo: field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)),
                   withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(count.appears(within: 3))
    }

    func testLongPressOnRecordOpensList() {
        launch()
        record.press(forDuration: 0.9)
        XCTAssertTrue(element("rec-list-count").appears(within: 5))
        XCTAssertTrue(element("rec-row-1").exists)
        XCTAssertEqual(app.buttons["rec-record"].label, "Record")
        // With nothing recorded or open, the Record button shows alone.
        for hidden in ["rec-status", "rec-clock", "rec-play", "rec-stop", "rec-mark"] {
            XCTAssertFalse(element(hidden).exists, "\(hidden) shows before anything is recorded")
        }
    }

    // MARK: Lanes and takes

    func testOverdubCreatesSecondLane() {
        launch(["--studio=paused", "--recording-screen"])
        XCTAssertTrue(app.buttons["rec-mode-overdub"].isSelected)
        XCTAssertFalse(app.buttons["rec-lane-1"].exists)
        app.buttons["rec-record"].tap()
        // Recording over earlier audio counts in first.
        wait(for: "Pre-roll", in: "rec-status")
        wait(for: "Recording", in: "rec-status", timeout: 5)
        wait(for: "Overdub", in: "rec-over")
        pause(1)
        app.buttons["rec-record"].tap()
        wait(for: "Paused", in: "rec-status")
        XCTAssertTrue(app.buttons["rec-lane-1"].appears(within: 3))
        XCTAssertTrue(app.buttons["rec-lane-2"].exists)
        XCTAssertTrue(app.buttons["rec-lane-2"].label.contains("Overdub 1"), app.buttons["rec-lane-2"].label)
        XCTAssertTrue(element("rec-volume-2").exists)
    }

    func testDeleteLaneWithUndo() {
        launch(["--studio=lanes", "--recording-screen"])
        XCTAssertTrue(app.buttons["rec-lane-3"].appears(within: 3))
        app.buttons["rec-lane-delete"].tap()
        XCTAssertTrue(app.staticTexts["Layer deleted"].appears(within: 3))
        waitUntilGone(app.buttons["rec-lane-3"])
        app.buttons["rec-undo"].tap()
        XCTAssertTrue(app.buttons["rec-lane-3"].appears(within: 3))
    }

    func testTakeChipChoosesTake() {
        launch(["--studio=takes", "--recording-screen"])
        let third = app.buttons["rec-take-3"], first = app.buttons["rec-take-1"]
        XCTAssertTrue(third.appears(within: 3))
        XCTAssertTrue(app.buttons["rec-take-4"].exists)
        XCTAssertTrue(third.isSelected)
        XCTAssertTrue(element("rec-loop").exists)
        first.tap()
        let deadline = Date().addingTimeInterval(3)
        while !first.isSelected, Date() < deadline { pause(0.1) }
        XCTAssertTrue(first.isSelected)
        XCTAssertFalse(third.isSelected)
    }

    // MARK: Input and failures

    func testInputSheetControls() {
        launch(["--studio=paused", "--recording-screen"])
        app.buttons["rec-input"].tap()
        XCTAssertTrue(app.navigationBars["Input"].appears(within: 3))
        XCTAssertTrue(app.buttons["iPhone Microphone"].exists || app.staticTexts["iPhone Microphone"].exists)
        let monitor = app.switches["rec-monitor"]
        XCTAssertTrue(monitor.exists)
        XCTAssertFalse(monitor.isEnabled)
        XCTAssertTrue(app.staticTexts["Headphones only"].exists)
        let isolation = app.switches["rec-isolation"]
        XCTAssertEqual(isolation.value as? String, "0")
        isolation.switches.firstMatch.exists ? isolation.switches.firstMatch.tap() : isolation.tap()
        XCTAssertEqual(isolation.value as? String, "1")
        let preroll = app.segmentedControls["rec-preroll"]
        XCTAssertTrue(preroll.buttons["2 s"].isSelected)
        preroll.buttons["4 s"].tap()
        XCTAssertTrue(preroll.buttons["4 s"].isSelected)
        let gain = app.sliders["rec-gain"]
        XCTAssertEqual(gain.value as? String, "0 dB")
        gain.adjust(toNormalizedSliderPosition: 0.75)
        wait(for: "+", in: "rec-gain-value")
        XCTAssertTrue(element("rec-level").exists)
        shot("input")
        app.buttons["rec-input-close"].tap()
        waitUntilGone(app.navigationBars["Input"])
    }

    func testFailedRecordShowsRetry() {
        launch(["--fail=record"])
        record.tap()
        XCTAssertTrue(app.buttons["rec-retry"].appears(within: 5))
        XCTAssertFalse(app.buttons["rec-mode-overdub"].exists)
        shot("record-failed")
        app.buttons["rec-dismiss"].tap()
        waitUntilGone(app.buttons["rec-retry"])
        // Nothing was recorded, so the Record button is left alone, without Overdub and Replace.
        XCTAssertTrue(app.buttons["rec-record"].exists)
        XCTAssertFalse(app.buttons["rec-mode-overdub"].exists)
    }

    func testRefusedMicrophoneShowsOpenSettings() {
        launch(["--studio=empty", "--recording-record", "--fail=mic-denied"])
        XCTAssertTrue(app.buttons["rec-open-settings"].appears(within: 5))
        XCTAssertTrue(app.buttons["rec-dismiss"].exists)
    }
}

// MARK: Sound kinds

/// The parts of a take that the sound kinds mark, the loop and the sensitivity.
final class RecordingSoundKindsTests: RecordingTestCase {

    // The mock's first take, 1:42 long and paused at 0:52, talks to 0:06, is quiet to 0:08.5, and keeps its music from
    // 0:08.5 to 0:57, 1:00 to 1:27 and 1:31.5 to the end. The waveform shows 1:46.08 across its width,
    // under a strip of 16 points for the loop's tabs, out of 108.

    private static let span = 106.08

    /// A point on the dock's waveform at `seconds`, in the middle of row `row` of `rows`.
    private func wavePoint(_ seconds: Double, row: Int = 0, rows: Int = 1) -> XCUICoordinate {
        let rowHeight = (108.0 - 16 - 4 * Double(rows - 1)) / Double(rows)
        let y = 16 + Double(row) * (rowHeight + 4) + rowHeight / 2
        return element("rec-wave").coordinate(withNormalizedOffset: CGVector(dx: seconds / Self.span, dy: y / 108))
    }

    private func value(_ identifier: String) -> String {
        (element(identifier).value as? String) ?? ""
    }

    private func wait(value text: String, in identifier: String, timeout: TimeInterval = 4,
                      file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if value(identifier).contains(text) { return }
            pause(0.1)
        }
        XCTFail("\(identifier) never had \(text): \(value(identifier))", file: file, line: line)
    }

    func testTapTogglesPart() {
        launch(["--studio=paused", "--recording-screen"])
        wait(value: "Music, kept, 0:08 to 0:57", in: "rec-wave")
        wavePoint(52).tap()
        wait(value: "Music, left out, 0:34 to 0:57", in: "rec-wave")
        // A tap doesn't move the playhead any more.
        XCTAssertEqual(element("rec-time").label, "0:52")
        wavePoint(52).tap()
        wait(value: "Music, kept, 0:34 to 0:57", in: "rec-wave")
        // The speech after it is left out, and a tap keeps it, which joins the two parts of the song around it.
        wavePoint(58.5).tap()
        wait(value: "Music, kept, 0:34 to 1:27", in: "rec-wave")
        shot("kinds-tapped")
    }

    func testTapTogglesPartOnItsLane() {
        launch(["--studio=lanes", "--recording-screen"])
        XCTAssertTrue(app.buttons["rec-lane-2"].appears(within: 3))
        // Paused at 1:01: the first take and the first overdub keep music there.
        wait(value: "Music, kept, 1:00 to 1:27", in: "rec-lane-1")
        wait(value: "Music, kept, 0:44 to 1:08", in: "rec-lane-2")
        wavePoint(61, row: 1, rows: 3).tap()
        wait(value: "Music, left out", in: "rec-lane-2")
        XCTAssertTrue(value("rec-lane-1").contains("Music, kept"), value("rec-lane-1"))
    }

    func testSlideMovesPlayhead() {
        launch(["--studio=paused", "--recording-screen"])
        XCTAssertEqual(element("rec-time").label, "0:52")
        wavePoint(45).press(forDuration: 0.05, thenDragTo: wavePoint(20), withVelocity: .default, thenHoldForDuration: 0.05)
        let deadline = Date().addingTimeInterval(3)
        while element("rec-time").label == "0:52", Date() < deadline { pause(0.1) }
        let time = element("rec-time").label
        XCTAssertTrue(["0:18", "0:19", "0:20", "0:21", "0:22"].contains(time), time)
        // A slide moves the playhead and keeps the parts as they were.
        wait(value: "Music, kept, 0:08 to 0:57", in: "rec-wave")
    }

    func testHoldThenSlideMakesLoop() {
        launch(["--studio=paused", "--recording-screen"])
        wait(value: "Music, kept, 0:08 to 0:57", in: "rec-wave")
        // Held past 400 ms first, away from the edges of the parts, then slid to the right.
        wavePoint(14).press(forDuration: 0.7, thenDragTo: wavePoint(26), withVelocity: .default, thenHoldForDuration: 0.1)
        wait(value: "loop 0:1", in: "rec-wave")
        let loop = value("rec-wave")
        XCTAssertTrue(loop.contains(" to 0:2"), loop)
        // The parts stay as they were.
        XCTAssertTrue(loop.contains("Music, kept, 0:08 to 0:57"), loop)
    }

    func testEdgeDragMovesPart() {
        launch(["--studio=paused", "--recording-screen"])
        wait(value: "Music, kept, 0:08 to 0:57", in: "rec-wave")
        // The start of the part at the playhead, dragged from 0:08.5 to 0:45.
        wavePoint(8.7).press(forDuration: 0.05, thenDragTo: wavePoint(45), withVelocity: .slow, thenHoldForDuration: 0.1)
        wait(value: "Music, kept, 0:4", in: "rec-wave")
        let part = value("rec-wave")
        XCTAssertTrue(part.contains("Music, kept, 0:44 to 0:57") || part.contains("Music, kept, 0:45 to 0:57"), part)
        // The playhead stayed.
        XCTAssertEqual(element("rec-time").label, "0:52")
    }

    func testSensitivityBars() {
        launch(["--studio=paused", "--recording-screen", "--hearing=speech"])
        app.buttons["rec-input"].tap()
        XCTAssertTrue(app.navigationBars["Input"].appears(within: 3))
        let silence = element("rec-sensitivity-silence"), noise = element("rec-sensitivity-noise"),
            speech = element("rec-sensitivity-speech")
        XCTAssertTrue(silence.appears(within: 3))
        for bar in [silence, noise, speech] {
            XCTAssertEqual(bar.value as? String, "50%")
        }
        shot("sensitivity")
        // A slide to the right raises a bar.
        noise.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: noise.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)),
                   withVelocity: .default, thenHoldForDuration: 0.05)
        let deadline = Date().addingTimeInterval(3)
        while value("rec-sensitivity-noise") == "50%", Date() < deadline { pause(0.1) }
        let raised = Int(value("rec-sensitivity-noise").dropLast()) ?? 0
        XCTAssertGreaterThan(raised, 60, value("rec-sensitivity-noise"))
        // A double tap puts it back in the middle.
        noise.doubleTap()
        wait(value: "50%", in: "rec-sensitivity-noise")
        // A slide to the left lowers one.
        speech.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: speech.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
                   withVelocity: .default, thenHoldForDuration: 0.05)
        let lowered = Date().addingTimeInterval(3)
        while value("rec-sensitivity-speech") == "50%", Date() < lowered { pause(0.1) }
        XCTAssertLessThan(Int(value("rec-sensitivity-speech").dropLast()) ?? 100, 40, value("rec-sensitivity-speech"))
        // The other rows are still in view under the bars.
        XCTAssertTrue(app.switches["rec-isolation"].isHittable)
        XCTAssertTrue(app.segmentedControls["rec-preroll"].isHittable)
    }

    func testHearingPillWhileRecording() {
        launch(["--studio=recording", "--recording-screen"])
        let pill = element("rec-hearing")
        XCTAssertTrue(pill.appears(within: 3))
        // The mock's new recording talks for its first 6 seconds.
        wait(value: "Speech", in: "rec-hearing")
        shot("hearing")
        app.buttons["rec-record"].tap()
        wait(for: "Paused", in: "rec-status")
        // While paused, the microphone stays open and the pill stays.
        XCTAssertTrue(pill.exists)
        app.buttons["rec-play"].tap()
        wait(for: "Playing", in: "rec-status")
        waitUntilGone(pill, timeout: 2)
    }
}
