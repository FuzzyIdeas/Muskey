import SwiftUI

/// The Edit sheet of the iPhone and of an upright iPad: large fields for one song, or an album's shared fields with its
/// songs under them. The bar over the keyboard moves to the previous and the next song, and Done saves. Undo shows
/// after a save, and ⌘↩, ⌘Z and ⎋ work on a hardware keyboard.
struct TagSheet: View {
    @Bindable var editor: TagEditor
    /// Called after the sheet closed, with whether anything was saved.
    var closed: (Bool) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: TagCell?
    @State private var asking = false
    @State private var saved = false
    @State private var shaken = false

    var body: some View {
        NavigationStack {
            List {
                if !editor.suggestions.isEmpty {
                    Section("Suggested tags") {
                        TagSuggestionRows(suggestions: editor.suggestions, fields: editor.isAlbum ? TagField.albumWide : [.title, .track, .artist, .album, .year]) {
                            editor.accept($0)
                        }
                    }
                    .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                }
                if editor.loading {
                    Section { ProgressView().frame(maxWidth: .infinity) }.listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                } else if editor.isAlbum {
                    albumFields
                    songRows
                } else if let row = editor.row {
                    songFields(row)
                }
                if !editor.loading, let subjects = openInSubjects {
                    Section {
                        TagOpenInRow(subjects: subjects)
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                }
                if TagKeyHints.keyboard {
                    Section {
                        TagKeyHints(hints: [("⌘↩", "save"), ("⌘Z", "undo"), ("⎋", "close")])
                    }
                    .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            // The songs of Singles and Live come from several albums, so they have no order to drag.
            .environment(\.editMode, .constant(editor.isAlbum && editor.reorders ? .active : .inactive))
            .navigationTitle(editor.isAlbum ? "Edit Album" : "Edit Song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .onChange(of: focus) { _, cell in if cell != nil { editor.draft.checkpoint() } }
        }
        .tint(Theme.honeyText)
        .interactiveDismissDisabled(editor.changed)
        .task { await editor.load() }
        .onAppear { model.tagEditorOpen = true }
        .onDisappear {
            model.tagEditorOpen = false
            closed(saved)
        }
        .onReceive(NotificationCenter.default.publisher(for: .muskeyArtistCompleted)) { note in
            // The whole name that an Artist field completed, which the field's binding may not have heard about.
            guard let cell = focus, cell.field.completesArtists, let text = note.userInfo?["text"] as? String else { return }
            if cell.row == Self.albumRow {
                editor.draft.setAll(cell.field, text, remember: false)
            } else {
                editor.draft.set(text, row: cell.row, field: cell.field, remember: false)
            }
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

    /// What Open in offers: the song shown and its album and artist, or the album and its artist.
    private var openInSubjects: [LinkSubject]? {
        if editor.isAlbum {
            guard let first = editor.songs.first, let album = model.library.album(id: model.library.albumID(of: first)) else { return nil }
            return OpenIn.album(album)
        }
        guard editor.songs.indices.contains(editor.current) else { return nil }
        return OpenIn.song(editor.songs[editor.current])
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { close() } label: { Image(systemName: "xmark") }
                .accessibilityLabel("Close tag editor")
                .accessibilityIdentifier("tag-close")
                .keyboardShortcut(.cancelAction)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if editor.canUndo || editor.draft.canUndo {
                Button("Undo") { Task { await editor.undo() } }
                    .accessibilityIdentifier("tag-undo")
                    .keyboardShortcut("z", modifiers: .command)
            }
            Button("Save") { Task { await save() } }
                .fontWeight(.semibold)
                .disabled(!editor.changed || editor.saving)
                .accessibilityIdentifier("tag-save")
                .keyboardShortcut(.return, modifiers: .command)
        }
        ToolbarItemGroup(placement: .keyboard) {
            Button { step(-1) } label: { Image(systemName: "chevron.up") }
                .accessibilityLabel("Previous song")
                .accessibilityIdentifier("tag-previous")
                .disabled(!canStep(-1))
            Button { step(1) } label: { Image(systemName: "chevron.down") }
                .accessibilityLabel("Next song")
                .accessibilityIdentifier("tag-next")
                .disabled(!canStep(1))
            Spacer()
            Button("Done") {
                focus = nil
                Task { await save() }
            }
            .fontWeight(.semibold)
            .accessibilityIdentifier("tag-done")
        }
    }

    private func save() async {
        await editor.save()
        saved = true
    }

    private func close() {
        if editor.changed { asking = true } else { dismiss() }
    }

    /// ↑ and ↓ move to the same field of the previous or next song: the next song of the list in a song's sheet, the
    /// next row in an album's.
    private func step(_ offset: Int) {
        if editor.isAlbum {
            guard let cell = focus, let i = editor.draft.index(of: cell.row), editor.draft.rows.indices.contains(i + offset) else { return }
            focus = TagCell(row: editor.draft.rows[i + offset].id, field: cell.field)
        } else {
            let field = focus?.field ?? .title
            editor.move(by: offset)
            if let row = editor.row { focus = TagCell(row: row.id, field: field) }
        }
    }

    private func canStep(_ offset: Int) -> Bool {
        if editor.isAlbum {
            guard let cell = focus, let i = editor.draft.index(of: cell.row) else { return false }
            return editor.draft.rows.indices.contains(i + offset)
        }
        return editor.draft.rows.indices.contains(editor.current + offset)
    }

    // MARK: One song

    @ViewBuilder private func songFields(_ row: TagRow) -> some View {
        let disabled = !row.editable
        Section {
            HStack(alignment: .top, spacing: 12) {
                TagCoverTile(song: editor.currentSong, pending: row.cover, size: 118) { editor.draft.setCover($0, rows: [row.id]) }
                    .disabled(disabled)
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        box(.title, row: row)
                        box(.track, row: row, name: "#").frame(width: 64)
                    }
                    box(.artist, row: row)
                }
            }
            .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            if let error = row.error {
                errorPill(error)
            }
        } footer: {
            if editor.draft.rows.count > 1 {
                Text("\(editor.current + 1) of \(editor.draft.rows.count)")
                    .font(Theme.font(12))
                    .foregroundStyle(Theme.muted)
            }
        }
        Section {
            VStack(spacing: 8) {
                box(.album, row: row)
                Group {
                    let alone = editor.releaseRows([row.id])
                    if alone.isEmpty {
                        ShelfChips(picked: { editor.draft.onShelf($0, rows: [row.id], from: editor.shelf) }, toggle: { editor.draft.toggleShelf($0, rows: [row.id], from: editor.shelf) })
                    } else {
                        ReleaseChips(picked: { editor.draft.isRelease($0, rows: alone) }, pick: { editor.draft.setRelease($0, rows: alone) })
                    }
                }
                    .frame(maxWidth: .infinity, alignment: .leading)
                box(.albumArtist, row: row)
                HStack(spacing: 8) {
                    box(.year, row: row).frame(width: 110)
                    box(.genre, row: row)
                }
            }
            .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        }
        .disabled(disabled)
    }

    private func box(_ field: TagField, row: TagRow, name: String? = nil) -> some View {
        let cell = TagCell(row: row.id, field: field)
        return TagFieldBox(name: name ?? field.name, text: Binding(get: { editor.draft[cell] }, set: { editor.draft.set($0, row: row.id, field: field, remember: false) }),
                           numeric: field.numeric, disabled: !row.editable, identifier: "tag-\(field.rawValue)", completes: field.completesArtists)
            .focused($focus, equals: cell)
            .onSubmit { advance(from: cell) }
    }

    /// Return moves to the next field, and saves after the last one.
    private func advance(from cell: TagCell) {
        if cell.row == Self.albumRow {
            let fields = TagField.albumWide
            if let i = fields.firstIndex(of: cell.field), i + 1 < fields.count {
                focus = TagCell(row: Self.albumRow, field: fields[i + 1])
            } else if let first = editor.draft.rows.first {
                focus = TagCell(row: first.id, field: .track)
            }
            return
        }
        let order: [TagField] = editor.isAlbum ? [.track, .title] : [.title, .track, .artist, .album, .albumArtist, .year, .genre]
        if let i = order.firstIndex(of: cell.field), i + 1 < order.count {
            focus = TagCell(row: cell.row, field: order[i + 1])
        } else if editor.isAlbum, let r = editor.draft.index(of: cell.row), editor.draft.rows.indices.contains(r + 1) {
            focus = TagCell(row: editor.draft.rows[r + 1].id, field: order[0])
        } else {
            focus = nil
            Task { await save() }
        }
    }

    private func errorPill(_ text: String) -> some View {
        Text(text)
            .font(Theme.font(13, .semibold))
            .foregroundStyle(Theme.redText)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Theme.redTint, in: Capsule())
            .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            .accessibilityIdentifier("tag-error")
    }

    // MARK: An album

    /// Album, Album artist, Year and Genre once for every song, "Mixed" where the songs differ.
    private var albumFields: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                // The songs of Singles and Live each keep the cover of the single they came from.
                if editor.shelf == nil {
                    TagCoverTile(song: editor.songs.first, pending: editor.draft.rows.first?.cover, size: 118) { editor.draft.setCover($0) }
                }
                VStack(spacing: 8) {
                    albumBox(.album)
                    albumBox(.albumArtist)
                }
            }
            .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            Group {
                let alone = editor.draft.rows.count == 1 ? editor.releaseRows(Set(editor.draft.rows.map(\.id))) : []
                if alone.isEmpty {
                    ShelfChips(label: true, picked: { editor.draft.onShelf($0, from: editor.shelf) }, toggle: { editor.draft.toggleShelf($0, from: editor.shelf) })
                } else {
                    ReleaseChips(picked: { editor.draft.isRelease($0, rows: alone) }, pick: { editor.draft.setRelease($0, rows: alone) })
                }
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            HStack(spacing: 8) {
                albumBox(.year).frame(width: 110)
                albumBox(.genre)
            }
            .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        }
    }

    /// The focus of an album-wide field, which belongs to no single row.
    static let albumRow = "\u{1F}album"

    private func albumBox(_ field: TagField) -> some View {
        let shared = editor.draft.shared(field)
        let cell = TagCell(row: Self.albumRow, field: field)
        // A field that gets the focus remembers the rows once, so Undo takes back the whole text typed into it.
        return TagFieldBox(name: field.name, text: Binding(get: { shared ?? "" }, set: { editor.draft.setAll(field, $0, remember: false) }),
                           placeholder: shared == nil ? "Mixed" : "", numeric: field.numeric, identifier: "tag-album-\(field.rawValue)",
                           completes: field.completesArtists)
            .focused($focus, equals: cell)
            .onSubmit { advance(from: cell) }
    }

    /// The album's songs, which a drag by their handle puts in a new order, numbered 1…n.
    private var songRows: some View {
        Section("Songs") {
            ForEach(editor.draft.rows) { row in
                HStack(spacing: 8) {
                    box(.track, row: row, name: "#").frame(width: 64)
                    box(.title, row: row)
                }
                .overlay(alignment: .bottomTrailing) {
                    if let error = row.error { errorPill(error).scaleEffect(0.85).offset(y: 10) }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 8))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("tag-song-\(row[.title])")
                .accessibilityAction(named: "Move \(row[.title]) up") { if editor.reorders { editor.draft.move(row.id, by: -1) } }
                .accessibilityAction(named: "Move \(row[.title]) down") { if editor.reorders { editor.draft.move(row.id, by: 1) } }
            }
            .onMove(perform: editor.reorders ? { editor.draft.move(fromOffsets: $0, toOffset: $1) } : nil)
        }
    }
}
