import XCTest

/// The presets on the songs face: their covers before the first album, the screen that makes one, and Add to preset in a
/// song's menu.
final class PresetUITests: SongsFaceTestCase {
    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testPresetsStandBeforeTheFirstAlbumAndPlay() {
        launch("library", ["--mock-presets", "--albums=60", "--album-view=cabinet"])
        let flow = app.descendants(matching: .any)["sleeve-flow"]
        XCTAssertTrue(flow.waitForExistence(timeout: 10))
        for _ in 0 ..< 12 where !((flow.value as? String) ?? "").hasSuffix("Preset") {
            flow.swipeDown(velocity: .slow)
            usleep(600_000)
        }
        shoot("presets-flow")
        XCTAssertTrue(((flow.value as? String) ?? "").hasSuffix("Preset"), "\(String(describing: flow.value))")
        flow.press(forDuration: 0.8)
        XCTAssertTrue(app.textFields["preset-name"].waitForExistence(timeout: 5))
        shoot("preset-edit")
        app.buttons["Cancel"].tap()
        usleep(700_000)
        flow.tap()
        XCTAssertTrue(app.descendants(matching: .any)["record"].waitForExistence(timeout: 5))
        shoot("preset-plays")
    }

    func testANewPresetFromTheControls() {
        launch("library", ["--mock-presets", "--albums=60"])
        controls.tap()
        let new = app.buttons["songs-new-preset"]
        XCTAssertTrue(new.waitForExistence(timeout: 5))
        shoot("controls")
        new.tap()
        let addSongs = app.descendants(matching: .any)["preset-add-songs"]
        XCTAssertTrue(addSongs.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["preset-save"].isEnabled)
        shoot("preset-new")
        addSongs.firstMatch.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("a")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'preset-pick.'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        for i in 0 ..< 3 { rows.element(boundBy: i).tap() }
        shoot("preset-picker")
        // The open search bar has a button of its own, and the picker's Back shows once it is closed.
        let save = app.buttons["preset-save"]
        for _ in 0 ..< 3 where !save.exists {
            let close = app.buttons["Close"].exists ? app.buttons["Close"] : app.navigationBars.buttons.element(boundBy: 0)
            close.tap()
            usleep(800_000)
        }
        shoot("preset-made")
        XCTAssertTrue(app.staticTexts["Closest songs"].waitForExistence(timeout: 5))
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
    }

    func testPresetsInTheGridAndTheMenuOfASong() {
        launch("library", ["--mock-presets", "--albums=60", "--album-view=grid"])
        let tile = app.buttons["preset-tile.Calm"]
        XCTAssertTrue(tile.waitForExistence(timeout: 6))
        shoot("presets-grid")
        tile.tap()
        XCTAssertTrue(app.descendants(matching: .any)["record"].waitForExistence(timeout: 5))
    }
}
