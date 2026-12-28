import XCTest

/// `TEST_RUNNER_PRESET_ART=DIR` takes the shots of the presets with the painted covers of a folder.
private let paintedCovers = ProcessInfo.processInfo.environment["PRESET_ART"].map { ["--preset-art=\($0)"] } ?? []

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
        launch("library", ["--mock-presets", "--albums=60", "--album-view=cabinet"] + paintedCovers)
        let flow = app.descendants(matching: .any)["sleeve-flow"]
        XCTAssertTrue(flow.waitForExistence(timeout: 10))
        for _ in 0 ..< 12 where !((flow.value as? String) ?? "").hasSuffix("Blend") {
            if UIDevice.current.userInterfaceIdiom == .pad {
                // An upright iPad riffles the other way, and a whole swipe there passes every preset.
                let start = flow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -70)), withVelocity: .slow, thenHoldForDuration: 0.2)
            } else {
                flow.swipeDown(velocity: .slow)
            }
            usleep(600_000)
        }
        shoot("presets-flow")
        XCTAssertTrue(((flow.value as? String) ?? "").hasSuffix("Blend"), "\(String(describing: flow.value))")
        // The front cover stands in the middle on an iPhone, and near the top once the first covers of an upright iPad show.
        let front = flow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: UIDevice.current.userInterfaceIdiom == .pad ? 0.18 : 0.5))
        front.press(forDuration: 0.8)
        XCTAssertTrue(app.textFields["preset-name"].waitForExistence(timeout: 5))
        shoot("preset-edit")
        app.buttons["Cancel"].tap()
        usleep(700_000)
        front.tap()
        XCTAssertTrue(app.descendants(matching: .any)["record"].waitForExistence(timeout: 5))
        shoot("preset-plays")
    }

    func testANewPresetFromTheControls() {
        launch("library", ["--mock-presets", "--albums=60"])
        if UIDevice.current.userInterfaceIdiom == .phone { controls.tap() }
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
        // The closest songs are under the first screen, after the instruments.
        let closest = app.staticTexts["Closest songs"]
        for _ in 0 ..< 5 where !closest.waitForExistence(timeout: 1) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(closest.exists)
        shoot("preset-closest")
        // A tap on a song previews it, another one takes its place, and Refresh ends the preview of a song that leaves the list.
        let previews = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'preset-preview.'"))
        func waits(_ row: XCUIElement, _ value: String) -> Bool {
            for _ in 0 ..< 15 where row.value as? String ?? "" != value { usleep(200_000) }
            return row.value as? String ?? "" == value
        }
        func shown() -> [String] { previews.allElementsBoundByIndex.map(\.identifier) }
        let refresh = app.buttons["preset-closest-refresh"]
        for _ in 0 ..< 3 where !refresh.isHittable { app.swipeUp(velocity: .slow) }
        let before = shown(), row = app.buttons[before[before.count - 2]]
        row.tap()
        XCTAssertTrue(waits(row, "Preview playing"))
        sleep(2)
        shoot("preset-preview")
        row.tap()
        XCTAssertTrue(waits(row, ""))
        row.tap()
        refresh.tap()
        sleep(1)
        shoot("preset-refreshed")
        XCTAssertNotEqual(shown(), before)
        XCTAssertFalse(previews.allElementsBoundByIndex.contains { $0.value as? String == "Preview playing" })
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

/// The presets in the places that differ on an iPad, and Analyze library in Settings.
final class PresetPlacesUITests: SongsFaceTestCase {
    private func shoot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testAnalyzeLibraryInSettings() {
        launch("library", ["--mock-presets=unmeasured", "--albums=60", "--settings-open"])
        let analyze = app.buttons["analyze-library"]
        for _ in 0 ..< 8 where !(analyze.exists && analyze.isHittable) { app.swipeUp() }
        XCTAssertTrue(analyze.exists)
        shoot("settings-analyze")
        analyze.tap()
        // The model isn't here in mocks, so its question comes first.
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        shoot("settings-model")
        app.alerts.buttons["Cancel"].firstMatch.tap()
    }

    /// The circles of the instruments: a tap, a slide, a hold and Reset, and what Save keeps.
    func testTheInstrumentsOfAPreset() {
        launch("library", ["--mock-presets", "--albums=60", "--album-view=grid"] + paintedCovers)
        let tile = app.buttons["preset-tile.Calm"]
        _ = tile.waitForExistence(timeout: 4)
        for _ in 0 ..< 5 where !tile.exists || !tile.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.press(forDuration: 0.8)
        XCTAssertTrue(app.textFields["preset-name"].waitForExistence(timeout: 5))
        func circle(_ name: String) -> XCUIElement { app.descendants(matching: .any)["preset-instrument-" + name] }
        func becomes(_ element: XCUIElement, _ value: String) -> Bool {
            for _ in 0 ..< 20 where element.value as? String != value { usleep(100_000) }
            return element.value as? String == value
        }
        let vocals = circle("vocals"), piano = circle("piano"), winds = circle("brass"), reset = app.buttons["preset-instruments-reset"]
        for _ in 0 ..< 4 where !(winds.exists && winds.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(winds.isHittable)
        XCTAssertEqual(vocals.value as? String, "100%")
        XCTAssertFalse(reset.exists && reset.isHittable)
        vocals.tap()
        XCTAssertTrue(becomes(vocals, "0%"))
        let start = piano.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -70)), withVelocity: .slow, thenHoldForDuration: 0.1)
        let raised = Int((piano.value as? String ?? "").dropLast()) ?? 0
        XCTAssertGreaterThan(raised, 120, "a slide up raises the piano")
        XCTAssertTrue(winds.isHittable, "the list stays still under a slide")
        usleep(600_000)
        shoot("instruments-set")
        let top = winds.frame.minY, under = circle("acousticGuitar").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        under.press(forDuration: 0, thenDragTo: under.withOffset(CGVector(dx: 0, dy: -160)), withVelocity: .fast, thenHoldForDuration: 0)
        usleep(600_000)
        XCTAssertLessThan(winds.frame.minY, top - 20, "a quick swipe that starts on a circle scrolls the list")
        XCTAssertEqual(circle("acousticGuitar").value as? String, "100%")
        shoot("instruments-scrolled")
        app.buttons["preset-save"].tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.press(forDuration: 0.8)
        for _ in 0 ..< 4 where !(winds.exists && winds.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertEqual(vocals.value as? String, "0%", "Save keeps the instruments")
        XCTAssertEqual(piano.value as? String, "\(raised)%")
        winds.press(forDuration: 0.8)
        XCTAssertTrue(becomes(piano, "0%"), "a hold keeps only one instrument")
        XCTAssertEqual(winds.value as? String, "150%")
        usleep(600_000)
        shoot("instruments-only")
        reset.tap()
        XCTAssertTrue(becomes(winds, "100%"))
        XCTAssertEqual(vocals.value as? String, "100%")
        shoot("instruments-reset")
    }

    /// The red minus of a closest song moves it to Excluded, and its arrow lets it in again.
    func testExcludingAClosestSong() {
        launch("library", ["--mock-presets", "--albums=60", "--album-view=grid"])
        let tile = app.buttons["preset-tile.Calm"]
        _ = tile.waitForExistence(timeout: 4)
        for _ in 0 ..< 5 where !tile.exists || !tile.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.press(forDuration: 0.8)
        XCTAssertTrue(app.textFields["preset-name"].waitForExistence(timeout: 5))
        let minuses = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'preset-exclude.'"))
        for _ in 0 ..< 6 where !(minuses.firstMatch.exists && minuses.firstMatch.isHittable) { app.swipeUp(velocity: .slow) }
        let minus = minuses.firstMatch
        XCTAssertTrue(minus.isHittable)
        XCTAssertGreaterThanOrEqual(minus.frame.height, 44)
        shoot("preset-exclude")
        let title = String(minus.identifier.dropFirst("preset-exclude.".count))
        XCTAssertEqual(minus.label, "Exclude \(title)")
        minus.tap()
        XCTAssertTrue(app.buttons["preset-exclude.\(title)"].waitForNonExistence(timeout: 3))
        let allow = app.buttons["preset-allow.\(title)"]
        for _ in 0 ..< 6 where !(allow.exists && allow.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(allow.isHittable)
        XCTAssertTrue(app.staticTexts["Excluded"].exists)
        shoot("preset-excluded")
        app.buttons["preset-save"].tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.press(forDuration: 0.8)
        XCTAssertTrue(app.textFields["preset-name"].waitForExistence(timeout: 5))
        for _ in 0 ..< 8 where !(allow.exists && allow.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(allow.isHittable, "Save keeps the exclusion")
        allow.tap()
        XCTAssertTrue(allow.waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.staticTexts["Excluded"].exists)
    }

    /// Like and Dislike beside the key while a preset plays, and only then.
    func testLikeAndDislikeOnTheRecord() {
        // `launch` turns to the songs.
        app = XCUIApplication.mock(["--scenario=library", "--mock-presets=playing", "--albums=60"])
        app.launch()
        let like = app.buttons["blend-like"], dislike = app.buttons["blend-dislike"]
        XCTAssertTrue(like.waitForExistence(timeout: 10))
        func becomes(_ element: XCUIElement, _ value: String) -> Bool {
            for _ in 0 ..< 20 where element.value as? String != value { usleep(100_000) }
            return element.value as? String == value
        }
        XCTAssertEqual(like.value as? String, "On")
        XCTAssertEqual(dislike.value as? String, "Off")
        shoot("blend-liked")
        let key = app.descendants(matching: .any)["keyPill"].frame
        like.tap()
        XCTAssertTrue(becomes(like, "Off"))
        let title = app.descendants(matching: .any)["title"], before = title.label
        dislike.tap()
        for _ in 0 ..< 30 where title.label == before { usleep(100_000) }
        XCTAssertNotEqual(title.label, before, "Dislike goes on to the next song")
        XCTAssertTrue(becomes(dislike, "Off"))
        XCTAssertEqual(app.descendants(matching: .any)["keyPill"].frame.midX, key.midX, accuracy: 1)
        shoot("blend-disliked")
    }

    /// New cover on the preset's screen paints a picture, which stays with Save and can be removed.
    func testPaintingAPresetCover() {
        launch("library", ["--mock-presets", "--albums=60", "--album-view=grid", "--slow-paint"] + paintedCovers)
        let tile = app.buttons["preset-tile.Contemplative"]
        _ = tile.waitForExistence(timeout: 4)
        // The presets are under the first screen of a small iPhone.
        for _ in 0 ..< 5 where !tile.exists || !tile.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        shoot("covers-grid")
        tile.press(forDuration: 0.8)
        let paint = app.buttons["preset-new-cover"], remove = app.buttons["preset-remove-cover"]
        XCTAssertTrue(paint.waitForExistence(timeout: 5))
        if remove.exists { remove.tap() }
        shoot("cover-before")
        paint.tap()
        XCTAssertTrue(paint.wait(for: \.isEnabled, toEqual: false, timeout: 2))
        shoot("cover-painting")
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        usleep(500_000)
        shoot("cover-painted")
        app.buttons["preset-save"].tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.press(forDuration: 0.8)
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "the picture was saved")
    }

    func testAddToPresetInTheMenuOfASong() {
        launch("library", ["--mock-presets", "--albums=60", "--album-view=grid"])
        if UIDevice.current.userInterfaceIdiom == .phone { controls.tap() }
        app.buttons["songs-search"].tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Paper Lanterns")
        let song = app.buttons["search.Paper Lanterns"]
        XCTAssertTrue(song.waitForExistence(timeout: 5))
        song.press(forDuration: 1)
        let add = app.buttons["Add to blend"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        shoot("song-menu")
        add.tap()
        // An iPad's controls have a New preset button too.
        let new = app.collectionViews.buttons["New blend"].firstMatch
        XCTAssertTrue(new.waitForExistence(timeout: 5))
        shoot("song-menu-presets")
        new.tap()
        XCTAssertTrue(app.textFields["preset-name"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["preset-name"].value as? String, "Like “Paper Lanterns”")
        shoot("preset-from-song")
    }
}
