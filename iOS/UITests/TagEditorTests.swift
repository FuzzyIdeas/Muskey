import XCTest

/// The Edit sheet of a song and of an album, the bar over the keyboard, Undo after a save, and a Mac song while the Mac
/// is away.
final class SongsTagEditorTests: SongsFaceTestCase {
    private func field(_ id: String) -> XCUIElement { app.textFields[id] }

    /// Types `text` over what the field holds.
    func replace(_ element: XCUIElement, with text: String) {
        element.tap()
        let old = element.value as? String ?? ""
        if !old.isEmpty {
            // The tap puts the caret where it lands, so the whole text is picked before it is deleted.
            element.typeKey("a", modifierFlags: .command)
            element.typeText(XCUIKeyboardKey.delete.rawValue)
            let left = element.value as? String ?? ""
            if !left.isEmpty, left != element.placeholderValue {
                element.typeKey(XCUIKeyboardKey.rightArrow.rawValue, modifierFlags: .command)
                element.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: left.count + 2))
            }
        }
        element.typeText(text)
        XCTAssertEqual(element.value as? String, text)
    }

    func testSwipeEditSavesAndUndoTakesItBack() {
        launch("songs")
        openAlbum("Low Tide")
        swipeAndTap(reveal(app.buttons["album.Northbound"]), right: false, action: "Edit tags")
        let title = field("tag-title")
        XCTAssertTrue(title.appears(within: 5))
        XCTAssertEqual(title.value as? String, "Northbound")
        XCTAssertTrue(app.staticTexts["Year"].exists, "every field shows its name")
        XCTAssertFalse(app.staticTexts["Album artist"].exists, "no Album artist field")
        shot("tag-sheet-song")
        replace(title, with: "Northbound (Live)")
        XCTAssertTrue(app.buttons["tag-next"].appears(within: 3), "the bar over the keyboard has the next song")
        shot("tag-sheet-keyboard")
        app.buttons["tag-done"].tap()
        XCTAssertTrue(app.buttons["tag-undo"].appears(within: 5), "Undo shows after a save")
        shot("tag-sheet-saved")
        app.buttons["tag-close"].tap()
        XCTAssertTrue(title.disappears(within: 4))
        XCTAssertTrue(app.buttons["album.Northbound (Live)"].appears(within: 5))
        // The pill that shows after the sheet closed takes the save back.
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.appears(within: 3))
        undo.tap()
        XCTAssertTrue(app.buttons["album.Northbound"].appears(within: 5))
    }

    /// A menu item of suggested values: the value, with the names of its sources after it.
    private func suggestedItem(_ value: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND NOT (identifier BEGINSWITH 'tag-')", value)).firstMatch
    }

    func testSuggestedValuesShowInTheirFieldsAndUseFillsOne() {
        launch("songs")
        openAlbum("Low Tide")
        swipeAndTap(reveal(app.buttons["album.Northbound"]), right: false, action: "Edit tags")
        let title = field("tag-title")
        XCTAssertTrue(title.appears(within: 5))
        let year = app.buttons["tag-year"]
        XCTAssertTrue(app.buttons["tag-year-use"].appears(within: 5), "an empty field has a Use pill")
        XCTAssertTrue(app.buttons["tag-year-more"].exists, "two sources with two years split the pill")
        XCTAssertEqual(year.value as? String, "None")
        XCTAssertTrue(app.buttons["tag-title-suggestions"].exists, "a filled field with another suggested value has a tag icon")
        XCTAssertFalse(app.buttons["tag-artist-suggestions"].exists, "a field that holds the only suggested value has no icon")
        XCTAssertFalse(app.buttons["tag-artist-use"].exists)
        XCTAssertFalse(app.staticTexts["tag-title-suggested"].exists, "no second line under a field")
        XCTAssertFalse(app.staticTexts["Genre"].exists, "the editor has no Genre field")
        shot("tag-suggest-song")
        app.buttons["tag-year-use"].tap()
        XCTAssertTrue(poll(2) { year.value as? String == "2019" }, "Use fills the surest year: \(year.value ?? "")")
        XCTAssertTrue(app.buttons["tag-year-suggestions"].appears(within: 3), "the other year stays in the tag icon's menu")
        XCTAssertEqual(title.value as? String, "Northbound", "Use fills only its own field")
        app.buttons["tag-title-suggestions"].tap()
        let remaster = suggestedItem("Northbound (2019 Remaster)")
        XCTAssertTrue(remaster.appears(within: 3), "the menu lists each suggested title")
        shot("tag-suggest-menu")
        remaster.tap()
        XCTAssertTrue(poll(2) { title.value as? String == "Northbound (2019 Remaster)" })
        shot("tag-suggest-used")
        // A pick from the menu is one step of Undo.
        app.buttons["tag-undo"].tap()
        XCTAssertTrue(poll(2) { title.value as? String == "Northbound" })
        XCTAssertEqual(year.value as? String, "2019")
    }

    func testYearIsPickedFromTheWheel() {
        launch("songs")
        openAlbum("Low Tide")
        swipeAndTap(reveal(app.buttons["album.Northbound"]), right: false, action: "Edit tags")
        let year = app.buttons["tag-year"]
        XCTAssertTrue(year.appears(within: 5))
        year.tap()
        let wheel = app.pickerWheels.firstMatch
        XCTAssertTrue(wheel.appears(within: 3), "a tap on the year opens the wheel")
        wheel.adjust(toPickerWheelValue: "2015")
        XCTAssertTrue(poll(3) { year.value as? String == "2015" }, "the wheel sets the year: \(year.value ?? "")")
        shot("tag-year-wheel")
        wheel.adjust(toPickerWheelValue: "None")
        XCTAssertTrue(poll(3) { year.value as? String == "None" }, "None removes the year")
        wheel.adjust(toPickerWheelValue: "2012")
        XCTAssertTrue(poll(3) { year.value as? String == "2012" })
        app.buttons["tag-undo"].tap()
        XCTAssertTrue(poll(3) { year.value as? String == "None" }, "one Undo takes back the years of the open wheel: \(year.value ?? "")")
        XCTAssertTrue(wheel.disappears(within: 3), "Undo closes the wheel")
        year.tap()
        XCTAssertTrue(wheel.appears(within: 3))
        field("tag-title").tap()
        XCTAssertTrue(wheel.disappears(within: 3), "typing in another field closes the wheel")
    }

    func testAlbumSheetShowsSuggestionsInTheAlbumFields() {
        launch("songs")
        openAlbum("Low Tide")
        let more = app.buttons["album-more"]
        XCTAssertTrue(more.appears(within: 3))
        more.tap()
        let edit = app.buttons["Edit Album"]
        XCTAssertTrue(edit.appears(within: 3))
        edit.tap()
        let album = field("tag-album-album")
        XCTAssertTrue(album.appears(within: 5))
        XCTAssertTrue(app.buttons["tag-album-album-suggestions"].appears(within: 5))
        XCTAssertTrue(app.buttons["tag-album-year-use"].exists, "the songs have no year, so the surest one is dimmed with Use")
        XCTAssertFalse(app.buttons["tag-album-artist-use"].exists, "the album's Artist takes no suggestion")
        XCTAssertFalse(app.buttons["tag-album-artist-suggestions"].exists)
        shot("tag-suggest-album")
        app.buttons["tag-album-album-suggestions"].tap()
        let deluxe = suggestedItem("Low Tide (Deluxe Edition)")
        XCTAssertTrue(deluxe.appears(within: 3))
        deluxe.tap()
        XCTAssertTrue(poll(2) { album.value as? String == "Low Tide (Deluxe Edition)" })
    }

    func testKeyboardBarMovesToTheNextSong() {
        launch("songs")
        openAlbum("Low Tide")
        reveal(app.buttons["album.Northbound"]).press(forDuration: 0.8)
        let edit = app.buttons["Edit Song"]
        XCTAssertTrue(edit.appears(within: 3), "a long press shows the song's menu")
        edit.tap()
        let title = field("tag-title")
        XCTAssertTrue(title.appears(within: 5), "Edit Song opens the Edit sheet")
        title.tap()
        let next = app.buttons["tag-next"]
        XCTAssertTrue(next.appears(within: 3))
        let first = title.value as? String
        next.tap()
        XCTAssertTrue(poll(3) { (self.field("tag-title").value as? String) != first }, "↓ shows the next song")
        app.buttons["tag-previous"].tap()
        XCTAssertTrue(poll(3) { (self.field("tag-title").value as? String) == first })
    }

    func testUnsavedEditsAskBeforeTheSheetCloses() {
        launch("songs")
        openAlbum("Low Tide")
        swipeAndTap(reveal(app.buttons["album.Northbound"]), right: false, action: "Edit tags")
        let artist = field("tag-artist")
        XCTAssertTrue(artist.appears(within: 5))
        replace(artist, with: "June Harlow")
        app.buttons["tag-close"].tap()
        let discard = app.buttons["Discard Edits"]
        XCTAssertTrue(discard.appears(within: 3))
        shot("tag-sheet-unsaved")
        discard.tap()
        XCTAssertTrue(artist.disappears(within: 4))
        XCTAssertTrue(app.buttons["album.Northbound"].exists)
    }

    func testAlbumSheetShowsSharedFieldsAndItsSongs() {
        launch("songs")
        openAlbum("Low Tide")
        let more = app.buttons["album-more"]
        XCTAssertTrue(more.appears(within: 3))
        more.tap()
        let edit = app.buttons["Edit Album"]
        XCTAssertTrue(edit.appears(within: 3))
        edit.tap()
        let album = field("tag-album-album")
        XCTAssertTrue(album.appears(within: 5))
        XCTAssertEqual(album.value as? String, "Low Tide")
        XCTAssertEqual(field("tag-album-artist").value as? String, "Ada Vale", "the album's artist is one field for every song")
        XCTAssertFalse(app.staticTexts["Album artist"].exists, "no Album artist field")
        XCTAssertTrue(app.descendants(matching: .any)["tag-song-Northbound"].exists, "the album's songs show under its fields")
        shot("tag-sheet-album")
        replace(album, with: "Low Tide (Deluxe)")
        app.buttons["tag-save"].tap()
        XCTAssertTrue(app.buttons["tag-undo"].appears(within: 5))
        app.buttons["tag-close"].tap()
        XCTAssertTrue(album.disappears(within: 4))
    }

    /// An album whose songs carry three covers: the tile opens them in the vinyl cabinet, and the picked one is saved.
    func testAlbumCoverIsPickedAmongTheCoversOfItsSongs() {
        launch("songs", ["--mock-song-covers"])
        openAlbum("Low Tide")
        app.buttons["album-more"].tap()
        let edit = app.buttons["Edit Album"]
        XCTAssertTrue(edit.appears(within: 3))
        edit.tap()
        let tile = app.buttons["tag-cover"]
        XCTAssertTrue(tile.appears(within: 5))
        XCTAssertTrue(poll(5) { tile.label == "Album cover" }, "the covers were read: \(tile.label)")
        XCTAssertFalse(app.buttons["tag-save"].isEnabled)
        tile.tap()
        let flow = app.descendants(matching: .any)["sleeve-flow"].firstMatch
        XCTAssertTrue(app.staticTexts["Current cover"].appears(within: 5), "the picker opens on the album's cover")
        sleep(1)
        shot("album-cover-current")
        flow.swipeUp(velocity: .slow)
        let use = app.buttons["album-cover-use"]
        XCTAssertTrue(use.appears(within: 5), "another cover can be used")
        sleep(1)
        shot("album-cover-other")
        use.tap()
        XCTAssertTrue(use.disappears(within: 4))
        XCTAssertTrue(app.buttons["tag-save"].isEnabled)
        app.buttons["tag-save"].tap()
        XCTAssertTrue(app.buttons["tag-undo"].appears(within: 5))
        sleep(1)
        shot("album-cover-saved")
        app.buttons["tag-close"].tap()
        sleep(1)
        shot("album-cover-album")
    }

    func testMacSongWhileTheMacIsAwayIsNotReachable() {
        launch("songs", ["--mac-offline"])
        openAlbum("Field Notes")
        swipeAndTap(reveal(app.buttons["album.Copper Sky"]), right: false, action: "Edit tags")
        let title = field("tag-title")
        XCTAssertTrue(title.appears(within: 5))
        XCTAssertFalse(title.isEnabled, "a Mac song's fields are dimmed while the Mac is away")
        XCTAssertTrue(app.descendants(matching: .any)["tag-error"].label.contains("Not reachable"))
        shot("tag-sheet-not-reachable")
        app.buttons["tag-close"].tap()
        XCTAssertTrue(title.disappears(within: 4))
    }
}

/// The tag table of a wide iPad window: picking cells, typing once for all of them, copy and paste between columns, a
/// new order by a drag of a handle, and undo. They run only on an iPad; on an iPhone they are skipped.
final class PadTagTableTests: SongsFaceTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("The tag table is for a wide iPad window") }
    }

    private func cell(_ field: String, _ row: Int) -> XCUIElement { app.descendants(matching: .any)["tag-cell-\(field)-\(row)"] }

    /// An item of a cell's menu, rather than the bar's button for the same key.
    private func menuItem(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier BEGINSWITH 'tag-')", label)).firstMatch
    }

    private func openTable() {
        XCUIDevice.shared.orientation = .landscapeLeft
        launch("songs")
        openAlbum("Low Tide")
        swipeAndTap(reveal(app.buttons["album.Northbound"]), right: false, action: "Edit tags")
        XCTAssertTrue(cell("title", 0).appears(within: 5), "the table opens in a wide window")
    }

    func testCoverOfSinglesIsPickedFromTheBarOfTheTable() {
        XCUIDevice.shared.orientation = .landscapeLeft
        launch("songs", ["--shelves", "--mock-song-covers"])
        openAlbum("Singles")
        app.buttons["album-more"].tap()
        let edit = app.buttons["Edit Album"]
        XCTAssertTrue(edit.appears(within: 3))
        edit.tap()
        let tile = app.buttons["tag-cover"]
        XCTAssertTrue(tile.appears(within: 5))
        XCTAssertTrue(poll(5) { tile.label == "Album cover" }, "the covers were read: \(tile.label)")
        tile.tap()
        XCTAssertTrue(app.staticTexts["Current cover"].appears(within: 5))
        app.descendants(matching: .any)["sleeve-flow"].firstMatch.swipeLeft(velocity: .slow)
        let use = app.buttons["album-cover-use"]
        XCTAssertTrue(use.appears(within: 5))
        use.tap()
        XCTAssertTrue(use.disappears(within: 4))
        app.buttons["tag-save"].tap()
        XCTAssertTrue(app.buttons["tag-undo"].appears(within: 5))
        sleep(1)
        shot("pad-shelf-cover-saved")
        app.buttons["tag-close"].tap()
        sleep(1)
        shot("pad-shelf-cover-album")
    }

    func testTypingFillsEveryPickedCellAndUndoTakesItBack() {
        openTable()
        XCTAssertTrue(app.staticTexts["Low Tide"].exists, "the songs of one album are named by their album")
        // Titles that differ, so the field opens empty, as Mixed.
        cell("title", 1).tap()
        XCUIElement.perform(withKeyModifiers: .shift) { self.cell("title", 3).tap() }
        XCTAssertTrue(cell("title", 2).isSelected, "⇧ with a tap picks the cells between")
        shot("tag-table-picked")
        // A tap on one of the picked cells edits it, and the text goes into every picked cell.
        cell("title", 2).tap()
        let field = app.textFields["tag-field"]
        XCTAssertTrue(field.appears(within: 3))
        field.typeText("Folk")
        shot("tag-table-typing")
        field.typeText("\n")
        for row in 1 ... 3 { XCTAssertTrue(poll(2) { self.cell("title", row).label == "Folk" }, "row \(row): \(cell("title", row).label)") }
        XCTAssertEqual(cell("title", 0).label, "Paper Lanterns", "a cell that isn't picked keeps its text")
        app.buttons["tag-undo"].tap()
        for row in 1 ... 3 { XCTAssertTrue(poll(2) { self.cell("title", row).label != "Folk" }, "undo takes back every cell") }
    }

    func testAlbumCoverIsPickedFromTheBarOfTheTable() {
        XCUIDevice.shared.orientation = .landscapeLeft
        launch("songs", ["--mock-song-covers"])
        openAlbum("Low Tide")
        app.buttons["album-more"].tap()
        let edit = app.buttons["Edit Album"]
        XCTAssertTrue(edit.appears(within: 3))
        edit.tap()
        let tile = app.buttons["tag-cover"]
        XCTAssertTrue(tile.appears(within: 5))
        XCTAssertTrue(poll(5) { tile.label == "Album cover" }, "the covers were read: \(tile.label)")
        shot("pad-cover-table")
        tile.tap()
        XCTAssertTrue(app.staticTexts["Current cover"].appears(within: 5))
        sleep(1)
        shot("pad-cover-current")
        app.descendants(matching: .any)["sleeve-flow"].firstMatch.swipeLeft(velocity: .slow)
        let use = app.buttons["album-cover-use"]
        XCTAssertTrue(use.appears(within: 5), "another cover can be used")
        sleep(1)
        shot("pad-cover-other")
        use.tap()
        XCTAssertTrue(use.disappears(within: 4))
        XCTAssertTrue(app.buttons["tag-save"].isEnabled)
    }

    func testSuggestedValuesAreInTheColumnHeaders() {
        openTable()
        let years = app.buttons["tag-table-year-suggestions"]
        XCTAssertTrue(years.appears(within: 5), "the Year column's header has a tag icon")
        XCTAssertTrue(app.buttons["tag-table-album-suggestions"].exists)
        XCTAssertFalse(app.buttons["tag-table-title-suggestions"].exists, "titles are never suggested over the table")
        XCTAssertFalse(app.staticTexts["Genre"].exists, "the table has no Genre column")
        shot("tag-table-suggested")
        years.tap()
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '2019' AND NOT (identifier BEGINSWITH 'tag-')")).firstMatch
        XCTAssertTrue(item.appears(within: 3))
        item.tap()
        XCTAssertTrue(poll(2) { self.cell("year", 2).label == "2019" }, "a pick fills the song that the table opened from: \(cell("year", 2).label)")
        XCTAssertTrue(cell("year", 0).label.isEmpty, "the other songs keep their year: \(cell("year", 0).label)")
    }

    func testYearCellsArePickedFromAWheel() {
        openTable()
        cell("year", 0).tap()
        XCUIElement.perform(withKeyModifiers: .shift) { self.cell("year", 2).tap() }
        cell("year", 1).tap()
        let wheel = app.pickerWheels.firstMatch
        XCTAssertTrue(wheel.appears(within: 3), "a tap on a picked year cell opens the wheel")
        // Two flicks, the way a person turns the wheel, each one checked once the wheel rests. XCUITest's adjust turns
        // the wheel in quick steps that no person makes, and the step that ends the turn could be missing from the cells.
        var picked = ""
        for _ in 0 ..< 2 {
            turn(wheel, near: cell("year", 1))
            picked = rested(wheel)
            XCTAssertEqual(picked.count, 4, "the wheel rests on a year: \(picked)")
            for row in 0 ... 2 {
                XCTAssertTrue(poll(3) { self.cell("year", row).label == picked }, "row \(row), wheel \(picked), cells \((0 ... 3).map { cell("year", $0).label })")
            }
        }
        shot("tag-table-year-wheel")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(wheel.value as? String, picked, "the wheel stays on the picked year")
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        if wheel.exists { app.otherElements["PopoverDismissRegion"].firstMatch.tap() }
        XCTAssertTrue(wheel.disappears(within: 3))
        app.buttons["tag-undo"].tap()
        for row in 0 ... 2 { XCTAssertTrue(poll(2) { self.cell("year", row).label.isEmpty }, "undo takes back every year") }
    }

    /// Drags the wheel up by about two rows and lets go. XCUITest can't swipe the wheel inside a popover, because it
    /// reports the wheel's visible frame as empty, so the drag uses points on the screen: the wheel's frame, or the
    /// popover's place below the cell when that frame is empty too.
    private func turn(_ wheel: XCUIElement, near cell: XCUIElement) {
        var frame = wheel.frame
        if frame.isEmpty || frame.height < 60 {
            let c = cell.frame
            frame = CGRect(x: c.midX - 40, y: c.maxY + 20, width: 80, height: 180)
        }
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: frame.midX, dy: frame.midY + 40))
            .press(forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: frame.midX, dy: frame.midY - 40)))
    }

    /// The year that the wheel shows once it stops turning, or the last one read after 6 seconds.
    private func rested(_ wheel: XCUIElement) -> String {
        var last = wheel.value as? String ?? ""
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.6)
            let now = wheel.value as? String ?? ""
            if now == last { return now }
            last = now
        }
        return last
    }

    func testCopiedTitlesPasteIntoTheAlbumColumn() {
        openTable()
        let titles = (0 ... 1).map { cell("title", $0).label }
        cell("title", 0).tap()
        XCUIElement.perform(withKeyModifiers: .shift) { self.cell("title", 1).tap() }
        cell("title", 0).press(forDuration: 1.2)
        let copy = menuItem("Copy")
        XCTAssertTrue(copy.appears(within: 3), "a cell's menu has Copy")
        copy.tap()
        cell("album", 0).tap()
        cell("album", 0).press(forDuration: 1.2)
        let paste = menuItem("Paste")
        XCTAssertTrue(paste.appears(within: 3))
        paste.tap()
        XCTAssertTrue(poll(2) { self.cell("album", 0).label == titles[0] }, cell("album", 0).label)
        XCTAssertEqual(cell("album", 1).label, titles[1], "the second value goes down the column")
        shot("tag-table-pasted")
    }

    func testDraggingFromAPickedCellPicksTheCellsItCrosses() {
        openTable()
        cell("artist", 0).tap()
        XCTAssertTrue(cell("artist", 0).isSelected)
        cell("artist", 0).press(forDuration: 0.1, thenDragTo: cell("album", 2), withVelocity: .slow, thenHoldForDuration: 0.3)
        for row in 0 ... 2 {
            for field in ["artist", "album"] { XCTAssertTrue(poll(2) { self.cell(field, row).isSelected }, "\(field) \(row) is picked") }
        }
        XCTAssertFalse(cell("title", 0).isSelected)
        XCTAssertFalse(cell("artist", 3).isSelected)
        XCTAssertTrue(cell("title", 0).isHittable, "the table didn't scroll during the drag")
        shot("tag-table-drag-picked")
    }

    /// The arrows, ⎋ and the ⌘ keys aren't tested here: the simulator never delivered them from `typeKey` to the table.
    func testTypedLetterOpensThePickedCell() {
        openTable()
        cell("album", 1).tap()
        app.typeKey("f", modifierFlags: [])
        let field = app.textFields["tag-field"]
        XCTAssertTrue(field.appears(within: 3), "a typed letter opens the picked cell")
        XCTAssertEqual(field.value as? String, "f")
        field.typeText("\n")
        XCTAssertTrue(field.disappears(within: 3), "↩ stops editing the cell")
        XCTAssertEqual(cell("album", 1).label, "f")
    }

    func testDragByTheHandleRenumbersTheTracks() {
        openTable()
        let last = (0 ..< 12).last { cell("title", $0).exists } ?? 0
        XCTAssertGreaterThan(last, 0)
        let moved = cell("title", last).label
        let handle = app.descendants(matching: .any)["tag-handle-\(last)"]
        let top = app.descendants(matching: .any)["tag-handle-0"]
        // A screenshot during the drag is taken from outside the simulator, while the row is held over its new place.
        if let dir = ProcessInfo.processInfo.environment["SONGS_SHOTS"] {
            try? Data().write(to: URL(fileURLWithPath: dir).appendingPathComponent("drag-start"))
        }
        handle.press(forDuration: 0.2, thenDragTo: top, withVelocity: .slow, thenHoldForDuration: 3)
        XCTAssertTrue(poll(3) { self.cell("title", 0).label == moved }, "the dragged song is first: \(cell("title", 0).label)")
        for row in 0 ... last { XCTAssertEqual(cell("track", row).label, "\(row + 1)") }
        shot("tag-table-reordered")
        app.buttons["tag-save"].tap()
        XCTAssertTrue(app.buttons["tag-undo"].appears(within: 5))
    }
}
