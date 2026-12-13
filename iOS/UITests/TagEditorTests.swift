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

    func testSuggestedValuesShowInTheirFieldsAndUseFillsOne() {
        launch("songs")
        openAlbum("Low Tide")
        swipeAndTap(reveal(app.buttons["album.Northbound"]), right: false, action: "Edit tags")
        let title = field("tag-title")
        XCTAssertTrue(title.appears(within: 5))
        let suggested = app.staticTexts["tag-title-suggested"]
        XCTAssertTrue(suggested.appears(within: 5), "a filled field shows its suggestion under the value")
        XCTAssertEqual(suggested.label, "Northbound (2019 Remaster)")
        XCTAssertTrue(app.buttons["tag-genre-use"].exists, "an empty field has a Use pill")
        XCTAssertFalse(app.buttons["tag-artist-use"].exists, "a field that holds the suggested value has no Use pill")
        XCTAssertFalse(app.staticTexts["Suggested tags"].exists, "no rows of suggestions above the fields")
        shot("tag-suggest-song")
        app.buttons["tag-genre-use"].tap()
        XCTAssertTrue(app.buttons["tag-genre-use"].disappears(within: 3))
        XCTAssertEqual(field("tag-genre").value as? String, "Ambient")
        XCTAssertEqual(title.value as? String, "Northbound", "Use fills only its own field")
        app.buttons["tag-title-use"].tap()
        XCTAssertEqual(title.value as? String, "Northbound (2019 Remaster)")
        XCTAssertFalse(suggested.exists)
        shot("tag-suggest-used")
        // One Use is one step of Undo.
        app.buttons["tag-undo"].tap()
        XCTAssertEqual(title.value as? String, "Northbound")
        XCTAssertEqual(field("tag-genre").value as? String, "Ambient")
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
        XCTAssertTrue(app.staticTexts["tag-album-album-suggested"].appears(within: 5))
        XCTAssertFalse(app.buttons["tag-album-artist-use"].exists, "the album's Artist takes no suggestion")
        shot("tag-suggest-album")
        app.buttons["tag-album-album-use"].tap()
        XCTAssertEqual(album.value as? String, "Low Tide (Deluxe Edition)")
    }

    func testKeyboardBarMovesToTheNextSong() {
        launch("songs")
        openAlbum("Low Tide")
        reveal(app.buttons["album.Northbound"]).press(forDuration: 0.8)
        let title = field("tag-title")
        XCTAssertTrue(title.appears(within: 5), "a long press opens the Edit sheet")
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

    func testTypingFillsEveryPickedCellAndUndoTakesItBack() {
        openTable()
        XCTAssertTrue(app.staticTexts["Low Tide"].exists, "the songs of one album are named by their album")
        cell("genre", 0).tap()
        XCUIElement.perform(withKeyModifiers: .shift) { self.cell("genre", 2).tap() }
        XCTAssertTrue(cell("genre", 1).isSelected, "⇧ with a tap picks the cells between")
        shot("tag-table-picked")
        // A tap on one of the picked cells edits it, and the text goes into every picked cell.
        cell("genre", 1).tap()
        let field = app.textFields["tag-field"]
        XCTAssertTrue(field.appears(within: 3))
        field.typeText("Folk")
        shot("tag-table-typing")
        field.typeText("\n")
        for row in 0 ... 2 { XCTAssertTrue(poll(2) { self.cell("genre", row).label == "Folk" }, "row \(row): \(cell("genre", row).label)") }
        app.buttons["tag-undo"].tap()
        for row in 0 ... 2 { XCTAssertTrue(poll(2) { self.cell("genre", row).label != "Folk" }, "undo takes back every cell") }
    }

    func testSuggestedValuesShowUnderTheColumnNames() {
        openTable()
        let album = app.staticTexts["tag-table-album-suggested"]
        XCTAssertTrue(album.appears(within: 5), "the suggested album shows under the Album column")
        XCTAssertEqual(album.label, "Low Tide (Deluxe Edition)")
        XCTAssertFalse(app.staticTexts["tag-table-title-suggested"].exists, "titles are never suggested over the table")
        shot("tag-table-suggested")
        app.buttons["tag-table-genre-use"].tap()
        XCTAssertTrue(poll(2) { self.cell("genre", 2).label == "Ambient" }, "Use fills the song that the table opened from: \(cell("genre", 2).label)")
        XCTAssertTrue(cell("genre", 0).label.isEmpty, "the other songs keep their genre: \(cell("genre", 0).label)")
        XCTAssertFalse(app.buttons["tag-table-genre-use"].exists, "a used value isn't suggested again")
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
        cell("genre", 0).tap()
        app.typeKey("f", modifierFlags: [])
        let field = app.textFields["tag-field"]
        XCTAssertTrue(field.appears(within: 3), "a typed letter opens the picked cell")
        XCTAssertEqual(field.value as? String, "f")
        field.typeText("\n")
        XCTAssertTrue(field.disappears(within: 3), "↩ stops editing the cell")
        XCTAssertEqual(cell("genre", 0).label, "f")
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
