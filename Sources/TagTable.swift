import AppKit
import Foundation

/// A field of the tag table: a column of its rows, or one of the album's fields above them. The file's genre isn't one:
/// the editors leave it as it is.
enum TagField: String, CaseIterable, Codable, Sendable {
    case track, title, artist, album, year

    var title: String {
        switch self {
        case .track: "#"
        case .title: "Title"
        case .artist: "Artist"
        case .album: "Album"
        case .year: "Year"
        }
    }

    var numeric: Bool { self == .track }

    /// The value that the field shows. A date tag shows only its first year, so a whole date like 2019-03-01 shows as
    /// 2019 and stays as it is in the file until another year is picked.
    func value(of tags: TagEdit.Tags) -> String {
        switch self {
        case .track: tags.track.map(String.init) ?? ""
        case .title: tags.title ?? ""
        case .artist: tags.artist ?? ""
        case .album: tags.album ?? ""
        case .year: TagEdit.year(in: tags.year) ?? ""
        }
    }

    func value(of change: TagEdit.Change) -> String? {
        switch self {
        case .track: change.track.map { $0 > 0 ? String($0) : "" }
        case .title: change.title
        case .artist: change.artist
        case .album: change.album
        case .year: change.year.flatMap { TagEdit.clean($0).isEmpty ? "" : TagEdit.year(in: $0) }
        }
    }

    /// The text is a value of this field: any text, for the track a whole number or nothing, and for the year text
    /// that holds a year, or nothing.
    func accepts(_ text: String) -> Bool {
        let cleaned = TagEdit.clean(text)
        switch self {
        case .track: return cleaned.isEmpty || (Int(cleaned).map { $0 >= 0 && $0 < 10000 } ?? false)
        case .year: return cleaned.isEmpty || TagEdit.year(in: cleaned) != nil
        default: return true
        }
    }

    /// The text as the field keeps it: a track number without spaces, only the four digits of a year, and other text
    /// without line breaks at its ends.
    func stored(_ text: String) -> String {
        switch self {
        case .track: TagEdit.clean(text)
        case .year: TagEdit.year(in: text) ?? ""
        default: text.trimmingCharacters(in: .newlines)
        }
    }

    /// Writes the text into the change. Nothing removes the field.
    func set(_ text: String, in change: inout TagEdit.Change) {
        let cleaned = TagEdit.clean(text)
        switch self {
        case .track: change.track = Int(cleaned) ?? 0
        case .title: change.title = cleaned
        case .artist: change.artist = cleaned
        case .album: change.album = cleaned
        case .year: change.year = TagEdit.year(in: cleaned) ?? ""
        }
    }
}

/// A cell of the tag table. The album's fields above the rows have no row, and a value written there goes into every
/// row.
struct TagCell: Hashable, Sendable, CustomStringConvertible {
    var row: Int?
    var field: TagField

    var description: String { "\(row.map(String.init) ?? "album") \(field.rawValue)" }
}

/// The tag table of ⌘I, of the Downloads list and of an album that downloads: rows of songs with a cell for each
/// field, selected by cells like a spreadsheet. Typing replaces the cell, and with several cells of a column selected
/// the text goes into each of them. Cells copy and paste between any columns, one value into many or a block into a
/// block of the same shape. Rows dragged into a new order are numbered 1…n. The edits wait, tinted, until they are
/// saved as one change for every song (`edits()`), and ⌘Z takes back the last one while they wait.
@MainActor final class TagTableModel: ObservableObject {
    enum Mode: Equatable {
        /// One album: its shared fields above the rows, rows numbered by their order.
        case album
        /// Songs of any album, from Recents or a few rows of an album.
        case songs
        /// The downloads that wait in the library for Keep.
        case downloads
    }

    enum Download: Equatable {
        case queued
        /// The part done, from 0 to 1.
        case downloading(Double)
        case failed
        /// A song that the library has already, which the album doesn't download again.
        case skipped
    }

    struct Row: Identifiable, Equatable {
        let id: String
        var url: URL?
        /// The tags of the file, or of the album's page while the song downloads.
        var original: TagEdit.Tags
        var values: [TagField: String]
        /// A song of an album that still downloads, nil once its file is there.
        var download: Download?
        /// The site that the song came from, like YouTube.
        var source: String?
        /// Values to offer in place of the ones the row has, which ⇥ takes.
        var suggestion: [TagField: String] = [:]
        /// Why the last save didn't write this song.
        var failure: String?
        var editable = true
        /// Single, Live or Album for the only song of an album, as picked: the file's mark until a pick changes it.
        var shelf: AlbumShelfMark?
        /// The album shows this song's cover, as picked or as its file says. On the sheet of Singles or Live, the shelf.
        var albumCover: Bool
        /// The row is on the sheet of a shelf, whose mark is another one than an album's.
        var onShelf = false {
            didSet { if onShelf != oldValue { albumCover = marked } }
        }
        /// A new picture for the album or the shelf, as JPEG, or empty data to remove the one that the file has.
        var picture: Data?
        /// The values that a cleanup replaced, by field, until the sheet is saved or closed, so the row can show what it
        /// held and put it back.
        var cleanedFrom: [TagField: String] = [:]

        init(id: String, url: URL?, tags: TagEdit.Tags, download: Download? = nil, source: String? = nil) {
            self.id = id
            self.url = url
            original = tags
            shelf = tags.shelf
            albumCover = tags.albumCover == true
            values = Dictionary(uniqueKeysWithValues: TagField.allCases.map { ($0, $0.value(of: tags)) })
            self.download = download
            self.source = source
            editable = url == nil || tags.editable
        }

        func value(_ field: TagField) -> String { values[field] ?? "" }
        func changed(_ field: TagField) -> Bool { TagEdit.clean(value(field)) != field.value(of: original) }
        var changed: Bool { TagField.allCases.contains { changed($0) } || shelfChanged || coverChanged }
        var coverChanged: Bool { albumCover != marked || picture != nil }
        /// The mark that the file has.
        var marked: Bool { (onShelf ? original.shelfCover : original.albumCover) == true }
        /// The album or the shelf shows a picture of its own, kept in this song's file.
        var hasPicture: Bool { picture.map { !$0.isEmpty } ?? (albumCover && marked && original.albumPicture != nil) }
        var shelfChanged: Bool { shelf != original.shelf }
        /// The file can keep Single, Live or Album: an M4A, or a song that still downloads as one.
        var markable: Bool { url == nil || TagEdit.markable.contains(original.format) }

        /// The song is on the shelf: its album names it, its mark puts it there, it has no album (Singles, or Live when
        /// its title says so, as the library groups it), or it came from that shelf (`from`) and still has the album and
        /// the mark of its file.
        func on(_ shelf: AlbumShelf, from: AlbumShelf?) -> Bool {
            if let named = AlbumShelf(albumTag: value(.album)) { return named == shelf }
            if let marked = self.shelf?.shelf { return marked == shelf }
            if AlbumShelves.isPlaceholder(TagEdit.clean(value(.album))) {
                return (AlbumShelves.isLive(value(.title)) ? AlbumShelf.live : .singles) == shelf
            }
            if self.shelf == .album { return false }
            return from == shelf && original.shelf == nil && !changed(.album)
        }

        /// What the rules of `AlbumShelves` read of the row, with the values typed into it.
        var entry: AlbumShelves.Entry {
            AlbumShelves.Entry(title: TagEdit.clean(value(.title)), artist: TagEdit.clean(value(.artist)), album: TagEdit.clean(value(.album)),
                               track: Int(TagEdit.clean(value(.track))) ?? 0, tagged: true, mark: shelf)
        }

        /// Single, Live or Album, as the song shows in the library while it is the only song of its album.
        var release: AlbumShelfMark { shelf ?? AlbumShelves.lone(entry) }
    }

    private struct Snapshot {
        var rows: [Row]
        var cover: Data?
        var coverImage: NSImage?
        var reordered: Bool
    }

    let mode: Mode
    /// The columns of the rows, left to right.
    let columns: [TagField]
    /// The album's fields above the rows, written into every row.
    let albumFields: [TagField]

    @Published private(set) var rows: [Row]
    @Published private(set) var selection: Set<TagCell> = []
    /// The cell that the keys act on, inside the selection.
    @Published private(set) var active: TagCell?
    /// The cell that an edit happens in, with the text that the edit starts with.
    @Published private(set) var editing: TagCell?
    @Published private(set) var draft = ""
    /// The edit started from a key, which replaced the text of the cell, rather than from Return or a double click.
    @Published private(set) var draftTyped = false
    /// A year cell whose menu of years is asked for, by Return, a double click, a typed key or a click on its chevron.
    /// A year is picked from that menu and never typed, so a year cell is never edited as text. The view that draws the
    /// cell shows the menu and clears this.
    @Published private(set) var yearMenu: TagCell?
    /// A new cover for every song, as JPEG, until it is saved.
    @Published private(set) var cover: Data?
    /// The cover that the tile shows: the new one, or the one the songs have.
    @Published var coverImage: NSImage?
    /// The rows were dragged into a new order, which numbers them.
    @Published private(set) var reordered = false
    /// The cells that the language model cleans up now.
    @Published private(set) var cleaning: Set<TagCell> = []
    /// Rows being dragged, and the place between rows where they would go, for the line that shows it.
    @Published var drag: (rows: [Int], to: Int)?
    /// A save or a Keep is running.
    @Published var busy = false
    /// The rows that are the only song of their album in the library, by id, which the sheet of ⌘I finds. The row of an
    /// album's sheet with one song counts without it.
    @Published var alone: Set<String> = []
    /// Singles or Live, for the sheet of a shelf of the library. Most of its songs sit there because they are alone in
    /// their album, not because of their album tag.
    var from: AlbumShelf? {
        didSet { for i in rows.indices { rows[i].onShelf = onShelf } }
    }
    /// The sheet of Singles or Live as a whole.
    var onShelf: Bool { from != nil && rows.count > 1 }
    /// The fields stand in a column, one under the other, as the tag sheet's inspector shows the album's fields and the
    /// fields of one song: ↑ and ↓ step through them, ↓ from the last of the album's fields goes to the first song, and
    /// ← and → leave them alone.
    var stacked = false

    /// The cell that a shift-click or a drag extends the selection from.
    private var anchor: TagCell?
    private var history: [Snapshot] = []
    /// Goes up with each step that ⌘Z can take back and with each ⌘Z, so a cover that arrives after Use can tell
    /// whether the step of Use is still the last one.
    private var generation = 0
    /// Called after each change of the values, which the Downloads list keeps until Keep.
    var onChange: () -> Void = {}
    /// Gives the keyboard back to the grid after an edit, set by the view that takes its keys.
    var focusGrid: () -> Void = {}
    /// The grid takes the keyboard as soon as it is in a window, for a sheet that asked before SwiftUI put it there.
    var gridWantsFocus = false
    var log: (String) -> Void = { _ in }

    init(mode: Mode, rows: [Row], columns: [TagField]? = nil, albumFields: [TagField]? = nil) {
        self.mode = mode
        self.rows = rows
        switch mode {
        case .album:
            self.columns = columns ?? [.track, .title, .artist]
            self.albumFields = albumFields ?? [.album, .year]
        case .songs:
            self.columns = columns ?? [.track, .title, .artist, .album, .year]
            self.albumFields = albumFields ?? []
        case .downloads:
            self.columns = columns ?? [.title, .artist, .album]
            self.albumFields = albumFields ?? []
        }
        let first = TagCell(row: rows.isEmpty ? nil : 0, field: self.columns.contains(.title) ? .title : self.columns[0])
        if !rows.isEmpty || !self.albumFields.isEmpty {
            let cell = rows.isEmpty ? TagCell(row: nil, field: self.albumFields[0]) : first
            selection = [cell]
            active = cell
            anchor = cell
        }
    }

    /// The rows of these songs, in the album's order for an album.
    static func rows(_ songs: [(url: URL, tags: TagEdit.Tags)], mode: Mode) -> [Row] {
        var rows = songs.map { Row(id: $0.url.path, url: $0.url, tags: $0.tags) }
        if mode == .album {
            rows.sort { a, b in
                let ad = a.original.disc ?? 1, bd = b.original.disc ?? 1
                if ad != bd { return ad < bd }
                let at = a.original.track ?? Int.max, bt = b.original.track ?? Int.max
                if at != bt { return at < bt }
                return (a.original.title ?? "").localizedStandardCompare(b.original.title ?? "") == .orderedAscending
            }
        }
        return rows
    }

    // MARK: Reading

    /// Rows can be dragged into a new order, which numbers them.
    var orders: Bool { mode == .album }

    func value(_ cell: TagCell) -> String {
        guard let row = cell.row else { return albumValue(cell.field) ?? "" }
        return rows.indices.contains(row) ? rows[row].value(cell.field) : ""
    }

    /// The value that every row has in this field, nil when they differ.
    func albumValue(_ field: TagField) -> String? {
        let values = Set(rows.map { TagEdit.clean($0.value(field)) })
        return values.count <= 1 ? values.first ?? "" : nil
    }

    func mixed(_ cell: TagCell) -> Bool { cell.row == nil && albumValue(cell.field) == nil }

    /// The cell holds a value that isn't saved yet.
    func changed(_ cell: TagCell) -> Bool {
        if let row = cell.row {
            guard rows.indices.contains(row) else { return false }
            return rows[row].changed(cell.field)
        }
        return rows.contains { $0.changed(cell.field) }
    }

    func suggestion(_ cell: TagCell) -> String? {
        guard let row = cell.row, rows.indices.contains(row), let value = rows[row].suggestion[cell.field] else { return nil }
        return TagEdit.clean(value) == TagEdit.clean(rows[row].value(cell.field)) ? nil : value
    }

    func editable(_ cell: TagCell) -> Bool {
        guard let row = cell.row else { return rows.contains(where: \.editable) }
        return rows.indices.contains(row) && rows[row].editable
    }

    /// The songs with a change that isn't saved yet.
    var changedRows: [Int] {
        rows.indices.filter { rows[$0].editable && (rows[$0].changed || cover != nil || reordered) }
    }

    var hasChanges: Bool { !changedRows.isEmpty }

    /// The rows that have a selected cell, or the row of the active cell.
    var selectedRows: [Int] {
        var picked = Set(selection.compactMap(\.row))
        if let row = active?.row { picked.insert(row) }
        return picked.filter { rows.indices.contains($0) }.sorted()
    }

    // MARK: Selection

    /// Every cell in the order that ⇥ steps through them: the album's fields, then each row left to right.
    private var order: [TagCell] {
        albumFields.map { TagCell(row: nil, field: $0) } + rows.indices.flatMap { row in columns.map { TagCell(row: row, field: $0) } }
    }

    /// The cells between two cells of the rows, both included.
    func block(_ a: TagCell, _ b: TagCell) -> Set<TagCell> {
        guard let ar = a.row, let br = b.row, let ac = columns.firstIndex(of: a.field), let bc = columns.firstIndex(of: b.field) else { return [b] }
        var cells = Set<TagCell>()
        for row in min(ar, br) ... max(ar, br) {
            for column in min(ac, bc) ... max(ac, bc) { cells.insert(TagCell(row: row, field: columns[column])) }
        }
        return cells
    }

    /// A click: the cell alone, the block from the anchor to it with Shift, or the cell added or taken away with ⌘.
    func click(_ cell: TagCell, shift: Bool = false, command: Bool = false) {
        if editing != nil { endEditing() }
        // The click of a double click that asked for this cell's menu of years keeps the request.
        if yearMenu != cell { yearMenu = nil }
        if shift, let anchor {
            selection = command ? selection.union(block(anchor, cell)) : block(anchor, cell)
        } else if command {
            if selection.contains(cell), selection.count > 1 {
                selection.remove(cell)
                if active == cell { active = selection.sorted(by: Self.reading).first }
                anchor = cell
                return
            }
            selection.insert(cell)
            anchor = cell
        } else {
            selection = [cell]
            anchor = cell
        }
        active = cell
    }

    /// The selection that a drag across the cells makes, from the cell that it started on, added to `base` for a drag
    /// that started with ⌘.
    func drag(from start: TagCell, to cell: TagCell, adding base: Set<TagCell> = []) {
        anchor = start
        selection = base.union(block(start, cell))
        active = cell
    }

    /// Selects every cell of these rows, as a click on their handles does.
    func selectRows(_ picked: [Int], adding: Bool = false) {
        let valid = picked.filter { rows.indices.contains($0) }
        guard let first = valid.first else { return }
        let cells = Set(valid.flatMap { row in columns.map { TagCell(row: row, field: $0) } })
        selection = adding ? selection.union(cells) : cells
        let field = columns.contains(.title) ? TagField.title : columns[0]
        active = TagCell(row: first, field: field)
        anchor = active
    }

    func selectAll() {
        guard !rows.isEmpty else { return }
        selectRows(Array(rows.indices))
    }

    /// The arrows: one cell over, or the block grows with Shift. ↑ from the first row goes to the album's fields.
    func move(_ dx: Int, _ dy: Int, extend: Bool = false) {
        if editing != nil { endEditing() }
        guard let from = active else { return select(order.first) }
        if stacked, let to = stackedMove(from, dy: dy, extend: extend) { return select(to) }
        var to = from
        if let row = from.row {
            let column = columns.firstIndex(of: from.field) ?? 0
            let newRow = row + dy
            if newRow < 0, !albumFields.isEmpty, !extend {
                to = TagCell(row: nil, field: albumFields[min(column, albumFields.count - 1)])
            } else {
                to = TagCell(row: min(max(newRow, 0), max(rows.count - 1, 0)), field: columns[min(max(column + dx, 0), columns.count - 1)])
            }
        } else {
            let index = albumFields.firstIndex(of: from.field) ?? 0
            if dy > 0, !rows.isEmpty {
                to = TagCell(row: 0, field: columns[min(index, columns.count - 1)])
            } else {
                to = TagCell(row: nil, field: albumFields[min(max(index + dx, 0), albumFields.count - 1)])
            }
        }
        if extend, from.row != nil, to.row != nil, let anchor, anchor.row != nil {
            selection = block(anchor, to)
            active = to
        } else {
            select(to)
        }
    }

    /// The arrows over fields that stand in a column. Nil for the rows of an album's table, which move as a grid.
    private func stackedMove(_ from: TagCell, dy: Int, extend: Bool) -> TagCell? {
        let title = columns.contains(.title) ? TagField.title : columns[0]
        if from.row == nil {
            guard let index = albumFields.firstIndex(of: from.field), dy != 0 else { return from }
            if index + dy >= albumFields.count, !rows.isEmpty { return TagCell(row: 0, field: title) }
            return TagCell(row: nil, field: albumFields[min(max(index + dy, 0), albumFields.count - 1)])
        }
        if albumFields.isEmpty, rows.count == 1 {
            guard let index = columns.firstIndex(of: from.field), dy != 0 else { return from }
            return TagCell(row: 0, field: columns[min(max(index + dy, 0), columns.count - 1)])
        }
        if from.row == 0, dy < 0, !extend, let last = albumFields.last { return TagCell(row: nil, field: last) }
        return nil
    }

    private func select(_ cell: TagCell?) {
        guard let cell else { return }
        if yearMenu != cell { yearMenu = nil }
        selection = [cell]
        active = cell
        anchor = cell
    }

    /// ⇥ and ⇧⇥: the next cell, after taking the suggestion of this one when it has one.
    func next(_ by: Int = 1, take: Bool = true) {
        let edited = editing != nil
        if let editing { commit(draft, at: editing) }
        // A cell that was just typed into keeps what was typed.
        if take, !edited, by > 0, let cell = active, let suggested = suggestion(cell) {
            set(suggested, cells: [cell])
            rows[cell.row!].suggestion[cell.field] = nil
            log("tag table: took the suggestion for \(cell.field.rawValue)")
        }
        let all = order
        guard !all.isEmpty else { return }
        guard let cell = active, let at = all.firstIndex(of: cell) else { return select(all.first) }
        select(all[((at + by) % all.count + all.count) % all.count])
    }

    // MARK: Editing

    /// Return or a double click: the cell's text, to change, or the menu of years of a year cell.
    func beginEdit() {
        guard let cell = active, editable(cell), rows.isEmpty == false || cell.row == nil else { return }
        if cell.field == .year { return openYearMenu(cell) }
        editing = cell
        draft = value(cell)
        draftTyped = false
    }

    /// A key typed on a cell that isn't edited: the text replaces the cell's. A key on a year cell opens its menu.
    func type(_ text: String) {
        guard let cell = active, editable(cell) else { return }
        if cell.field == .year { return openYearMenu(cell) }
        if cell.field.numeric, !text.allSatisfy(\.isNumber) { return }
        // Keys typed fast reach the table before its field takes the keyboard, and go after the first one.
        if editing == cell, draftTyped {
            draft += text
            return
        }
        editing = cell
        draft = text
        draftTyped = true
    }

    /// The text of the field while it is edited, kept so ⇥ and a click elsewhere save it.
    func update(draft text: String) {
        draft = text
    }

    /// Ends an edit and writes its text: into every selected cell of the edited column, or into the cell alone.
    func commit(_ text: String, at cell: TagCell? = nil) {
        guard let cell = cell ?? editing else { return }
        editing = nil
        draftTyped = false
        guard text != value(cell) || mixed(cell) else { return }
        var targets: [TagCell] = [cell]
        if selection.contains(cell), cell.row != nil {
            targets = selection.filter { $0.field == cell.field && $0.row != nil }.sorted(by: Self.reading)
        }
        set(text, cells: targets)
        log("tag table: wrote \(cell.field.rawValue) into \(targets.count) cell\(targets.count == 1 ? "" : "s")")
    }

    /// Escape in a field: the cell keeps its text.
    func cancelEdit() {
        editing = nil
        draftTyped = false
    }

    /// A click elsewhere or an arrow ends the edit and keeps what was typed.
    func endEditing() {
        guard let editing else { return }
        commit(draft, at: editing)
    }

    /// Delete on cells that aren't edited: they become empty.
    func clearSelection() {
        let cells = selection.isEmpty ? Array(active.map { [$0] } ?? []) : selection.sorted(by: Self.reading)
        set("", cells: cells)
    }

    // MARK: Years

    /// Asks the view that draws a year cell to show the cell's menu of years.
    func openYearMenu(_ cell: TagCell) {
        guard cell.field == .year, editable(cell), !rows.isEmpty else { return }
        if editing != nil { endEditing() }
        yearMenu = cell
    }

    /// The menu of years closed, with a pick or without one.
    func closedYearMenu() {
        yearMenu = nil
    }

    /// The cells that a year picked at `cell` goes into: every selected year cell of its column, or the cell alone, as
    /// with a typed value.
    func yearTargets(_ cell: TagCell) -> [TagCell] {
        guard selection.contains(cell), cell.row != nil else { return [cell] }
        return selection.filter { $0.field == cell.field && $0.row != nil }.sorted(by: Self.reading)
    }

    /// The year that every cell of `yearTargets` holds, empty for none, and nil while they differ, so the menu of
    /// years shows no checkmark then.
    func year(at cell: TagCell) -> String? {
        let values = Set(yearTargets(cell).filter(editable).map { mixed($0) ? nil : TagEdit.clean(value($0)) })
        guard values.count == 1, let only = values.first else { return nil }
        return only
    }

    /// A year picked from the menu of a year cell, or None for no year, written into every cell of `yearTargets` as one
    /// step that ⌘Z takes back. Unlike `commit`, a pick of the year that the cell holds still writes it into the other
    /// selected cells.
    func pickYear(_ year: String, at cell: TagCell) {
        yearMenu = nil
        let targets = yearTargets(cell)
        set(year, cells: targets)
        log("tag table: picked \(year.isEmpty ? "no year" : year) for \(targets.count) cell\(targets.count == 1 ? "" : "s")")
    }

    /// Writes a value into cells, as one step that ⌘Z takes back. A value of the album's fields goes into every row,
    /// a track that isn't a number and a year without one are left out, and a year keeps only its four digits.
    func set(_ text: String, cells: [TagCell]) {
        set(cells.map { ($0, text) })
    }

    /// With `cleanup`, each row keeps the value that it held before, the first time a cleanup changes it.
    private func set(_ pairs: [(TagCell, String)], cleanup: Bool = false) {
        var next = rows
        var wrote = false
        for (cell, text) in pairs {
            guard cell.field.accepts(text) else { continue }
            let cleaned = cell.field.stored(text)
            let targets = cell.row.map { [$0] } ?? Array(next.indices)
            for row in targets where next.indices.contains(row) && next[row].editable {
                guard next[row].values[cell.field] != cleaned else { continue }
                if cleanup, next[row].cleanedFrom[cell.field] == nil { next[row].cleanedFrom[cell.field] = next[row].value(cell.field) }
                next[row].values[cell.field] = cleaned
                next[row].failure = nil
                wrote = true
            }
        }
        guard wrote else { return }
        remember()
        rows = next
        onChange()
    }

    /// Cleans up `fields` of the rows (every row without `picked`) with the language model, from the title and the
    /// artist that each row holds, as one step that ⌘Z takes back.
    func clean(_ fields: [TagField], rows picked: [Int]? = nil) async {
        let targets = (picked ?? Array(rows.indices)).filter { rows.indices.contains($0) && rows[$0].editable }
        let cells = targets.flatMap { row in fields.map { TagCell(row: row, field: $0) } }.filter { !cleaning.contains($0) }
        guard !cells.isEmpty else { return }
        cleaning.formUnion(cells)
        defer { cleaning.subtract(cells) }
        // Every row is asked about at once, so a whole album is cleaned up in the few calls of an album add.
        let asked = Set(cells.compactMap(\.row)).sorted().filter { rows.indices.contains($0) }
        let ids = asked.map { rows[$0].id }
        let typed = asked.map { TagSuggest.Typed(title: rows[$0].values[.title] ?? "", artist: rows[$0].values[.artist], file: rows[$0].url) }
        let answers = await TagSuggest.cleaned(typed)
        var pairs: [(TagCell, String)] = []
        for (place, row) in asked.enumerated() {
            guard let names = answers[place], let now = rows.firstIndex(where: { $0.id == ids[place] }) else { continue }
            for field in fields where cells.contains(TagCell(row: row, field: field)) {
                if let text = field == .title ? names.title : names.artist, !text.isEmpty { pairs.append((TagCell(row: now, field: field), text)) }
            }
        }
        set(pairs, cleanup: true)
        log("tag table: a cleanup of \(cells.count) cell\(cells.count == 1 ? "" : "s") answered for \(pairs.count)")
    }

    /// The value that a cleanup replaced in the cell, while the cell holds another one. A field of the album's
    /// fields has one when the cleanup replaced the same value in every row that it changed.
    func cleanedOriginal(_ cell: TagCell) -> String? {
        guard let row = cell.row else {
            let originals = Set(rows.indices.compactMap { cleanedOriginal(TagCell(row: $0, field: cell.field)) })
            return originals.count == 1 ? originals.first : nil
        }
        guard rows.indices.contains(row), let original = rows[row].cleanedFrom[cell.field] else { return nil }
        return TagEdit.clean(original) == TagEdit.clean(rows[row].value(cell.field)) ? nil : original
    }

    /// The cells of the rows whose value a cleanup replaced, among `cells`. A cell of the album's fields stands for
    /// that field in every row.
    func cleanedCells(_ cells: [TagCell]) -> [TagCell] {
        cells.flatMap { cell in cell.row == nil ? rows.indices.map { TagCell(row: $0, field: cell.field) } : [cell] }
            .filter { cleanedOriginal($0) != nil && editable($0) }
    }

    /// Puts back the values that a cleanup replaced in the cells, as one step that ⌘Z takes back.
    func restoreCleaned(_ cells: [TagCell]) {
        var next = rows
        var restored = 0
        for cell in cleanedCells(cells) {
            guard let row = cell.row, next.indices.contains(row), next[row].editable, let original = next[row].cleanedFrom[cell.field] else { continue }
            next[row].values[cell.field] = original
            next[row].cleanedFrom[cell.field] = nil
            next[row].failure = nil
            restored += 1
        }
        guard restored > 0 else { return }
        if let editing, cells.contains(editing) { cancelEdit() }
        remember()
        rows = next
        onChange()
        log("tag table: put back \(restored) value\(restored == 1 ? "" : "s") from before a cleanup")
    }

    private func remember() {
        generation += 1
        history.append(Snapshot(rows: rows, cover: cover, coverImage: coverImage, reordered: reordered))
        if history.count > 100 { history.removeFirst() }
    }

    /// ⌘Z: the last change that isn't saved yet goes back. False with nothing to take back.
    @discardableResult
    func undo() -> Bool {
        if editing != nil {
            cancelEdit()
            return true
        }
        guard let last = history.popLast() else { return false }
        generation += 1
        let ids = rows.map(\.id)
        rows = last.rows
        cover = last.cover
        coverImage = last.coverImage
        reordered = last.reordered
        if ids != rows.map(\.id) { selection = selection.filter { $0.row.map { rows.indices.contains($0) } ?? true } }
        onChange()
        log("tag table: took back a change")
        return true
    }

    var canUndo: Bool { !history.isEmpty }

    /// Rows went away (kept or removed), so the changes before can't be taken back onto them.
    func forgetHistory() { history = [] }

    /// The values of some fields of the rows, which the Downloads list keeps between launches.
    func restore(_ values: [String: [TagField: String]]) {
        for index in rows.indices {
            guard let kept = values[rows[index].id] else { continue }
            for (field, value) in kept { rows[index].values[field] = value }
        }
    }

    // MARK: Copy and paste

    /// The selected cells as text: a block as rows of values with tabs between them, other cells one per line.
    func copy() -> String {
        let cells = (selection.isEmpty ? Set(active.map { [$0] } ?? []) : selection).sorted(by: Self.reading)
        guard !cells.isEmpty else { return "" }
        let tableCells = cells.filter { $0.row != nil }
        if tableCells.count == cells.count, let first = tableCells.first, let last = tableCells.last, block(first, last) == Set(cells) {
            let rowsInBlock = Set(cells.compactMap(\.row)).sorted()
            return rowsInBlock.map { row in
                cells.filter { $0.row == row }.map { value($0) }.joined(separator: "\t")
            }.joined(separator: "\n")
        }
        return cells.map { value($0) }.joined(separator: "\n")
    }

    /// Pastes text into the selected cells: one value into every one of them, as many values as cells in their
    /// order, or a block from the cell that is selected alone.
    func paste(_ text: String) {
        if editing != nil { endEditing() }
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
        let grid = lines.map { $0.components(separatedBy: "\t") }
        let flat = grid.flatMap { $0 }
        let targets = (selection.isEmpty ? Set(active.map { [$0] } ?? []) : selection).sorted(by: Self.reading)
        guard !flat.isEmpty, !targets.isEmpty else { return }
        var pairs: [(TagCell, String)] = []
        if flat.count == 1 {
            pairs = targets.map { ($0, flat[0]) }
        } else if targets.count == flat.count {
            pairs = Array(zip(targets, flat))
        } else if targets.count == 1, let start = targets.first, let row = start.row, let column = columns.firstIndex(of: start.field) {
            for (i, line) in grid.enumerated() where rows.indices.contains(row + i) {
                for (j, text) in line.enumerated() where columns.indices.contains(column + j) {
                    pairs.append((TagCell(row: row + i, field: columns[column + j]), text))
                }
            }
            selection = Set(pairs.map(\.0))
        } else {
            pairs = targets.enumerated().map { ($1, flat[$0 % flat.count]) }
        }
        set(pairs)
        log("tag table: pasted \(flat.count) value\(flat.count == 1 ? "" : "s") into \(pairs.count) cell\(pairs.count == 1 ? "" : "s")")
    }

    // MARK: Order

    /// Moves rows to the place before row `to` (or after the last), and numbers every row 1…n in the new order.
    func moveRows(_ picked: [Int], to: Int) {
        guard orders else { return }
        let moving = picked.filter { rows.indices.contains($0) }.sorted()
        guard !moving.isEmpty else { return }
        let target = min(max(to, 0), rows.count)
        let moved = moving.map { rows[$0] }
        var rest = rows.indices.filter { !moving.contains($0) }.map { rows[$0] }
        let insert = target - moving.filter { $0 < target }.count
        rest.insert(contentsOf: moved, at: min(max(insert, 0), rest.count))
        guard rest.map(\.id) != rows.map(\.id) else { return }
        remember()
        for index in rest.indices { rest[index].values[.track] = String(index + 1) }
        rows = rest
        reordered = true
        let now = moved.compactMap { row in rows.firstIndex { $0.id == row.id } }
        selectRows(now)
        onChange()
        log("tag table: moved \(moved.count) row\(moved.count == 1 ? "" : "s"), numbered 1 to \(rows.count)")
    }

    // MARK: Singles and Live

    /// The songs whose Album Singles and Live go into: every song under the album's fields, or the selected rows of a
    /// table with an Album column. Empty in a table without either.
    var shelfRows: [Int] {
        if albumFields.contains(.album) { return Array(rows.indices) }
        return columns.contains(.album) ? selectedRows : []
    }

    /// Every song of `shelfRows` that can be edited is on the shelf: its album names it, its mark puts it there, or
    /// the sheet is the shelf's and the song still has the album and the mark of its file.
    func onShelf(_ shelf: AlbumShelf) -> Bool {
        let picked = shelfRows.filter { rows[$0].editable }
        return !picked.isEmpty && picked.allSatisfy { rows[$0].on(shelf, from: from) }
    }

    /// Singles or Live as the album of the songs, which puts them on that shelf of their artist, as one step that ⌘Z
    /// takes back. Songs that have it already go back to the album of their file, or to none when the file names the
    /// shelf, which lets the library decide. A song that is on the shelf only by the library's rules takes the Album
    /// mark instead, when its file can keep one.
    func toggleShelf(_ shelf: AlbumShelf) {
        if editing != nil { endEditing() }
        let picked = shelfRows.filter { rows[$0].editable }
        guard !picked.isEmpty else { return }
        let off = onShelf(shelf)
        var next = rows
        for row in picked {
            guard off else {
                next[row].values[.album] = shelf.title
                continue
            }
            if AlbumShelf(albumTag: next[row].value(.album)) == shelf {
                let original = TagField.album.value(of: next[row].original)
                next[row].values[.album] = AlbumShelf(albumTag: original) == shelf ? "" : original
            }
            if next[row].markable, next[row].on(shelf, from: from) { next[row].shelf = .album }
        }
        guard next != rows else { return }
        remember()
        rows = next
        onChange()
        log("tag table: \(off ? "took \(picked.count) songs off" : "put \(picked.count) songs in") \(shelf.title)")
    }

    // MARK: Single, Live or Album

    /// The rows that Single, Live and Album go into: the song of an album's sheet with one song, or the selected rows of
    /// a table of songs when each of them is the only song of its album. Empty otherwise, and Singles and Live as the
    /// album are offered instead.
    var releaseRows: [Int] {
        let picked: [Int]
        switch mode {
        case .album: picked = rows.count == 1 ? [0] : []
        case .songs:
            let candidates = rows.count == 1 ? [0] : selectedRows
            picked = candidates.allSatisfy { alone.contains(rows[$0].id) } ? candidates : []
        case .downloads: picked = []
        }
        // A song that the library has already, or one that failed, is never written by the add, so it keeps no pick.
        guard !picked.isEmpty, picked.allSatisfy({ rows[$0].markable && rows[$0].editable && rows[$0].download != .skipped && rows[$0].download != .failed })
        else { return [] }
        return picked
    }

    /// Every row of `releaseRows` shows as this in the library.
    func isRelease(_ mark: AlbumShelfMark) -> Bool {
        let picked = releaseRows
        return !picked.isEmpty && picked.allSatisfy { rows[$0].release == mark }
    }

    /// Single, Live or Album for the rows of `releaseRows`, as one step that ⌘Z takes back. A pick that the song shows
    /// as without a mark removes the mark, so the song joins its album once more of its songs are added.
    func setRelease(_ mark: AlbumShelfMark) {
        if editing != nil { endEditing() }
        let picked = releaseRows
        let marks = picked.map { AlbumShelves.mark(for: mark, rows[$0].entry) }
        guard zip(picked, marks).contains(where: { rows[$0.0].shelf != $0.1 }) else { return }
        remember()
        for (row, new) in zip(picked, marks) { rows[row].shelf = new }
        onChange()
        log("tag table: \(mark.rawValue) for \(picked.count) song\(picked.count == 1 ? "" : "s")")
    }

    // MARK: The Release menu

    /// The songs that the Release menu in the Album field acts on: Single, Live or Album marks for the only song of an
    /// album, or Singles and Live as the album of the others.
    var offersRelease: Bool { !playlist && (!releaseRows.isEmpty || !shelfRows.isEmpty) }

    /// The songs are the songs of one playlist, whose Release menu shows Playlist and can't be changed.
    var playlist: Bool { from == nil && PlaylistSongs.arePlaylist(rows.map(\.original.albumLink)) }

    /// The menu acts on one song, so its shelf is named "Single" rather than "Singles".
    var releaseOfOne: Bool { (releaseRows.isEmpty ? shelfRows : releaseRows).count == 1 }

    /// What the Release menu shows as picked: nil while the songs differ.
    var release: AlbumShelfMark? {
        if !releaseRows.isEmpty { return AlbumShelfMark.allCases.first { isRelease($0) } }
        let picked = shelfRows.filter { rows[$0].editable }
        guard !picked.isEmpty else { return nil }
        if onShelf(.singles) { return .single }
        if onShelf(.live) { return .live }
        return picked.contains { row in AlbumShelf.allCases.contains { rows[row].on($0, from: from) } } ? nil : .album
    }

    /// A pick of the Release menu, which writes what the pills wrote: the mark of an album's only song, or Singles and
    /// Live as the album of the others. Album takes the songs off their shelf, as one step that ⌘Z takes back. A song
    /// that is left without an album name stays on its shelf in the library, so its Album field opens for typing one.
    /// True when that field opened.
    @discardableResult
    func pickRelease(_ mark: AlbumShelfMark) -> Bool {
        guard !playlist else { return false }
        if !releaseRows.isEmpty {
            setRelease(mark)
            return false
        }
        if let shelf = mark.shelf {
            if !onShelf(shelf) { toggleShelf(shelf) }
            return false
        }
        if editing != nil { endEditing() }
        let picked = shelfRows.filter { rows[$0].editable }
        var next = rows
        for row in picked {
            for shelf in AlbumShelf.allCases where next[row].on(shelf, from: from) {
                if AlbumShelf(albumTag: next[row].value(.album)) == shelf {
                    let original = TagField.album.value(of: next[row].original)
                    next[row].values[.album] = AlbumShelf(albumTag: original) != nil ? "" : original
                }
                if next[row].markable, next[row].on(shelf, from: from) { next[row].shelf = .album }
            }
        }
        if next != rows {
            remember()
            rows = next
            onChange()
            log("tag table: took \(picked.count) songs off their shelf")
        }
        guard let unnamed = picked.first(where: { AlbumShelves.isPlaceholder(TagEdit.clean(rows[$0].value(.album))) }),
              let cell = suggestedCells.first(where: { $0.field == .album }) ?? (columns.contains(.album) ? TagCell(row: unnamed, field: .album) : nil)
        else { return false }
        click(cell)
        beginEdit()
        return true
    }

    // MARK: Cover

    /// A new cover for every song, from an image in any format that ImageIO reads. False when the image can't be read.
    @discardableResult
    /// A new cover. With the step that Use returned, the cover joins that step while it is still the last one, so one ⌘Z
    /// takes back the suggestion's fields and its cover.
    func setCover(_ image: Data, joining step: Int? = nil) -> Bool {
        guard let jpeg = TagEdit.cover(from: image) else { return false }
        let target = takesPicture ? rows.firstIndex { $0.editable && $0.albumCover } ?? rows.firstIndex(where: \.editable) : nil
        if takesPicture, target == nil { return false }
        if step == nil || step != generation { remember() }
        if let target {
            mark(target)
            rows[target].picture = jpeg
        } else {
            cover = jpeg
        }
        coverImage = NSImage(data: jpeg)
        onChange()
        log("tag table: new cover of \(jpeg.count) bytes")
        return true
    }

    /// One of the different covers that the songs of an album carry.
    struct AlbumCover: Identifiable {
        /// The row that gets the mark when this cover is picked.
        let id: String
        /// Every row with this picture.
        let rows: [String]
        let image: NSImage
    }

    /// The different covers of an album's songs, once they were read. The sheet offers them when there are several.
    @Published var covers: [AlbumCover] = []

    /// A new image becomes the picture of the album or the shelf, and its songs keep their covers: for Singles and Live,
    /// whose songs each have the cover of the single they came from, and for an album whose songs carry several covers.
    var takesPicture: Bool { onShelf || covers.count > 1 || hasPicture }
    /// The album or the shelf shows a picture of its own, with the edits so far.
    var hasPicture: Bool { rows.contains(where: \.hasPicture) }
    /// The picker has something to offer: another cover, or the songs' only one in place of the picture.
    var picksCover: Bool { covers.count > 1 || !covers.isEmpty && hasPicture }

    /// The mark on one row alone, with the picture that belonged to the mark before taken away.
    private func mark(_ index: Int?) {
        for i in rows.indices where rows[i].editable {
            rows[i].albumCover = i == index
            rows[i].picture = rows[i].marked && rows[i].original.albumPicture != nil ? Data() : nil
        }
    }

    /// Reads the covers of an album's songs, and the picture that the album or the shelf shows in their place.
    func readCovers() async {
        guard onShelf || mode == .album && rows.count > 1 else { return }
        let files = rows.compactMap { row in row.url.map { (row.id, $0) } }
        let groups = await Task.detached(priority: .userInitiated) { await CoverPrint.groups(files) { await TagEdit.cover(of: $0) } }.value
        covers = groups.compactMap { group in
            // The mark goes into a song's file, so a cover that only sits in files that can't be written isn't offered.
            guard let mark = group.ids.first(where: { id in rows.first { $0.id == id }?.editable == true }),
                  let image = CabinetCovers.small(group.data, pixels: CabinetCovers.pixels)
            else { return nil }
            return AlbumCover(id: mark, rows: group.ids, image: CabinetCovers.image(image))
        }
        guard cover == nil, !rows.contains(where: \.coverChanged) else { return }
        if let url = rows.first(where: \.hasPicture)?.url, let picture = await TagEdit.albumPicture(of: url), let image = NSImage(data: picture) {
            coverImage = image
        } else if let shown = albumCover ?? covers.first {
            coverImage = shown.image
        }
    }

    /// The cover that the album shows with the edits so far, among several: the picked one, else the first.
    var albumCover: AlbumCover? {
        guard covers.count > 1 else { return nil }
        let picked = rows.first(where: \.albumCover)?.id
        return covers.first { $0.rows.contains(picked ?? "") } ?? covers.first
    }

    /// The album shows this cover after the next save. A new image for every song that isn't saved yet goes.
    func pickCover(_ picked: AlbumCover) {
        guard picked.id != albumCover?.id || cover != nil || hasPicture else { return }
        remember()
        mark(rows.firstIndex { $0.id == picked.id })
        cover = nil
        coverImage = picked.image
        onChange()
        log("tag table: the cover of \(picked.rows.count) of \(rows.count) songs picked for the album")
    }

    // MARK: Suggestions

    /// The cells that a suggestion of the tag sheet fills: the album's fields of an album, or the fields of its one song.
    var suggestedCells: [TagCell] {
        albumFields.isEmpty ? (rows.count == 1 ? columns.map { TagCell(row: 0, field: $0) } : []) : albumFields.map { TagCell(row: nil, field: $0) }
    }

    /// The suggestion has a value that differs from the cell's.
    func offers(_ change: TagEdit.Change) -> Bool {
        suggestedCells.contains { cell in
            guard let value = cell.field.value(of: change), !value.isEmpty else { return false }
            return TagEdit.clean(value) != TagEdit.clean(self.value(cell))
        }
    }

    /// Use of a suggestion: its values go into the cells of `suggestedCells`, as one step that ⌘Z takes back.
    /// Fills in the suggestion as one step of ⌘Z. Returns that step, for the cover that arrives after it, or nil when
    /// nothing changed.
    @discardableResult
    func accept(_ change: TagEdit.Change) -> Int? {
        if editing != nil { endEditing() }
        let before = generation
        set(suggestedCells.compactMap { cell in
            guard let value = cell.field.value(of: change), !value.isEmpty else { return nil }
            return (cell, value)
        })
        log("tag table: took a suggestion")
        return generation == before ? nil : generation
    }

    /// The suggestions of a row, best first: Noiseblend's match, the page, then the file name. Each field takes the
    /// value of the best suggestion that has one.
    func suggest(_ suggestions: [TagSuggest.Suggestion], for id: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let ranked = suggestions.sorted { Self.rank($0.source) < Self.rank($1.source) }
        var picked: [TagField: String] = [:]
        for suggestion in ranked {
            for field in TagField.allCases where picked[field] == nil {
                if let value = field.value(of: suggestion.change), !value.isEmpty { picked[field] = value }
            }
        }
        rows[index].suggestion = picked.filter { TagEdit.clean($0.value) != TagEdit.clean(rows[index].value($0.key)) }
    }

    private static func rank(_ source: TagSuggest.Suggestion.Source) -> Int {
        source.rank
    }

    // MARK: Saving

    /// The changes as one edit for each song that has one: the values that differ from the file, the numbers of a new
    /// order with the count, and the new cover.
    func edits() -> [TagEdit.Edit] {
        rows.indices.compactMap { index -> TagEdit.Edit? in
            let row = rows[index]
            guard let url = row.url, row.editable else { return nil }
            let change = change(of: index)
            return change.isEmpty ? nil : TagEdit.Edit(url: url, change: change)
        }
    }

    /// The change of one row, whatever its file.
    func change(of index: Int) -> TagEdit.Change {
        let row = rows[index]
        var change = TagEdit.Change()
        for field in TagField.allCases where row.changed(field) { field.set(row.value(field), in: &change) }
        if row.shelfChanged { change.shelf = row.shelf?.rawValue ?? "" }
        if reordered {
            change.track = index + 1
            change.trackCount = rows.count
        }
        if row.albumCover != row.marked {
            if row.onShelf { change.shelfCover = row.albumCover } else { change.albumCover = row.albumCover }
        }
        change.albumPicture = row.picture
        if let cover { change.cover = cover }
        return change
    }

    /// After a save: the rows take the files' new places and tags, and the rows that weren't written show why.
    func saved(_ result: TagEdit.Result) {
        for done in result.done {
            guard let index = rows.firstIndex(where: { row in row.url.map { Self.same($0, done.from) } ?? false }) else { continue }
            var row = Row(id: rows[index].id, url: done.to, tags: done.after, source: rows[index].source)
            row.suggestion = rows[index].suggestion
            row.onShelf = onShelf
            rows[index] = row
        }
        for failed in result.failed {
            guard let index = rows.firstIndex(where: { $0.url.map { Self.same($0, failed.url) } ?? false }) else { continue }
            rows[index].failure = failed.failure.message
        }
        if result.failed.isEmpty {
            history = []
            cover = nil
            reordered = false
        }
        onChange()
    }

    /// The file of a song that downloaded, for a row that showed the album's page until then. The values typed
    /// before stay over the file's tags.
    func arrived(_ id: String, url: URL, tags: TagEdit.Tags) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let old = rows[index]
        var row = Row(id: id, url: url, tags: tags, source: old.source)
        for field in TagField.allCases where old.changed(field) { row.values[field] = old.value(field) }
        if old.shelfChanged { row.shelf = old.shelf }
        row.onShelf = old.onShelf
        if old.coverChanged {
            row.albumCover = old.albumCover
            row.picture = old.picture
        }
        row.suggestion = old.suggestion
        row.cleanedFrom = old.cleanedFrom
        rows[index] = row
    }

    func setFailure(_ id: String, _ message: String?) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].failure = message
    }

    func setDownload(_ id: String, _ download: Download?) {
        guard let index = rows.firstIndex(where: { $0.id == id }), rows[index].download != download else { return }
        rows[index].download = download
        // The add doesn't write a song that the library has already, so what is typed into it would never be saved.
        if download == .skipped { rows[index].editable = false }
    }

    /// The values typed into each row that differ from its file, by row, for the Downloads list to keep.
    var typed: [String: [TagField: String]] {
        var kept: [String: [TagField: String]] = [:]
        for row in rows {
            let fields = TagField.allCases.filter { row.changed($0) }
            if !fields.isEmpty { kept[row.id] = Dictionary(uniqueKeysWithValues: fields.map { ($0, row.value($0)) }) }
        }
        return kept
    }

    /// Replaces the rows, as the Downloads list does when downloads come and go, keeping the selection on the same
    /// songs.
    func replace(rows next: [Row]) {
        let activeID = active?.row.flatMap { rows.indices.contains($0) ? rows[$0].id : nil }
        let field = active?.field
        let ids = Set(selection.compactMap { cell in cell.row.flatMap { rows.indices.contains($0) ? "\(rows[$0].id)|\(cell.field.rawValue)" : nil } })
        // The rows that stay keep the values that a cleanup replaced in them.
        let originals = Dictionary(rows.map { ($0.id, $0.cleanedFrom) }) { first, _ in first }
        var next = next
        for index in next.indices where next[index].cleanedFrom.isEmpty { next[index].cleanedFrom = originals[next[index].id] ?? [:] }
        rows = next
        selection = Set(rows.indices.flatMap { row in columns.compactMap { ids.contains("\(rows[row].id)|\($0.rawValue)") ? TagCell(row: row, field: $0) : nil } })
        if let activeID, let row = rows.firstIndex(where: { $0.id == activeID }), let field {
            active = TagCell(row: row, field: field)
        } else if !rows.isEmpty {
            active = TagCell(row: 0, field: columns.contains(.title) ? .title : columns[0])
            if selection.isEmpty, let active { selection = [active] }
        } else {
            active = nil
            selection = []
        }
        anchor = active
        if let editing, editing.row.map({ !rows.indices.contains($0) }) ?? false { cancelEdit() }
    }

    /// The two paths name the same file, with the links of their folders resolved, also after the file moved away.
    nonisolated static func same(_ a: URL, _ b: URL) -> Bool {
        func key(_ url: URL) -> String { TagEdit.resolved(url.deletingLastPathComponent()).appending(path: url.lastPathComponent).path }
        return TagEdit.samePath(key(a), key(b))
    }

    /// Cells in reading order: the album's fields first, then row by row, left to right.
    nonisolated static func reading(_ a: TagCell, _ b: TagCell) -> Bool {
        switch (a.row, b.row) {
        case (nil, nil): return TagField.allCases.firstIndex(of: a.field)! < TagField.allCases.firstIndex(of: b.field)!
        case (nil, _): return true
        case (_, nil): return false
        case let (ar?, br?):
            if ar != br { return ar < br }
            return TagField.allCases.firstIndex(of: a.field)! < TagField.allCases.firstIndex(of: b.field)!
        }
    }
}
