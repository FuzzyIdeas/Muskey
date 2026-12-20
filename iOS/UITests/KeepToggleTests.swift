import XCTest

/// Lock key on the key under the title, and Lock tempo and Lock instruments in the dock: each turns on and off, and
/// the next song plays with the locked key, tempo and instruments.
final class PlayerKeepTests: PlayerFaceTestCase {

    /// A long press on the key under the title turns Lock key on once the key changed, and off again at any time, also
    /// after a double tap set the song back to its key.
    func testLongPressOnTheKeyLocksIt() {
        launch()
        let ring = element("ring")
        waitFor { self.value("ring") == "E major, 0" }
        let key = element("keyPill")
        XCTAssertTrue(key.appears(within: 3))
        XCTAssertEqual(key.label, "Key")
        // In the song's key there is nothing to lock, and the key shakes instead.
        key.press(forDuration: 0.8)
        sleep(1)
        XCTAssertEqual(value("keyPill"), "E major")
        point(on: ring, slot: 1).tap()
        waitFor { self.value("ring").hasPrefix("B major") }
        key.press(forDuration: 0.8)
        waitFor { self.value("keyPill").hasSuffix("Locked") }
        // A double tap within a second of a long press is ignored, so the two never mix.
        sleep(1)
        key.doubleTap()
        waitFor { self.value("ring") == "E major, 0" }
        XCTAssertEqual(value("keyPill"), "E major, Locked")
        sleep(1)
        key.press(forDuration: 0.8)
        waitFor { self.value("keyPill") == "E major" }
    }

    func testKeptKeyMovesTheNextSong() {
        launch()
        let ring = element("ring")
        waitFor { self.value("ring") == "E major, 0" }
        point(on: ring, slot: 1).tap()
        waitFor { self.value("ring").hasPrefix("B major") }
        element("keyPill").press(forDuration: 0.8)
        waitFor { self.value("keyPill").hasSuffix("Locked") }
        // Salt and Cedar is in C♯ minor, and plays in G♯ minor, the relative of B major.
        element("title").swipeLeft()
        waitFor { self.element("title").label.contains("Salt and Cedar") }
        waitFor { self.value("ring").hasPrefix("G♯ minor") }
        XCTAssertTrue(value("keyPill").hasSuffix("Locked"))
    }

    func testKeptTempoAndInstrumentsCarryToTheNextSongs() {
        launch("--scenario=dock", "--skip-buttons=songs")
        XCTAssertTrue(element("tempo").appears(within: 3))
        waitFor { self.value("tempo") == "96 BPM, 1x" }
        // The locks show only once their tempo or instruments are changed.
        XCTAssertFalse(element("keepTempo").exists)
        XCTAssertFalse(element("keepInstruments").exists)
        element("tempo-5").tap()
        waitFor { abs(self.speed() - 0.95) < 0.001 }
        XCTAssertTrue(element("keepTempo").appears(within: 3))
        XCTAssertFalse(element("keepInstruments").exists)
        element("stem-drums").tap()
        waitFor { self.value("stem-drums") == "0%" }
        XCTAssertTrue(element("keepInstruments").appears(within: 3))
        XCTAssertEqual(value("keepTempo"), "Off")
        XCTAssertEqual(value("keepInstruments"), "Off")
        element("keepTempo").tap()
        element("keepInstruments").tap()
        waitFor { self.value("keepTempo") == "On" && self.value("keepInstruments") == "On" }

        element("nextSong").tap()
        XCTAssertTrue(app.staticTexts["Salt and Cedar"].appears(within: 4))
        waitFor { self.value("tempo").hasPrefix("99 BPM") }
        XCTAssertEqual(speed(), 0.95, accuracy: 0.001)
        XCTAssertEqual(value("stem-drums"), "0%")

        // With Lock Tempo off, the next song plays at its own tempo, and still without the drums.
        element("keepTempo").tap()
        waitFor { self.value("keepTempo") == "Off" }
        element("nextSong").tap()
        XCTAssertTrue(app.staticTexts["Northbound"].appears(within: 4))
        waitFor { self.value("tempo") == "120 BPM, 1x" }
        XCTAssertTrue(element("keepTempo").disappears(within: 3), "an unlocked tempo at 1x has no lock")
        XCTAssertEqual(value("stem-drums"), "0%")
        XCTAssertEqual(value("keepInstruments"), "On")
        // A lock that is on stays, so it can be turned off with every instrument playing.
        element("playAllInstruments").tap()
        waitFor { self.value("stem-drums") == "100%" }
        XCTAssertEqual(value("keepInstruments"), "On")
        element("keepInstruments").tap()
        XCTAssertTrue(element("keepInstruments").disappears(within: 3))
    }
}
