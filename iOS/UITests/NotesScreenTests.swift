import XCTest

/// The notes screen on MockNotesScore's parts: the views and the one remembered for each instrument, the key and the
/// capo, the pages, a tap and a loop on the notes, Save As, and the whole screen on an iPhone held sideways.
final class NotesScreenTests: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDown() {
        if XCUIDevice.shared.orientation != .portrait { XCUIDevice.shared.orientation = .portrait }
    }

    // MARK: Views

    func testTabIsOfferedOnlyForGuitarAndBass() {
        launch("--notes=guitar", "--notes-view=tab")
        for view in ["tab", "sheet", "chords", "roll"] {
            XCTAssertTrue(element("notesView-\(view)").exists, view)
        }
        XCTAssertTrue(element("notesView-tab").isSelected)
        XCTAssertTrue(value("notesPage").hasPrefix("Tab"))
        app.terminate()

        launch("--notes=piano", "--notes-view=sheet")
        XCTAssertFalse(element("notesView-tab").exists, "no tab for piano")
        XCTAssertTrue(element("notesView-sheet").isSelected)
    }

    func testViewSwitchChangesThePageAndIsRememberedForTheInstrument() {
        launch("--notes=bass", "--notes-view=tab")
        element("notesView-sheet").tap()
        waitFor { self.value("notesPage").hasPrefix("Sheet") }
        element("notesView-chords").tap()
        waitFor { self.value("notesPage").hasPrefix("Chords") }
        XCTAssertTrue(element("chordDiagrams").appears(within: 4))
        element("notesView-roll").tap()
        waitFor { self.value("notesPage") == "Piano roll" }
        XCTAssertFalse(element("notesNextPage").exists, "the piano roll has no pages")
        element("notesView-chords").tap()
        waitFor { self.value("notesPage").hasPrefix("Chords") }
        app.terminate()

        // Opened again without a view asked for, the bass shows the view picked last.
        launch("--notes=bass")
        waitFor { self.value("notesPage").hasPrefix("Chords") }
    }

    func testNoNotesShowsItsCard() {
        launch(page: false, "--notes=empty", "--notes-view=tab")
        XCTAssertTrue(element("notesEmpty").appears(within: 6))
        XCTAssertEqual(element("notesEmpty").label, "No notes to transcribe")
    }

    // MARK: Key, capo and pages

    func testKeyArrowsMoveTheSongAndTheNotes() {
        launch("--notes=guitar", "--notes-view=sheet")
        XCTAssertEqual(element("notesKey").label, "E major")
        element("notesKeyUp").tap()
        waitFor { self.element("notesKey").label.hasPrefix("F major") && self.element("notesKey").label.contains("+1") }
        element("notesKeyDown").tap()
        element("notesKeyDown").tap()
        waitFor { self.element("notesKey").label.hasPrefix("E♭ major") && self.element("notesKey").label.contains("−1") }
    }

    func testCapoStepsOnTabAndChordsOnly() {
        launch("--notes=guitar", "--notes-view=tab")
        XCTAssertEqual(element("notesCapo").label, "No capo")
        element("notesCapoUp").tap()
        waitFor { self.element("notesCapo").label == "Capo 1" }
        element("notesView-chords").tap()
        XCTAssertEqual(element("notesCapo").label, "Capo 1")
        element("notesView-sheet").tap()
        waitFor { !self.element("notesCapo").exists }
    }

    func testPagerAndSwipeTurnThePages() {
        launch("--notes=guitar", "--notes-view=tab", "--seek=0")
        waitFor { self.element("notesPageNumber").label.hasPrefix("1 of") }
        element("notesNextPage").tap()
        waitFor { self.element("notesPageNumber").label.hasPrefix("2 of") }
        element("notesPreviousPage").tap()
        waitFor { self.element("notesPageNumber").label.hasPrefix("1 of") }
        element("notesPage").swipeLeft()
        waitFor { self.element("notesPageNumber").label.hasPrefix("2 of") }
    }

    func testTapOnTheNotesPlaysFromThere() {
        launch("--notes=guitar", "--notes-view=tab", "--seek=0")
        let before = elapsed()
        // The second line of the page, a few bars into the song.
        element("notesPage").coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.62)).tap()
        waitFor { self.elapsed() > before + 3 }
    }

    func testHoldThenSlideSetsALoop() {
        launch("--notes=guitar", "--notes-view=tab", "--seek=0")
        XCTAssertNotEqual(value("loopButton"), "On")
        let page = element("notesPage")
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.25))
            .press(forDuration: 0.6, thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.25)))
        waitFor { self.value("loopButton") == "On" }
    }

    // MARK: Save As

    func testSaveAsOffersTheMacFormatsAndShares() {
        launch("--notes=guitar", "--notes-view=tab")
        element("notesSave").tap()
        for name in ["MusicXML", "MIDI", "Text Tab", "PDF", "Copy Text Tab"] {
            XCTAssertTrue(app.buttons[name].appears(within: 3), name)
        }
        app.buttons["MusicXML"].tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].appears(within: 6))
    }

    func testSaveAsPDFShares() {
        launch("--notes=piano", "--notes-view=sheet")
        element("notesSave").tap()
        XCTAssertTrue(app.buttons["PDF"].appears(within: 3))
        XCTAssertFalse(app.buttons["Text Tab"].exists, "no text tab for piano")
        XCTAssertFalse(app.buttons["Copy Text Tab"].exists)
        app.buttons["PDF"].tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].appears(within: 6))
    }

    // MARK: Sideways

    func testSidewaysOnAnIPhoneTheNotesFillTheScreen() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("An iPad lays the notes out in its own window") }
        launch("--notes=guitar", "--notes-view=tab")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(element("notesPlay").appears(within: 4))
        waitFor { self.app.windows.firstMatch.frame.width > self.app.windows.firstMatch.frame.height }
        XCTAssertTrue(element("notesClose").takesTouch)
        // By its place: XCUITest's own tap on the element misses it on a screen that turned.
        let frame = element("notesClose").frame
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        // The record comes back upright, since the player face only turns sideways for the notes.
        XCTAssertTrue(element("record").appears(within: 4))
        waitFor { self.app.windows.firstMatch.frame.width < self.app.windows.firstMatch.frame.height }
    }

    // MARK: Screenshots

    /// Writes a screenshot of each view, upright and sideways, to the folder in `NOTES_SHOTS` (passed to xcodebuild as
    /// `TEST_RUNNER_NOTES_SHOTS`), named with `NOTES_SHOTS_LOOK` and the time. Skipped without it.
    func testScreenshots() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment["NOTES_SHOTS"] else { throw XCTSkip("Screenshots only when asked for") }
        let look = environment["NOTES_SHOTS_LOOK"] ?? "light"
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let clock = DateFormatter()
        clock.dateFormat = "HHmmss"
        clock.locale = Locale(identifier: "en_US_POSIX")
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            let side = orientation == .portrait ? "upright" : "sideways"
            for (stem, view) in [("guitar", "tab"), ("piano", "sheet"), ("guitar", "chords"), ("bass", "roll"), ("bass", "tab")] {
                XCUIDevice.shared.orientation = orientation
                launch("--notes=\(stem)", "--notes-view=\(view)", "--seek=24", "--capo=\(stem == "guitar" && view == "chords" ? 2 : 0)")
                Thread.sleep(forTimeInterval: 1.5)
                let name = "\(device)-\(view)-\(stem)-\(side)-\(look)-\(clock.string(from: Date())).png"
                try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(filePath: folder).appending(path: name))
                app.terminate()
            }
        }
    }

    // MARK: Helpers

    private func launch(page: Bool = true, _ arguments: String...) {
        app = XCUIApplication.mock(["--scenario=playing", "--paused"] + arguments)
        app.launch()
        if page { XCTAssertTrue(element("notesPage").appears(within: 8)) }
    }

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func value(_ identifier: String) -> String {
        element(identifier).value as? String ?? ""
    }

    private func waitFor(timeout: TimeInterval = 4, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        XCTAssertTrue(poll(timeout, condition), file: file, line: line)
    }

    /// The song's time in seconds, from the waveform's value.
    private func elapsed() -> Double {
        let time = value("waveform").split(separator: " ").first.map(String.init) ?? ""
        let parts = time.split(separator: ":").compactMap { Double($0) }
        return parts.count == 2 ? parts[0] * 60 + parts[1] : -1
    }
}
