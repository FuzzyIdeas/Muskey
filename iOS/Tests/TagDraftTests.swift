@testable import Muskey
import XCTest

/// The edit model that the iPhone's Edit sheet and the iPad's tag table share: album-wide fields, a new order, typing
/// once for all picked cells, copy and paste between columns, and undo.
final class TagDraftTests: XCTestCase {
    private func tags(_ title: String, track: Int?, artist: String = "Mira Vale", album: String = "Low Tide", year: String? = "2019",
                      editable: Bool = true) -> TagEdit.Tags {
        var tags = TagEdit.Tags()
        tags.title = title
        tags.artist = artist
        tags.album = album
        tags.albumArtist = artist
        tags.track = track
        tags.trackCount = 3
        tags.year = year
        tags.format = "m4a"
        tags.editable = editable
        return tags
    }

    private func draft(lockedLast: Bool = false) -> TagDraft {
        TagDraft(rows: [
            TagRow(id: "a", tags: tags("Paper Lanterns", track: 1)),
            TagRow(id: "b", tags: tags("Northbound", track: 2, album: "Low Tide (Deluxe)")),
            TagRow(id: "c", tags: tags("Harbour Lights", track: 3, editable: !lockedLast)),
        ])
    }

    private func cell(_ row: String, _ field: TagField) -> TagCell { TagCell(row: row, field: field) }

    // MARK: Cleanup

    func testACleanupKeepsTheTextThatItReplacedUntilItIsRestored() {
        var draft = draft()
        draft.clean([(row: "a", field: .title, text: "Paper Lanterns (Live)"), (row: "b", field: .title, text: "Northbound")])
        XCTAssertEqual(draft.rows.map { $0[.title] }, ["Paper Lanterns (Live)", "Northbound", "Harbour Lights"])
        XCTAssertEqual(draft.cleanedOriginal(cell("a", .title)), "Paper Lanterns")
        XCTAssertNil(draft.cleanedOriginal(cell("b", .title)), "a title that the cleanup left alone keeps no original")
        draft.set("Paper Lanterns (Live at the Dome)", row: "a", field: .title)
        XCTAssertEqual(draft.cleanedOriginal(cell("a", .title)), "Paper Lanterns", "the original stays while the field is edited")
        draft.clean([(row: "a", field: .title, text: "Paper Lanterns (Dome)")])
        XCTAssertEqual(draft.cleanedOriginal(cell("a", .title)), "Paper Lanterns", "a second cleanup keeps the first original")
        draft.restoreCleaned(cell("a", .title))
        XCTAssertEqual(draft.rows[0][.title], "Paper Lanterns")
        XCTAssertNil(draft.cleanedOriginal(cell("a", .title)))
        XCTAssertFalse(draft.changed, "the restored title is the file's again")
        draft.undo()
        XCTAssertEqual(draft.rows[0][.title], "Paper Lanterns (Dome)", "Undo takes back the restore")
        XCTAssertEqual(draft.cleanedOriginal(cell("a", .title)), "Paper Lanterns")
    }

    func testUndoTakesBackACleanupWithItsOriginals() {
        var draft = draft()
        draft.clean([(row: "a", field: .title, text: "Paper Lanterns (Live)")])
        draft.undo()
        XCTAssertEqual(draft.rows[0][.title], "Paper Lanterns")
        XCTAssertTrue(draft.rows[0].cleanedFrom.isEmpty)
        XCTAssertFalse(draft.canUndo)
    }

    func testACleanupThatChangesNothingLeavesNoStep() {
        var draft = draft()
        draft.clean([(row: "a", field: .title, text: "Paper Lanterns")])
        XCTAssertFalse(draft.canUndo)
        XCTAssertTrue(draft.rows[0].cleanedFrom.isEmpty)
    }

    func testARowThatCantBeEditedIsNotCleanedUp() {
        var draft = draft(lockedLast: true)
        draft.clean([(row: "c", field: .title, text: "Harbour")])
        XCTAssertEqual(draft.rows[2][.title], "Harbour Lights")
        XCTAssertNil(draft.cleanedOriginal(cell("c", .title)))
    }

    // MARK: Album-wide fields

    func testSharedFieldIsNilWhenTheRowsDiffer() {
        let draft = draft()
        XCTAssertNil(draft.shared(.album), "two album names read as Mixed")
        XCTAssertEqual(draft.shared(.year), "2019")
        XCTAssertEqual(draft.shared(.artist), "Mira Vale")
    }

    func testSetAllWritesEveryEditableRowAndSkipsAnUnreadableOne() {
        var draft = draft(lockedLast: true)
        draft.setAll(.album, "Low Tide")
        draft.setAll(.year, "2021")
        XCTAssertEqual(draft.rows.map { $0[.album] }, ["Low Tide", "Low Tide", "Low Tide"])
        XCTAssertEqual(draft.rows.map { $0[.year] }, ["2021", "2021", "2019"], "the row that can't be edited keeps its year")
        XCTAssertEqual(draft.shared(.album), "Low Tide")
        let edits = Dictionary(uniqueKeysWithValues: draft.edits.map { ($0.id, $0.change) })
        XCTAssertEqual(Set(edits.keys), ["a", "b"])
        XCTAssertEqual(edits["a"]?.year, "2021")
        XCTAssertNil(edits["a"]?.album, "an unchanged field stays out of the change")
        XCTAssertEqual(edits["b"]?.album, "Low Tide")
    }

    func testAcceptOnAnAlbumFillsOnlyAlbumWideFields() {
        var draft = draft()
        var suggestion = TagEdit.Change()
        suggestion.title = "Wrong Title"
        suggestion.album = "Low Tide"
        suggestion.year = "2018"
        draft.accept(suggestion, row: nil, albumOnly: true)
        XCTAssertEqual(draft.rows.map { $0[.album] }, ["Low Tide", "Low Tide", "Low Tide"])
        XCTAssertEqual(draft.rows.map { $0[.year] }, ["2018", "2018", "2018"])
        XCTAssertEqual(draft.rows.map { $0[.title] }, ["Paper Lanterns", "Northbound", "Harbour Lights"])
    }

    // MARK: Year and genre

    func testADateTagShowsItsYearAndStaysUnchanged() {
        var tags = tags("Paper Lanterns", track: 1, year: "2019-03-01T00:00:00Z")
        tags.genre = "Ambient"
        var draft = TagDraft(rows: [TagRow(id: "a", tags: tags)])
        XCTAssertEqual(draft.rows[0][.year], "2019", "the year of a whole date")
        XCTAssertTrue(draft.edits.isEmpty, "a date that nobody touched isn't written again")
        draft.set("Paper Lanterns (Live)", row: "a", field: .title)
        XCTAssertEqual(draft.edits.count, 1)
        XCTAssertNil(draft.edits.first?.change.genre, "the file's genre is kept as it is")
        XCTAssertNil(draft.edits.first?.change.year, "the year stays out of the change")
    }

    func testAYearTakesOnlyTheFourDigits() {
        var draft = draft()
        draft.set("2018-06-02", row: "a", field: .year)
        XCTAssertEqual(draft.rows[0][.year], "2018")
        draft.set("released in spring", row: "b", field: .year)
        XCTAssertEqual(draft.rows[1][.year], "", "text without a year leaves no year")
        XCTAssertNil(TagEdit.year(in: "12019"), "five digits aren't a year")
        XCTAssertEqual(TagEdit.year(in: "20221027"), "2022", "the day of a video, as yt-dlp writes it")
        XCTAssertNil(TagEdit.year(in: "20221327"), "eight digits that aren't a day")
        XCTAssertEqual(TagEdit.year(in: "(P) 1997 Label"), "1997")
        XCTAssertEqual(TagEdit.pickableYears().last, "1900")
        XCTAssertEqual(TagEdit.pickableYears(with: "1888").last, "1888", "a year before 1900 stays pickable")
    }

    func testSuggestedValuesAreListedOnceWithTheirSources() {
        let suggestions = [
            TagSuggest.Suggestion(source: .fileName, change: TagEdit.Change(album: "Low Tide")),
            TagSuggest.Suggestion(source: .page, change: TagEdit.Change(album: "Low Tide", year: "2018-03-01")),
            TagSuggest.Suggestion(source: .noiseblend, change: TagEdit.Change(album: "Low Tide (Deluxe Edition)", year: "2019"), score: 0.9),
        ]
        let albums = TagSuggest.alternatives(suggestions) { TagField.album.text(in: $0) }
        XCTAssertEqual(albums.map(\.text), ["Low Tide (Deluxe Edition)", "Low Tide"], "the surest source first")
        XCTAssertEqual(albums.last?.sourceNames, "Web page · File name")
        let years = TagSuggest.alternatives(suggestions) { TagField.year.text(in: $0) }
        XCTAssertEqual(years.map(\.text), ["2019", "2018"])
    }

    func testClearingAFieldRemovesIt() {
        var draft = draft()
        draft.set("", row: "a", field: .year)
        XCTAssertEqual(draft.edits.first?.change.year, "")
    }

    // MARK: Order

    func testAMoveNumbersTheTracksInTheNewOrder() {
        var draft = draft()
        draft.move(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        XCTAssertEqual(draft.rows.map(\.id), ["c", "a", "b"])
        XCTAssertEqual(draft.rows.map { $0[.track] }, ["1", "2", "3"])
        XCTAssertTrue(draft.reordered)
        let edits = Dictionary(uniqueKeysWithValues: draft.edits.map { ($0.id, $0.change) })
        XCTAssertEqual(edits["c"]?.track, 1)
        XCTAssertEqual(edits["a"]?.track, 2)
        XCTAssertEqual(edits["b"]?.track, 3)
        draft.undo()
        XCTAssertEqual(draft.rows.map(\.id), ["a", "b", "c"])
        XCTAssertFalse(draft.reordered)
        XCTAssertTrue(draft.edits.isEmpty)
    }

    func testTheTrackCountFollowsTheNumberOfSongs() {
        var draft = TagDraft(rows: [TagRow(id: "a", tags: tags("One", track: 4)), TagRow(id: "b", tags: tags("Two", track: 9))])
        draft.move("b", by: -1)
        XCTAssertEqual(draft.rows.map(\.id), ["b", "a"])
        XCTAssertEqual(draft.edits.map(\.change.trackCount), [2, 2])
        XCTAssertEqual(draft.edits.map(\.change.track), [1, 2])
    }

    func testAMoveToTheSamePlaceChangesNothing() {
        var draft = draft()
        draft.move(fromOffsets: IndexSet(integer: 1), toOffset: 1)
        draft.move(fromOffsets: IndexSet(integer: 1), toOffset: 2)
        XCTAssertFalse(draft.canUndo)
        XCTAssertFalse(draft.reordered)
    }

    // MARK: Type once for all

    func testTypingWritesEveryPickedCell() {
        var draft = draft()
        draft.pick(cell("a", .album))
        draft.pick(cell("b", .album), toggle: true)
        draft.pick(cell("c", .artist), toggle: true)
        draft.type("Dream Pop", at: cell("b", .album))
        XCTAssertEqual(draft.rows[0][.album], "Dream Pop")
        XCTAssertEqual(draft.rows[1][.album], "Dream Pop")
        XCTAssertEqual(draft.rows[2][.artist], "Dream Pop")
        draft.undo()
        XCTAssertEqual(draft.rows.map { $0[.album] }, ["Low Tide", "Low Tide (Deluxe)", "Low Tide"], "one undo takes back the text in every cell")
        XCTAssertEqual(draft.rows[2][.artist], "Mira Vale")
    }

    func testTypingInACellThatIsNotPickedWritesOnlyThatCell() {
        var draft = draft()
        draft.pick(cell("a", .album))
        draft.pick(cell("b", .album), toggle: true)
        draft.type("Folk", at: cell("c", .album))
        XCTAssertEqual(draft.rows.map { $0[.album] }, ["Low Tide", "Low Tide (Deluxe)", "Folk"])
    }

    func testShiftPicksTheRectangleFromTheAnchor() {
        var draft = draft()
        draft.pick(cell("a", .title))
        draft.pick(cell("c", .album), extend: true)
        XCTAssertEqual(draft.selection, [cell("a", .title), cell("a", .artist), cell("a", .album),
                                         cell("b", .title), cell("b", .artist), cell("b", .album),
                                         cell("c", .title), cell("c", .artist), cell("c", .album)])
        XCTAssertEqual(draft.anchor, cell("a", .title))
    }

    func testTabGoesOnToTheNextRow() {
        let draft = draft()
        XCTAssertEqual(draft.neighbour(of: cell("a", .year), rows: 0, columns: 1), cell("b", .track))
        XCTAssertEqual(draft.neighbour(of: cell("b", .track), rows: 0, columns: -1), cell("a", .year))
        XCTAssertNil(draft.neighbour(of: cell("c", .year), rows: 0, columns: 1))
        XCTAssertNil(draft.neighbour(of: cell("a", .title), rows: -1, columns: 0))
    }

    // MARK: Copy and paste

    func testCopiedTitlesPasteIntoTheAlbumColumn() {
        var draft = draft()
        draft.pick(cell("a", .title))
        draft.pick(cell("b", .title), extend: true)
        let copied = draft.copy()
        XCTAssertEqual(copied, ["Paper Lanterns", "Northbound"])
        draft.pick(cell("a", .album))
        draft.pick(cell("b", .album), extend: true)
        draft.paste(copied)
        XCTAssertEqual(draft.rows.map { $0[.album] }, ["Paper Lanterns", "Northbound", "Low Tide"])
        draft.undo()
        XCTAssertEqual(draft.rows.map { $0[.album] }, ["Low Tide", "Low Tide (Deluxe)", "Low Tide"])
    }

    func testOneValueFillsEveryPickedCell() {
        var draft = draft()
        draft.pick(cell("a", .year))
        draft.pick(cell("c", .year), extend: true)
        draft.paste(["2020"])
        XCTAssertEqual(draft.rows.map { $0[.year] }, ["2020", "2020", "2020"])
    }

    func testSeveralValuesFromOneCellFillDownTheColumn() {
        var draft = draft()
        draft.pick(cell("a", .album))
        draft.paste(TagDraft.values(from: "Folk\nDream Pop\nAmbient\nExtra"))
        XCTAssertEqual(draft.rows.map { $0[.album] }, ["Folk", "Dream Pop", "Ambient"])
    }

    func testCopyTextKeepsRowsAndColumnsForTheClipboard() {
        var draft = draft()
        draft.pick(cell("a", .title))
        draft.pick(cell("b", .artist), extend: true)
        let text = draft.copyText()
        XCTAssertEqual(text, "Paper Lanterns\tMira Vale\nNorthbound\tMira Vale")
        XCTAssertEqual(TagDraft.values(from: text), ["Paper Lanterns", "Mira Vale", "Northbound", "Mira Vale"])
    }

    func testPastedValuesSkipARowThatCanNotBeEdited() {
        var draft = draft(lockedLast: true)
        draft.pick(cell("a", .album))
        draft.pick(cell("c", .album), extend: true)
        draft.paste(["Folk"])
        XCTAssertEqual(draft.rows.map { $0[.album] }, ["Folk", "Folk", "Low Tide"])
    }

    // MARK: Undo and saving

    func testUndoStepsBackOneChangeAtATime() {
        var draft = draft()
        draft.set("Paper Lanterns (Live)", row: "a", field: .title)
        draft.setAll(.year, "2022")
        draft.move("c", by: -2)
        XCTAssertTrue(draft.canUndo)
        draft.undo()
        XCTAssertEqual(draft.rows.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(draft.shared(.year), "2022")
        draft.undo()
        XCTAssertEqual(draft.shared(.year), "2019")
        XCTAssertEqual(draft.rows[0][.title], "Paper Lanterns (Live)")
        draft.undo()
        XCTAssertEqual(draft.rows[0][.title], "Paper Lanterns")
        XCTAssertFalse(draft.canUndo)
        XCTAssertFalse(draft.changed)
    }

    func testTypingWithoutRememberKeepsOneUndoStepForTheWholeText() {
        var draft = draft()
        draft.checkpoint()
        for text in ["N", "Ne", "New"] { draft.type(text, at: cell("a", .title), remember: false) }
        draft.undo()
        XCTAssertEqual(draft.rows[0][.title], "Paper Lanterns")
        XCTAssertFalse(draft.canUndo)
    }

    func testASaveStartsAgainFromTheNewTags() {
        var draft = draft()
        draft.pick(cell("b", .title))
        draft.set("Northbound (Edit)", row: "b", field: .title)
        draft.saved([TagRow(id: "a", tags: tags("Paper Lanterns", track: 1)), TagRow(id: "b2", tags: tags("Northbound (Edit)", track: 2))])
        XCTAssertFalse(draft.canUndo)
        XCTAssertFalse(draft.changed)
        XCTAssertTrue(draft.selection.isEmpty, "a cell of a row that moved to a new id is no longer picked")
        XCTAssertNil(draft.anchor)
    }

    func testANewCoverIsAChangeOfEveryRow() {
        var draft = draft()
        draft.setCover(Data([0xFF, 0xD8, 0xFF]))
        XCTAssertEqual(draft.edits.count, 3)
        XCTAssertEqual(draft.edits.first?.change.cover, Data([0xFF, 0xD8, 0xFF]))
        draft.undo()
        XCTAssertTrue(draft.edits.isEmpty)
    }

    // MARK: The iPad's columns

    func testYearColumnFitsAWholeDate() {
        XCTAssertEqual(PadTagTable.yearWidth(["2019", ""]), 76)
        XCTAssertGreaterThan(PadTagTable.yearWidth(["2019", "2023-03-14"]), 76)
        XCTAssertEqual(PadTagTable.widths(900, years: ["2023-03-14"]).columns[.year], PadTagTable.yearWidth(["2023-03-14"]))
    }
}
