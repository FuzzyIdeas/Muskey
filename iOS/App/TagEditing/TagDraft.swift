import Foundation

/// A field of the tag editor, in the order that the iPad's table shows its columns.
enum TagField: String, CaseIterable, Codable, Hashable, Sendable {
    case track, title, artist, album, year

    var name: String {
        switch self {
        case .track: "Track"
        case .title: "Title"
        case .artist: "Artist"
        case .album: "Album"
        case .year: "Year"
        }
    }

    /// The fields that an album's songs share, which the Edit sheet of an album shows once for all of them.
    static let albumWide: [TagField] = [.album, .artist, .year]
    /// The album-wide fields that a suggestion fills in. The artist stays out, since the suggestion is the match of
    /// one song, and a song with a guest names more than the album's artist.
    static let albumSuggested: [TagField] = [.album, .year]

    var numeric: Bool { self == .track }
    /// Picked from a list of years instead of typed: the wheel on the iPhone and in the iPad's popover.
    var picked: Bool { self == .year }

    /// The text that this field keeps of a typed or pasted text: a year field keeps only a four-digit year.
    func accepted(_ text: String) -> String {
        picked ? TagEdit.year(in: text) ?? "" : text
    }

    /// The text of this field in `tags`, as the editor shows it. A date tag shows only its year.
    func text(in tags: TagEdit.Tags) -> String {
        switch self {
        case .track: tags.track.map(String.init) ?? ""
        case .title: tags.title ?? ""
        case .artist: tags.artist ?? ""
        case .album: tags.album ?? ""
        case .year: TagEdit.year(in: tags.year) ?? ""
        }
    }

    /// Writes `text` into `change`. An empty text removes the field.
    func write(_ text: String, into change: inout TagEdit.Change) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .track: change.track = Int(value) ?? 0
        case .title: change.title = value
        case .artist: change.artist = value
        case .album: change.album = value
        case .year: change.year = TagEdit.year(in: value) ?? ""
        }
    }

    /// The value of this field in a suggestion, nil when the suggestion says nothing about it.
    func text(in change: TagEdit.Change) -> String? {
        switch self {
        case .track: change.track.map(String.init)
        case .title: change.title
        case .artist: change.artist
        case .album: change.album
        case .year: change.year.map { TagEdit.year(in: $0) ?? "" }
        }
    }
}

/// One song in the tag editor: the tags that its file has, and the text of each field now.
struct TagRow: Identifiable, Equatable, Sendable {
    /// `Song.id`.
    let id: String
    var tags: TagEdit.Tags
    var values: [TagField: String]
    /// Set by a new order of the rows: the number of songs, written as the track count.
    var trackCount: Int?
    /// A new cover as JPEG, or empty data to remove the cover.
    var cover: Data?
    /// The album shows this song's cover, as picked or as its file says. For Singles or Live as a whole, the shelf.
    var albumCover = false
    /// The row is one of a shelf that is edited as a whole, whose mark is another one than an album's.
    let onShelf: Bool
    /// A new picture for the album or the shelf, as JPEG, or empty data to remove the one that the file has.
    var picture: Data?
    /// Why the tags of this song can't be edited, or why the last save left it alone.
    var error: String?
    /// Single, Live or Album for the only song of an album, as picked: the file's mark until a pick changes it.
    var shelf: AlbumShelfMark?
    /// The text that a cleanup replaced, by field, until the sheet is saved or closed, so the row can show what it held
    /// and put it back.
    var cleanedFrom: [TagField: String] = [:]

    init(id: String, tags: TagEdit.Tags, error: String? = nil, onShelf: Bool = false) {
        self.id = id
        self.tags = tags
        self.onShelf = onShelf
        shelf = tags.shelf
        albumCover = (onShelf ? tags.shelfCover : tags.albumCover) == true
        values = Dictionary(uniqueKeysWithValues: TagField.allCases.map { ($0, $0.text(in: tags)) })
        self.error = error ?? (tags.editable ? nil : "Tags can't be read")
    }

    var editable: Bool { tags.editable }

    /// The mark that the file has.
    var marked: Bool { (onShelf ? tags.shelfCover : tags.albumCover) == true }
    /// The file has a picture that the album or the shelf shows.
    var savedPicture: Bool { marked && tags.albumPicture != nil }
    /// The same with the edits so far.
    var hasPicture: Bool { picture.map { !$0.isEmpty } ?? (albumCover && savedPicture) }

    /// The row of a shelf that is edited as a whole.
    func onAShelf() -> TagRow { TagRow(id: id, tags: tags, error: error, onShelf: true) }

    subscript(_ field: TagField) -> String {
        get { values[field] ?? "" }
        set { values[field] = newValue }
    }

    /// What a save writes into this song's file: the fields whose text changed, the new order and the new cover.
    var change: TagEdit.Change {
        var change = TagEdit.Change()
        for field in TagField.allCases where self[field].trimmingCharacters(in: .whitespacesAndNewlines) != field.text(in: tags) {
            field.write(self[field], into: &change)
        }
        if let trackCount, trackCount != tags.trackCount {
            change.trackCount = trackCount
            change.track = Int(self[.track]) ?? 0
        }
        if shelf != tags.shelf { change.shelf = shelf?.rawValue ?? "" }
        if albumCover != marked {
            if onShelf { change.shelfCover = albumCover } else { change.albumCover = albumCover }
        }
        change.albumPicture = picture
        change.cover = cover
        return change
    }

    var changed: Bool { editable && !change.isEmpty }

    /// The file can keep Single, Live or Album.
    var markable: Bool { TagEdit.markable.contains(tags.format) }

    /// What the rules of `AlbumShelves` read of the row, with the text typed into it.
    var entry: AlbumShelves.Entry {
        let text = { (field: TagField) in self[field].trimmingCharacters(in: .whitespacesAndNewlines) }
        return AlbumShelves.Entry(title: text(.title), artist: text(.artist), album: text(.album), track: Int(text(.track)) ?? 0, tagged: true,
                                  mark: shelf)
    }

    /// Single, Live or Album, as the song shows in the library while it is the only song of its album.
    var release: AlbumShelfMark { shelf ?? AlbumShelves.lone(entry) }

    /// The row is on the shelf: its album names it, its mark puts it there, it has no album (Singles, or Live when its
    /// title says so, as the library groups it), or it came from that shelf (`from`) and still has the album and the
    /// mark of its file.
    func on(_ shelf: AlbumShelf, from: AlbumShelf?) -> Bool {
        if let named = AlbumShelf(albumTag: self[.album]) { return named == shelf }
        if let marked = self.shelf?.shelf { return marked == shelf }
        if AlbumShelves.isPlaceholder(self[.album]) { return (AlbumShelves.isLive(self[.title]) ? AlbumShelf.live : .singles) == shelf }
        if self.shelf == .album { return false }
        return from == shelf && tags.shelf == nil && self[.album] == TagField.album.text(in: tags)
    }
}

/// A cell of the iPad's table.
struct TagCell: Hashable, Sendable {
    let row: String
    let field: TagField
}

/// The edits of the Edit sheet and of the iPad's table before a save: the rows of the songs, the cells picked in the
/// table, and the steps that ⌘Z takes back before anything is saved.
///
/// Typing with several cells picked writes the text into all of them. Copy takes the picked cells in reading order,
/// and Paste writes them into the picked cells of any column: one value goes into every cell, several go in order and
/// start over when there are more cells. A new order of the rows numbers the tracks 1…n.
struct TagDraft: Equatable, Sendable {
    var rows: [TagRow]
    var selection: Set<TagCell> = []
    /// The cell that a Shift-tap picks from, and that the keys move from.
    var anchor: TagCell?
    /// The rows were put in a new order since the last save.
    private(set) var reordered = false
    private var history: [[TagRow]] = []
    private var orderHistory: [Bool] = []

    init(rows: [TagRow] = []) {
        self.rows = rows
    }

    static func == (a: TagDraft, b: TagDraft) -> Bool {
        a.rows == b.rows && a.selection == b.selection && a.anchor == b.anchor && a.reordered == b.reordered
    }

    var changed: Bool { rows.contains(where: \.changed) }
    var canUndo: Bool { !history.isEmpty }

    func index(of id: String) -> Int? { rows.firstIndex { $0.id == id } }

    subscript(_ cell: TagCell) -> String {
        get { index(of: cell.row).map { rows[$0][cell.field] } ?? "" }
    }

    /// Remembers the rows before a change, for ⌘Z. A field that starts being typed into calls it once, so ⌘Z takes
    /// back the whole text typed into it.
    mutating func checkpoint() {
        history.append(rows)
        orderHistory.append(reordered)
        if history.count > 50 {
            history.removeFirst()
            orderHistory.removeFirst()
        }
    }

    /// Writes several fields of several rows as one step that ⌘Z takes back.
    mutating func set(_ values: [(row: String, field: TagField, text: String)]) {
        let changing = values.filter { value in index(of: value.row).map { rows[$0].editable && rows[$0][value.field] != value.text } ?? false }
        guard !changing.isEmpty else { return }
        checkpoint()
        for value in changing { set(value.text, row: value.row, field: value.field, remember: false) }
    }

    mutating func undo() {
        guard let rows = history.popLast() else { return }
        self.rows = rows
        reordered = orderHistory.popLast() ?? false
    }

    // MARK: Typing

    /// Sets one cell. A row that can't be edited keeps its text.
    mutating func set(_ text: String, row id: String, field: TagField, remember: Bool = true) {
        let text = field.accepted(text)
        guard let i = index(of: id), rows[i].editable, rows[i][field] != text else { return }
        if remember { checkpoint() }
        rows[i][field] = text
    }

    /// Type once for all: the text goes into every picked cell, or into `cell` when it isn't picked.
    mutating func type(_ text: String, at cell: TagCell, remember: Bool = true) {
        let cells = selection.contains(cell) && selection.count > 1 ? Array(selection) : [cell]
        guard cells.contains(where: { c in index(of: c.row).map { rows[$0].editable && rows[$0][c.field] != c.field.accepted(text) } ?? false }) else { return }
        if remember { checkpoint() }
        for c in cells { set(text, row: c.row, field: c.field, remember: false) }
    }

    // MARK: Cleanup

    /// Writes the text of a cleanup as one step that ⌘Z takes back. Each row keeps the text that a field held before the
    /// first cleanup that changed it, until the sheet is saved or closed. A cleanup that changes nothing leaves no step.
    mutating func clean(_ values: [(row: String, field: TagField, text: String)]) {
        let changing = values.filter { value in
            index(of: value.row).map { rows[$0].editable && rows[$0][value.field] != value.field.accepted(value.text) } ?? false
        }
        guard !changing.isEmpty else { return }
        checkpoint()
        for value in changing {
            guard let i = index(of: value.row) else { continue }
            if rows[i].cleanedFrom[value.field] == nil { rows[i].cleanedFrom[value.field] = rows[i][value.field] }
            set(value.text, row: value.row, field: value.field, remember: false)
        }
    }

    /// The text that a cleanup replaced in the cell, while the cell holds other text.
    func cleanedOriginal(_ cell: TagCell) -> String? {
        guard let i = index(of: cell.row), let original = rows[i].cleanedFrom[cell.field] else { return nil }
        let trimmed = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return trimmed(original) == trimmed(rows[i][cell.field]) ? nil : original
    }

    /// Puts back the text that a cleanup replaced in the cell, as one step that ⌘Z takes back.
    mutating func restoreCleaned(_ cell: TagCell) {
        guard let original = cleanedOriginal(cell), let i = index(of: cell.row), rows[i].editable else { return }
        checkpoint()
        rows[i][cell.field] = original
        rows[i].cleanedFrom[cell.field] = nil
    }

    // MARK: Album

    /// The text that every editable row has in `field`, or nil when they differ ("Mixed").
    func shared(_ field: TagField) -> String? {
        let values = Set(rows.filter(\.editable).map { $0[field] })
        return values.count <= 1 ? (values.first ?? "") : nil
    }

    /// Writes `text` into `field` of every row, for the album-wide fields of an album's Edit sheet.
    mutating func setAll(_ field: TagField, _ text: String, remember: Bool = true) {
        let text = field.accepted(text)
        guard rows.contains(where: { $0.editable && $0[field] != text }) else { return }
        if remember { checkpoint() }
        for i in rows.indices where rows[i].editable { rows[i][field] = text }
    }

    // MARK: Singles and Live

    /// Every editable row of `ids` (every row for nil) is on the shelf: its album names the shelf, its mark puts it
    /// there, or the sheet was opened on that shelf (`from`) and the row still has the album and the mark of its file.
    /// Most songs of Singles and Live sit there because they are alone in their album, not because of their album tag.
    func onShelf(_ shelf: AlbumShelf, rows ids: Set<String>? = nil, from: AlbumShelf? = nil) -> Bool {
        let picked = rows.filter { $0.editable && (ids?.contains($0.id) ?? true) }
        return !picked.isEmpty && picked.allSatisfy { $0.on(shelf, from: from) }
    }

    /// Singles or Live as the album of these rows (every row for nil), which puts them on that shelf of their artist.
    /// Rows that have it already go back to the album of their file, or to none when the file names the shelf. A row
    /// that is on the shelf only by the library's rules takes the Album mark instead, when its file can keep one.
    mutating func toggleShelf(_ shelf: AlbumShelf, rows ids: Set<String>? = nil, from: AlbumShelf? = nil) {
        let off = onShelf(shelf, rows: ids, from: from)
        checkpoint()
        for i in rows.indices where rows[i].editable && (ids?.contains(rows[i].id) ?? true) {
            guard off else {
                rows[i][.album] = shelf.title
                continue
            }
            let original = TagField.album.text(in: rows[i].tags)
            if AlbumShelf(albumTag: rows[i][.album]) == shelf {
                rows[i][.album] = AlbumShelf(albumTag: original) == shelf ? "" : original
            }
            if rows[i].markable, rows[i].on(shelf, from: from) { rows[i].shelf = .album }
        }
    }

    // MARK: Single, Live or Album

    /// Every editable row of `ids` shows as this in the library.
    func isRelease(_ mark: AlbumShelfMark, rows ids: Set<String>) -> Bool {
        let picked = rows.filter { $0.editable && ids.contains($0.id) }
        return !picked.isEmpty && picked.allSatisfy { $0.release == mark }
    }

    /// Single, Live or Album for the rows of `ids`. A pick that a song shows as without a mark removes the mark, so the
    /// song joins its album once more of its songs are added.
    mutating func setRelease(_ mark: AlbumShelfMark, rows ids: Set<String>) {
        let marks = rows.indices.filter { rows[$0].editable && ids.contains(rows[$0].id) }.map { ($0, AlbumShelves.mark(for: mark, rows[$0].entry)) }
        guard marks.contains(where: { rows[$0.0].shelf != $0.1 }) else { return }
        checkpoint()
        for (i, new) in marks { rows[i].shelf = new }
    }

    // MARK: The Release menu

    /// What the Release menu at the end of the Album field shows for the rows of `ids` (every row for nil): Single, Live
    /// or Album for `alone`, songs that are each the only one of their album, or the shelf that the album of the others
    /// puts them on. Nil while the rows differ.
    func release(rows ids: Set<String>? = nil, alone: Set<String>, from: AlbumShelf?) -> AlbumShelfMark? {
        if !alone.isEmpty { return AlbumShelfMark.allCases.first { isRelease($0, rows: alone) } }
        let picked = rows.filter { $0.editable && (ids?.contains($0.id) ?? true) }
        guard !picked.isEmpty else { return nil }
        if onShelf(.singles, rows: ids, from: from) { return .single }
        if onShelf(.live, rows: ids, from: from) { return .live }
        return picked.contains { row in AlbumShelf.allCases.contains { row.on($0, from: from) } } ? nil : .album
    }

    /// A pick of the Release menu, which writes what the pills wrote: the mark of `alone`, or Singles and Live as the
    /// album of the others. Album takes the rows off their shelf. A row that is left without an album name stays on its
    /// shelf in the library, so its id comes back for its Album field to open.
    mutating func pickRelease(_ mark: AlbumShelfMark, rows ids: Set<String>? = nil, alone: Set<String>, from: AlbumShelf?) -> String? {
        if !alone.isEmpty {
            setRelease(mark, rows: alone)
            return nil
        }
        if let shelf = mark.shelf {
            if !onShelf(shelf, rows: ids, from: from) { toggleShelf(shelf, rows: ids, from: from) }
            return nil
        }
        var next = rows
        for i in next.indices where next[i].editable && (ids?.contains(next[i].id) ?? true) {
            for shelf in AlbumShelf.allCases where next[i].on(shelf, from: from) {
                if AlbumShelf(albumTag: next[i][.album]) == shelf {
                    let original = TagField.album.text(in: next[i].tags)
                    next[i][.album] = AlbumShelf(albumTag: original) != nil ? "" : original
                }
                if next[i].markable, next[i].on(shelf, from: from) { next[i].shelf = .album }
            }
        }
        if next != rows {
            checkpoint()
            rows = next
        }
        return rows.first { $0.editable && (ids?.contains($0.id) ?? true) && AlbumShelves.isPlaceholder($0[.album]) }?.id
    }

    /// A new cover for every row, or empty data to remove it.
    mutating func setCover(_ jpeg: Data, rows ids: [String]? = nil) {
        checkpoint()
        for i in rows.indices where rows[i].editable && (ids?.contains(rows[i].id) ?? true) { rows[i].cover = jpeg }
    }

    /// The album shows the cover of the song `id`. A new cover for every song that isn't saved yet goes.
    mutating func pickCover(of id: String) {
        guard let i = index(of: id), rows[i].editable, !rows[i].albumCover || rows.contains(where: { $0.cover != nil || $0.hasPicture }) else { return }
        checkpoint()
        for i in rows.indices where rows[i].editable {
            rows[i].albumCover = rows[i].id == id
            rows[i].picture = rows[i].savedPicture ? Data() : nil
            rows[i].cover = nil
        }
    }

    /// A new picture for the album or the shelf, kept in the file of its picked song, so every song keeps its cover.
    /// Empty data takes the picture away, and the cover picked before shows again.
    mutating func setPicture(_ jpeg: Data) {
        guard let target = rows.firstIndex(where: { $0.editable && $0.albumCover }) ?? rows.firstIndex(where: \.editable) else { return }
        checkpoint()
        for i in rows.indices where rows[i].editable {
            rows[i].albumCover = jpeg.isEmpty ? rows[i].marked : i == target
            rows[i].picture = rows[i].savedPicture ? Data() : nil
            rows[i].cover = nil
        }
        if !jpeg.isEmpty { rows[target].picture = jpeg }
    }

    /// The fields of a suggestion, written into one row or, with `albumOnly`, the album-wide fields of every row.
    mutating func accept(_ change: TagEdit.Change, row id: String?, albumOnly: Bool = false) {
        checkpoint()
        for i in rows.indices where rows[i].editable && (id == nil || rows[i].id == id) {
            for field in albumOnly ? TagField.albumSuggested : TagField.allCases {
                if let text = field.text(in: change) { rows[i][field] = text }
            }
        }
    }

    // MARK: Order

    /// Moves rows, as a drag by their handle does, and numbers the tracks 1…n in the new order.
    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var moved = rows
        let picked = source.sorted().map { moved[$0] }
        for i in source.sorted(by: >) { moved.remove(at: i) }
        let before = source.filter { $0 < destination }.count
        moved.insert(contentsOf: picked, at: destination - before)
        guard moved.map(\.id) != rows.map(\.id) else { return }
        checkpoint()
        rows = moved
        renumber()
        reordered = true
    }

    mutating func move(_ id: String, by offset: Int) {
        guard let i = index(of: id) else { return }
        let target = min(max(i + offset, 0), rows.count - 1)
        guard target != i else { return }
        move(fromOffsets: IndexSet(integer: i), toOffset: target > i ? target + 1 : target)
    }

    private mutating func renumber() {
        for i in rows.indices where rows[i].editable {
            rows[i][.track] = String(i + 1)
            rows[i].trackCount = rows.count
        }
    }

    // MARK: Picking cells

    /// The picked cells in reading order: row by row, and left to right inside a row.
    var orderedSelection: [TagCell] {
        let rowOrder = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.id, $0) })
        let fieldOrder = Dictionary(uniqueKeysWithValues: TagField.allCases.enumerated().map { ($1, $0) })
        return selection.sorted { a, b in
            let ra = rowOrder[a.row] ?? 0, rb = rowOrder[b.row] ?? 0
            return ra != rb ? ra < rb : (fieldOrder[a.field] ?? 0) < (fieldOrder[b.field] ?? 0)
        }
    }

    /// A tap picks one cell, ⌘ adds or takes away one, and ⇧ picks the rectangle from the anchor.
    mutating func pick(_ cell: TagCell, extend: Bool = false, toggle: Bool = false) {
        if toggle {
            if selection.contains(cell) { selection.remove(cell) } else { selection.insert(cell) }
            anchor = cell
        } else if extend, let anchor {
            selection = rectangle(from: anchor, to: cell)
        } else {
            selection = [cell]
            anchor = cell
        }
    }

    /// The cells between two corners, as a drag across cells picks them.
    func rectangle(from a: TagCell, to b: TagCell) -> Set<TagCell> {
        guard let ra = index(of: a.row), let rb = index(of: b.row),
              let fa = TagField.allCases.firstIndex(of: a.field), let fb = TagField.allCases.firstIndex(of: b.field) else { return [b] }
        var cells: Set<TagCell> = []
        for r in min(ra, rb) ... max(ra, rb) {
            for f in min(fa, fb) ... max(fa, fb) { cells.insert(TagCell(row: rows[r].id, field: TagField.allCases[f])) }
        }
        return cells
    }

    /// The cell next to the anchor, for the arrow keys, ⇥ and ↩. Nil at an edge.
    func neighbour(of cell: TagCell, rows dr: Int, columns dc: Int) -> TagCell? {
        guard let r = index(of: cell.row), let f = TagField.allCases.firstIndex(of: cell.field) else { return nil }
        var row = r + dr, column = f + dc
        let columns = TagField.allCases.count
        // ⇥ past the last column goes on to the next row.
        if dr == 0, column >= columns, r + 1 < rows.count { row = r + 1; column = 0 }
        if dr == 0, column < 0, r > 0 { row = r - 1; column = columns - 1 }
        guard rows.indices.contains(row), (0 ..< columns).contains(column) else { return nil }
        return TagCell(row: rows[row].id, field: TagField.allCases[column])
    }

    // MARK: Copy and paste

    /// The text of the picked cells in reading order.
    func copy() -> [String] { orderedSelection.map { self[$0] } }

    /// The picked cells as rows of tab-separated text, for the system clipboard.
    func copyText() -> String {
        var lines: [String] = []
        var last: String?
        for cell in orderedSelection {
            if cell.row != last { lines.append(self[cell]) } else { lines[lines.count - 1] += "\t" + self[cell] }
            last = cell.row
        }
        return lines.joined(separator: "\n")
    }

    /// Text from the clipboard as values: a cell per tab and per line.
    static func values(from text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).flatMap { $0.split(separator: "\t", omittingEmptySubsequences: false) }
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    /// Writes copied values into the picked cells, in any column. One value goes into every cell; several go in
    /// reading order and start over when there are more cells. With one cell picked, the values go down the column
    /// from it, one per row.
    mutating func paste(_ values: [String]) {
        guard !values.isEmpty, !selection.isEmpty else { return }
        var targets = orderedSelection
        if targets.count == 1, values.count > 1, let first = targets.first, let start = index(of: first.row) {
            targets = rows[start...].prefix(values.count).map { TagCell(row: $0.id, field: first.field) }
        }
        checkpoint()
        for (n, cell) in targets.enumerated() {
            set(values[n % values.count], row: cell.row, field: cell.field, remember: false)
        }
    }

    // MARK: Saving

    /// The rows with a change to write.
    var edits: [(id: String, change: TagEdit.Change)] {
        rows.filter(\.changed).map { ($0.id, $0.change) }
    }

    /// After a save: each row starts again from the tags that its file has now.
    mutating func saved(_ rows: [TagRow]) {
        self.rows = rows
        history = []
        orderHistory = []
        reordered = false
        let ids = Set(rows.map(\.id))
        selection = selection.filter { ids.contains($0.row) }
        if let anchor, !ids.contains(anchor.row) { self.anchor = nil }
    }
}
