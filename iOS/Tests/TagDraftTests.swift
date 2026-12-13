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
        draft.pick(cell("a", .genre))
        draft.pick(cell("b", .genre), toggle: true)
        draft.pick(cell("c", .artist), toggle: true)
        draft.type("Dream Pop", at: cell("b", .genre))
        XCTAssertEqual(draft.rows[0][.genre], "Dream Pop")
        XCTAssertEqual(draft.rows[1][.genre], "Dream Pop")
        XCTAssertEqual(draft.rows[2][.artist], "Dream Pop")
        draft.undo()
        XCTAssertEqual(draft.rows.map { $0[.genre] }, ["", "", ""], "one undo takes back the text in every cell")
        XCTAssertEqual(draft.rows[2][.artist], "Mira Vale")
    }

    func testTypingInACellThatIsNotPickedWritesOnlyThatCell() {
        var draft = draft()
        draft.pick(cell("a", .genre))
        draft.pick(cell("b", .genre), toggle: true)
        draft.type("Folk", at: cell("c", .genre))
        XCTAssertEqual(draft.rows.map { $0[.genre] }, ["", "", "Folk"])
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
        XCTAssertEqual(draft.neighbour(of: cell("a", .genre), rows: 0, columns: 1), cell("b", .track))
        XCTAssertEqual(draft.neighbour(of: cell("b", .track), rows: 0, columns: -1), cell("a", .genre))
        XCTAssertNil(draft.neighbour(of: cell("c", .genre), rows: 0, columns: 1))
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
        draft.pick(cell("a", .genre))
        draft.paste(TagDraft.values(from: "Folk\nDream Pop\nAmbient\nExtra"))
        XCTAssertEqual(draft.rows.map { $0[.genre] }, ["Folk", "Dream Pop", "Ambient"])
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
        draft.pick(cell("a", .genre))
        draft.pick(cell("c", .genre), extend: true)
        draft.paste(["Folk"])
        XCTAssertEqual(draft.rows.map { $0[.genre] }, ["Folk", "Folk", ""])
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
