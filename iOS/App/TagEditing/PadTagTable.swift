import SwiftUI
import UIKit

/// The tag table of a wide iPad window: a row for each song, with rows tall enough for a finger. A tap picks a cell and
/// a second tap edits it; ⇧ or ⌘ with a tap, or a drag from a picked cell, picks more. Typing with several cells picked
/// writes the text into all of them, and Copy and Paste work across columns. A drag by a row's handle puts the songs
/// in a new order, which numbers the tracks 1…n. With a hardware keyboard: arrows, ⇥ and ↩ move and edit, ⌘↩ saves,
/// ⌘Z undoes, ⌘C and ⌘V copy and paste, and ⎋ stops editing a cell.
struct PadTagTable: View {
    @Bindable var editor: TagEditor
    var closed: (Bool) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var editing: TagCell?
    @State private var asking = false
    @State private var saved = false
    @State private var shaken = false
    @State private var dragging: (id: String, start: Int, offset: CGFloat)?
    @State private var frames: [TagCell: CGRect] = [:]
    @State private var clipboard: (text: String, values: [String])?
    /// The text of the open field: what every picked cell holds, or nothing when they differ.
    @State private var fieldText = ""
    @State private var lastCommand = Date.distantPast
    @State private var fieldMixed = false
    /// The year cell whose wheel is open in a popover.
    @State private var yearCell: TagCell?
    /// The far corner of a selection that ⇧ and the arrows grow from the anchor.
    @State private var corner: TagCell?
    @FocusState private var tableFocused: Bool
    @FocusState private var fieldFocused: TagCell?

    static let rowHeight: CGFloat = 52
    private static let space = "tag-table"

    var body: some View {
        VStack(spacing: 0) {
            bar
            GeometryReader { geometry in
                let widths = Self.widths(geometry.size.width - 40, years: editor.draft.rows.map { TagField.year.text(in: $0.tags) })
                VStack(spacing: 0) {
                    header(widths)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(editor.draft.rows.enumerated()), id: \.element.id) { index, row in
                                rowView(row, index: index, widths: widths)
                            }
                        }
                        .coordinateSpace(name: Self.space)
                        .onPreferenceChange(TagCellFrames.self) { frames = $0 }
                        .padding(.bottom, 20)
                    }
                    .scrollDismissesKeyboard(.never)
                }
                .padding(.horizontal, 20)
            }
            // Keys are worth showing only while a hardware keyboard is connected.
            if TagKeyHints.keyboard {
                TagKeyHints(hints: [("arrows", "move"), ("⇥", "next cell"), ("↩", "edit"), ("⇧ or ⌘ tap", "picks more cells"),
                                    ("typing", "fills every picked cell"), ("⌘C", "copy"), ("⌘V", "paste"), ("⌘↩", "save"), ("⌘Z", "undo")])
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.card)
            }
        }
        .background(Theme.background)
        // Edit interactions keep the arrows and ⇥ for the cells, rather than for moving the focus between views.
        .focusable(interactions: .edit)
        .focused($tableFocused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in key(press) }
        // Edit > Copy and Paste in the menu bar, and their ⌘C and ⌘V.
        .copyable(copyCommand())
        .pasteDestination(for: String.self) { texts in pasteCommand(texts) } validator: { texts in
            editing == nil && !editor.draft.selection.isEmpty ? texts : []
        }
        .task {
            await editor.load()
            if let first = editor.draft.rows.first { editor.draft.pick(TagCell(row: first.id, field: .title)) }
            tableFocused = true
        }
        .onAppear { model.tagEditorOpen = true }
        .onDisappear {
            model.tagEditorOpen = false
            closed(saved)
        }
        .onReceive(NotificationCenter.default.publisher(for: .muskeyArtistCompleted)) { note in
            // The whole name that an Artist cell completed, which goes into every picked cell, as typing does.
            guard let cell = editing, cell.field.completesArtists, let text = note.userInfo?["text"] as? String, text != fieldText else { return }
            fieldText = text
            editor.draft.type(text, at: cell, remember: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .muskeyShake)) { _ in
            if editor.canUndo || editor.draft.canUndo { shaken = true }
        }
        .alert("Undo Tag Edit", isPresented: $shaken) {
            Button("Undo") { Task { await editor.undo() } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Unsaved tag edits", isPresented: $asking, titleVisibility: .visible) {
            Button("Save") {
                Task {
                    await editor.save()
                    saved = true
                    dismiss()
                }
            }
            Button("Discard Edits", role: .destructive) { dismiss() }
        }
    }

    // MARK: Bar

    private var bar: some View {
        HStack(spacing: 12) {
            Button { close() } label: {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).frame(width: 40, height: 40).background(Theme.fill, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close tag editor")
            .accessibilityIdentifier("tag-close")
            .keyboardShortcut(editing == nil ? .cancelAction : nil)
            if editor.isAlbum, editor.shelf == nil {
                AlbumCoverTile(editor: editor, size: 40)
                    .padding(.trailing, 4)
                    .disabled(editor.loading)
            }
            Text(title)
                .font(Theme.font(19, .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Spacer()
            Button("Copy") { once(copy) }
                .keyboardShortcut("c", modifiers: .command)
                .accessibilityIdentifier("tag-copy-key")
                .disabled(editing != nil || editor.draft.selection.isEmpty)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            Button("Paste") { once(paste) }
                .keyboardShortcut("v", modifiers: .command)
                .accessibilityIdentifier("tag-paste-key")
                .disabled(editing != nil || editor.draft.selection.isEmpty)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            if editor.canUndo || editor.draft.canUndo {
                Button("Undo") { once(undo) }
                    .font(Theme.font(16, .medium))
                    .keyboardShortcut("z", modifiers: .command)
                    .accessibilityIdentifier("tag-undo")
            }
            Button { once(save) } label: {
                Text("Save").font(Theme.font(16, .semibold)).padding(.horizontal, 18).frame(height: 40)
                    .background(editor.changed ? Color(Theme.honey) : Theme.fill, in: Capsule())
                    .foregroundStyle(editor.changed ? Color(Theme.honeyInk) : Theme.muted)
            }
            .buttonStyle(.plain)
            .disabled(!editor.changed || editor.saving)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityIdentifier("tag-save")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    /// The songs that Singles and Live go into: the rows of the picked cells.
    private var shelfRows: Set<String> {
        Set(editor.draft.selection.map(\.row)).union(editor.draft.anchor.map { [$0.row] } ?? [])
    }

    private var title: String {
        if case let .album(name) = editor.mode { return name }
        // The songs of one album, opened from one of them, are named by the album that they had when the table opened,
        // so the title stays put while the Album column is edited.
        let albums = Set(editor.songs.map(\.album))
        if albums.count == 1, let album = albums.first, !album.isEmpty { return album }
        return "\(editor.draft.rows.count) songs"
    }

    private func save() {
        editing = nil
        Task {
            await editor.save()
            saved = true
            tableFocused = true
        }
    }

    private func undo() {
        Task { await editor.undo() }
    }

    /// Runs a key command once: it can reach the table from its button's shortcut and from the table's keys both.
    private func once(_ action: () -> Void) {
        guard Date().timeIntervalSince(lastCommand) > 0.25 else { return }
        lastCommand = Date()
        action()
    }

    private func close() {
        if editing != nil {
            editing = nil
            tableFocused = true
            return
        }
        if editor.changed { asking = true } else { dismiss() }
    }

    // MARK: Columns

    /// The width of the handle and of each column.
    struct Widths {
        var handle: CGFloat = 40
        var columns: [TagField: CGFloat]
    }

    /// The Year column is as wide as the longest year that the files hold, since a file can hold a whole date there.
    static func widths(_ total: CGFloat, years: [String] = []) -> Widths {
        let fixed: [TagField: CGFloat] = [.track: 56, .year: yearWidth(years)]
        let shares: [TagField: CGFloat] = [.title: 2, .artist: 1.5, .album: 1.5]
        let left = max(0, total - 40 - fixed.values.reduce(0, +))
        var columns = fixed
        let sum = shares.values.reduce(0, +)
        for (field, share) in shares { columns[field] = left * share / sum }
        return Widths(columns: columns)
    }

    /// The width of a year cell that shows each of these values whole, with its padding, and at least 76 points.
    static func yearWidth(_ years: [String]) -> CGFloat {
        let plain = UIFont.systemFont(ofSize: 15, weight: .regular)
        let font = plain.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 15) } ?? plain
        let widest = years.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
        return max(76, min(widest + 24, 200))
    }

    private func header(_ widths: Widths) -> some View {
        HStack(spacing: 0) {
            // The wand above the handles cleans up every song's title.
            ZStack {
                if editor.canClean {
                    MagicButton(label: MagicButton.allHelp, working: !editor.cleaning.isEmpty, disabled: editor.saving) {
                        finishEditing(moving: 0)
                        Task { await editor.clean([.title], rows: editor.draft.rows.map(\.id)) }
                    }
                }
            }
            .frame(width: widths.handle)
            ForEach(TagField.allCases, id: \.self) { field in
                // The tag icon sits right after the column's name, so it reads as that column's, apart from the Release
                // menu at the end of the Album column.
                HStack(spacing: 2) {
                    Text(field == .track ? "#" : field.name)
                        .font(Theme.font(12, .semibold))
                        .foregroundStyle(Theme.muted)
                    if !alternatives(field).isEmpty { suggestedMenu(field) }
                }
                .padding(.leading, 10)
                .frame(width: widths.columns[field] ?? 80, alignment: .leading)
                .overlay(alignment: .trailing) {
                    if field == .album { releaseMenu.padding(.trailing, 6) }
                }
            }
        }
        .frame(height: 30)
    }

    /// The table that opened from one song's Edit tags suggests for that song, like the Edit sheet does. The table of an
    /// album suggests for every song.
    private var suggestedRow: TagRow? { editor.isAlbum ? nil : editor.row }

    /// Only the album and the year: a title suggested over a column of several songs' titles reads as meant for all.
    private func alternatives(_ field: TagField) -> [TagSuggest.Alternative] {
        TagField.albumSuggested.contains(field) ? editor.alternatives(field, row: suggestedRow) : []
    }

    /// The suggested values of a column, as a tag icon in its header: a pick writes the value into every song of an
    /// album, or into the song that the table opened from. The value that those songs hold has the checkmark.
    private func suggestedMenu(_ field: TagField) -> some View {
        let current = suggestedRow.map { $0[field] } ?? editor.draft.shared(field) ?? ""
        return Menu {
            ForEach(alternatives(field)) { alternative in
                Toggle(isOn: Binding(get: { alternative.text == current }, set: { _ in
                    finishEditing(moving: 0)
                    editor.pick(alternative.text, field: field, row: suggestedRow)
                    Haptics.tap()
                })) {
                    Text(alternative.text)
                    Text(alternative.sourceNames)
                }
            }
        } label: {
            Image(systemName: "tag")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.muted)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("tag-table-\(field.rawValue)-suggestions")
        .accessibilityLabel("Suggested values")
    }

    /// Album, Single or Live for the picked songs, as an icon in the Album column's header.
    private var releaseMenu: some View {
        let ids = shelfRows
        let alone = editor.releaseRows(ids)
        return TagReleaseMenu(current: ids.isEmpty ? nil : editor.draft.release(rows: ids, alone: alone, from: editor.shelf), one: ids.count == 1, room: 0, playlist: editor.isPlaylist(ids.isEmpty ? nil : ids)) { mark in
            finishEditing(moving: 0)
            guard !ids.isEmpty else { return }
            if let id = editor.draft.pickRelease(mark, rows: ids, alone: alone, from: editor.shelf) {
                startEditing(TagCell(row: id, field: .album))
            }
        }
        .disabled(ids.isEmpty)
    }

    // MARK: Rows

    private func rowView(_ row: TagRow, index: Int, widths: Widths) -> some View {
        let lifted = dragging?.id == row.id
        return HStack(spacing: 0) {
            // The songs of Singles and Live come from several albums, so they have no order to drag.
            Group { if editor.reorders { handle(row, index: index) } else { Color.clear } }
                .frame(width: widths.handle, height: Self.rowHeight)
            ForEach(TagField.allCases, id: \.self) { field in
                cell(TagCell(row: row.id, field: field), row: row)
                    .frame(width: widths.columns[field] ?? 80, height: Self.rowHeight)
            }
        }
        .overlay(alignment: .trailing) {
            if let error = row.error {
                Text(error)
                    .font(Theme.font(12, .semibold))
                    .foregroundStyle(Theme.redText)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(Theme.redTint, in: Capsule())
                    .padding(.trailing, 8)
                    .allowsHitTesting(false)
            }
        }
        .background(index.isMultiple(of: 2) || lifted ? Theme.card : Theme.card.opacity(0.6))
        // A lifted row hides the rows that it passes over.
        .background(lifted ? Theme.background : .clear)
        .overlay(alignment: .bottom) { Theme.separator.frame(height: 0.5) }
        .opacity(row.editable ? 1 : 0.55)
        .offset(y: lifted ? dragging?.offset ?? 0 : 0)
        .scaleEffect(lifted ? 1.01 : 1)
        .shadow(color: lifted ? Theme.shadow : .clear, radius: 14, y: 6)
        .zIndex(lifted ? 1 : 0)
        .overlay(alignment: .top) {
            if let line = dropLine, line == index {
                Color(Theme.honey).frame(height: 3).offset(y: -1.5).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if let line = dropLine, line == editor.draft.rows.count, index == editor.draft.rows.count - 1 {
                Color(Theme.honey).frame(height: 3).offset(y: 1.5).allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tag-row-\(index)")
    }

    /// The gap that a dragged row lands in, as the index of the row under it.
    private var dropLine: Int? {
        guard let dragging else { return nil }
        let target = Self.target(start: dragging.start, offset: dragging.offset, count: editor.draft.rows.count)
        guard target != dragging.start else { return nil }
        return target > dragging.start ? target + 1 : target
    }

    static func target(start: Int, offset: CGFloat, count: Int) -> Int {
        min(max(start + Int((offset / rowHeight).rounded()), 0), max(count - 1, 0))
    }

    private func handle(_ row: TagRow, index: Int) -> some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Theme.muted.opacity(0.7))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
                    .onChanged { value in dragging = (row.id, index, value.translation.height) }
                    .onEnded { value in
                        let target = Self.target(start: index, offset: value.translation.height, count: editor.draft.rows.count)
                        withAnimation(.spring(duration: 0.3)) {
                            dragging = nil
                            editor.draft.move(fromOffsets: IndexSet(integer: index), toOffset: target > index ? target + 1 : target)
                        }
                    }
            )
            .accessibilityLabel("Move \(row[.title])")
            .accessibilityIdentifier("tag-handle-\(index)")
            .accessibilityAction(named: "Move up") { editor.draft.move(row.id, by: -1) }
            .accessibilityAction(named: "Move down") { editor.draft.move(row.id, by: 1) }
    }

    @ViewBuilder private func cell(_ cell: TagCell, row: TagRow) -> some View {
        let picked = editor.draft.selection.contains(cell)
        let original = editor.draft.cleanedOriginal(cell)
        ZStack(alignment: .leading) {
            if picked {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Theme.honeyTint)
                    .padding(3)
                if editor.draft.anchor == cell {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(Theme.honey), lineWidth: 2)
                        .padding(3)
                }
            }
            // A field that a cleanup changed keeps its text from before on a second line, also while it is edited.
            VStack(alignment: .leading, spacing: 1) {
                if editing == cell {
                    TextField(cell.field.name, text: Binding(get: { fieldText }, set: { text in
                        // A field that gets the focus can hand its text back unchanged, which must not reach the other cells.
                        guard text != fieldText else { return }
                        fieldText = text
                        editor.draft.type(text, at: cell, remember: false)
                    }), prompt: Text(fieldMixed ? "Mixed" : "").foregroundStyle(Theme.muted.opacity(0.5)))
                        .font(Theme.font(16, .medium))
                        .foregroundStyle(Theme.ink)
                        .keyboardType(cell.field.numeric ? .numberPad : .default)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .completesArtists(cell.field.completesArtists)
                        .focused($fieldFocused, equals: cell)
                        .padding(.horizontal, 10)
                        .onSubmit { finishEditing(moving: 1) }
                        .onKeyPress(.tab) {
                            finishEditing(moving: 0, columns: 1)
                            return .handled
                        }
                        .onKeyPress(.escape) {
                            finishEditing(moving: 0)
                            return .handled
                        }
                        .accessibilityIdentifier("tag-field")
                } else {
                    Text(editor.draft[cell])
                        .font(Theme.font(cell.field == .title ? 16 : 15, cell.field == .title ? .medium : .regular))
                        .foregroundStyle(cell.field == .title ? Theme.ink : Theme.muted)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.trailing, wands(cell, row: row) ? MagicButton.width - 6 : 0)
                }
                if let original {
                    TagOriginalText(original: original, name: cell.field.name)
                        .padding(.horizontal, 10)
                        .padding(.trailing, wands(cell, row: row) ? MagicButton.width - 6 : 0)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .background(GeometryReader { proxy in
            Color.clear.preference(key: TagCellFrames.self, value: [cell: proxy.frame(in: .named(Self.space))])
        })
        .overlay {
            if editing != cell {
                CellTouches(picked: picked) { flags in
                    tap(cell, row: row, flags: flags)
                } dragged: { point in
                    extend(to: point)
                }
            }
        }
        .overlay(alignment: .trailing) {
            if editing != cell, let original, row.editable {
                MagicButton(label: MagicButton.restoreHelp(cell.field.name), symbol: "arrow.uturn.backward", identifier: "tag-restore") {
                    editor.restoreCleaned(cell.field, row: row.id)
                }
                .accessibilityValue(original)
                .padding(.trailing, 2)
            } else if editing != cell, wands(cell, row: row) {
                MagicButton(label: MagicButton.help(cell.field), working: editor.cleaning.contains(cell)) {
                    Task { await editor.clean([cell.field], rows: [row.id]) }
                }
                .padding(.trailing, 2)
            }
        }
        // Below the cell, like a pop-up menu, so it leaves the column names and Save in sight.
        .popover(isPresented: Binding(get: { yearCell == cell }, set: { if !$0 { closeYear() } }), arrowEdge: .top) {
            yearWheel(cell)
        }
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") {
                if !picked { editor.draft.pick(cell) }
                copy()
            }
            Button("Paste", systemImage: "doc.on.clipboard") {
                if !picked { editor.draft.pick(cell) }
                paste()
            }
            .disabled(!row.editable)
            if original != nil, row.editable {
                Button("Restore original \(cell.field.name.lowercased())", systemImage: "arrow.uturn.backward") {
                    editor.restoreCleaned(cell.field, row: row.id)
                }
            }
        }
        // The cell reads as one element, except while its field is open, which then takes the text.
        .accessibilityElement(children: editing == cell ? .contain : .combine)
        .accessibilityIdentifier("tag-cell-\(cell.field.rawValue)-\(editor.draft.index(of: cell.row) ?? 0)")
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    /// The Title and Artist cells of a song that can be edited have a wand that cleans them up with the language model.
    private func wands(_ cell: TagCell, row: TagRow) -> Bool {
        editor.canClean && row.editable && (cell.field == .title || cell.field == .artist)
    }

    // MARK: Picking and editing

    private func tap(_ cell: TagCell, row: TagRow, flags: UIKeyModifierFlags) {
        corner = nil
        if flags.contains(.shift) {
            editor.draft.pick(cell, extend: true)
        } else if flags.contains(.command) {
            editor.draft.pick(cell, toggle: true)
        } else if editor.draft.selection.contains(cell), editor.draft.anchor == cell, row.editable {
            startEditing(cell)
        } else if editor.draft.selection.contains(cell), editor.draft.selection.count > 1, row.editable {
            // A tap on one of several picked cells edits it, and the text goes into all of them.
            editor.draft.anchor = cell
            startEditing(cell)
        } else {
            editor.draft.pick(cell)
        }
        tableFocused = editing == nil
    }

    private func extend(to point: CGPoint) {
        guard let anchor = editor.draft.anchor, let cell = frames.first(where: { $0.value.contains(point) })?.key else { return }
        editor.draft.selection = editor.draft.rectangle(from: anchor, to: cell)
    }

    private func startEditing(_ cell: TagCell, typing text: String? = nil) {
        guard let i = editor.draft.index(of: cell.row), editor.draft.rows[i].editable else { return }
        if !editor.draft.selection.contains(cell) { editor.draft.pick(cell) }
        // A year is picked from the wheel, never typed, so a typed key only opens the wheel. Every year that it turns
        // past while it stays open is one step of Undo.
        if cell.field.picked {
            editor.draft.checkpoint()
            yearCell = cell
            return
        }
        editor.draft.checkpoint()
        let picked = editor.draft.selection.contains(cell) ? Set(editor.draft.selection.map { editor.draft[$0] }) : [editor.draft[cell]]
        fieldMixed = picked.count > 1
        fieldText = fieldMixed ? "" : editor.draft[cell]
        if let text {
            fieldText = text
            editor.draft.type(text, at: cell, remember: false)
            // The letter typed on the cell completes the artist as soon as the field opens.
            ArtistCompletion.completeNextBegin = cell.field.completesArtists
        }
        editing = cell
        fieldFocused = cell
    }

    /// The wheel of years for the picked year cells, which writes the year into all of them. None removes it.
    private func yearWheel(_ cell: TagCell) -> some View {
        let cells = editor.draft.selection.contains(cell) ? Array(editor.draft.selection) : [cell]
        let values = Set(cells.map { editor.draft[$0] })
        return PadYearWheel(initial: values.count == 1 ? values.first ?? "" : "") { editor.draft.type($0, at: cell, remember: false) }
    }

    private func closeYear() {
        yearCell = nil
        tableFocused = true
    }

    /// Leaves the cell, and moves the anchor down by `rows` or along by `columns`.
    private func finishEditing(moving rows: Int, columns: Int = 0) {
        guard let cell = editing else { return }
        editing = nil
        fieldFocused = nil
        if rows != 0 || columns != 0, let next = editor.draft.neighbour(of: cell, rows: rows, columns: columns) { editor.draft.pick(next) }
        tableFocused = true
    }

    private func key(_ press: KeyPress) -> KeyPress.Result {
        guard editing == nil else { return .ignored }
        if press.modifiers.contains(.command) { return command(press) }
        guard let anchor = editor.draft.anchor else { return .ignored }
        let extend = press.modifiers.contains(.shift)
        func go(_ rows: Int, _ columns: Int) -> KeyPress.Result {
            let from = extend ? corner ?? anchor : anchor
            guard let next = editor.draft.neighbour(of: from, rows: rows, columns: columns) else { return .handled }
            if extend {
                editor.draft.selection = editor.draft.rectangle(from: anchor, to: next)
                corner = next
            } else {
                editor.draft.pick(next)
                corner = nil
            }
            return .handled
        }
        switch press.key {
        case .upArrow: return go(-1, 0)
        case .downArrow: return go(1, 0)
        case .leftArrow: return go(0, -1)
        case .rightArrow: return go(0, 1)
        case .tab:
            // ⇧⇥ steps back rather than growing the selection.
            corner = nil
            let next = editor.draft.neighbour(of: anchor, rows: 0, columns: extend ? -1 : 1)
            if let next { editor.draft.pick(next) }
            return .handled
        case .return:
            startEditing(anchor)
            return .handled
        case .escape:
            close()
            return .handled
        case .delete, .deleteForward:
            editor.draft.checkpoint()
            editor.draft.type("", at: anchor, remember: false)
            return .handled
        default:
            let text = press.characters
            guard !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return .ignored }
            startEditing(anchor, typing: text)
            return .handled
        }
    }

    /// ⌘C, ⌘V, ⌘Z and ⌘↩, which the bar's buttons also have as shortcuts.
    private func command(_ press: KeyPress) -> KeyPress.Result {
        let shift = press.modifiers.contains(.shift)
        switch press.key {
        case .return: if editor.changed, !editor.saving { once(save) }
        default:
            switch press.characters.lowercased() {
            case "c" where !shift: if !editor.draft.selection.isEmpty { once(copy) }
            case "v" where !shift: if !editor.draft.selection.isEmpty { once(paste) }
            case "z" where !shift: if editor.canUndo || editor.draft.canUndo { once(undo) }
            default: return .ignored
            }
        }
        return .handled
    }

    // MARK: Copy and paste

    private func copy() {
        let text = editor.draft.copyText()
        clipboard = (text, editor.draft.copy())
        UIPasteboard.general.string = text
    }

    /// Pastes the cells copied here, or text from another app split at tabs and lines.
    private func paste() {
        paste(text: UIPasteboard.general.string ?? "")
    }

    private func paste(text: String) {
        let values = clipboard.flatMap { $0.text == text ? $0.values : nil } ?? TagDraft.values(from: text)
        editor.draft.paste(values)
    }

    /// The text of the picked cells for Edit > Copy, which also keeps their values for a paste here.
    private func copyCommand() -> [String] {
        guard editing == nil, !editor.draft.selection.isEmpty else { return [] }
        let text = editor.draft.copyText()
        lastCommand = Date()
        clipboard = (text, editor.draft.copy())
        return [text]
    }

    private func pasteCommand(_ texts: [String]) {
        guard editing == nil, !editor.draft.selection.isEmpty, let text = texts.first else { return }
        lastCommand = Date()
        paste(text: text)
    }
}

/// Where each cell of the table is, for a drag across cells.
struct TagCellFrames: PreferenceKey {
    static let defaultValue: [TagCell: CGRect] = [:]
    static func reduce(value: inout [TagCell: CGRect], nextValue: () -> [TagCell: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// The touches of a cell: a tap with the modifier keys that a hardware keyboard holds, and a drag that starts on a
/// picked cell, which picks the cells that it crosses. A drag on a cell that isn't picked scrolls the table.
private struct CellTouches: UIViewRepresentable {
    let picked: Bool
    let tapped: (UIKeyModifierFlags) -> Void
    let dragged: (CGPoint) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.isEnabled = picked
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(pan)
        context.coordinator.pan = pan
        return view
    }

    func updateUIView(_: UIView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.pan?.isEnabled = picked
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject {
        var parent: CellTouches
        weak var pan: UIPanGestureRecognizer?
        init(_ parent: CellTouches) { self.parent = parent }

        @objc func tap(_ recognizer: UITapGestureRecognizer) {
            parent.tapped(recognizer.modifierFlags)
        }

        @objc func pan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view, let table = Self.table(of: view) else { return }
            parent.dragged(recognizer.location(in: table))
        }

        /// The scroll view of the rows: its bounds start at the top of the rows, where the cells' frames start.
        private static func table(of view: UIView) -> UIView? {
            var current: UIView? = view
            while let candidate = current {
                if candidate is UIScrollView { return candidate }
                current = candidate.superview
            }
            return nil
        }
    }
}

/// The wheel in the year cell's popover, which keeps the year that it shows in its own state. A wheel that read the
/// year from the cells could turn back to an older year, because SwiftUI doesn't build the popover again after each pick.
private struct PadYearWheel: View {
    let initial: String
    let pick: (String) -> Void
    @State private var year: String

    init(initial: String, pick: @escaping (String) -> Void) {
        self.initial = initial
        self.pick = pick
        _year = State(initialValue: initial)
    }

    var body: some View {
        Picker(TagField.year.name, selection: $year) {
            Text("None").tag("")
            ForEach(TagEdit.pickableYears(with: initial), id: \.self) { Text($0).tag($0) }
        }
        .pickerStyle(.wheel)
        .frame(width: 220, height: 180)
        .presentationCompactAdaptation(.popover)
        .accessibilityIdentifier("tag-year-wheel")
        .onChange(of: year) { _, year in pick(year) }
    }
}
