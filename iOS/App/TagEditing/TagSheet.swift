import SwiftUI

/// The Edit sheet of the iPhone and of an upright iPad, laid out like an inspector: the cover and the names of the songs
/// at the top, then the names of the fields in a column with their values beside them, and an album's songs under its
/// fields. The bar over the keyboard moves to the previous and the next song, and Done saves. Undo shows after a save,
/// and ⌘↩, ⌘Z and ⎋ work on a hardware keyboard.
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
                head
                if !editor.suggestions.isEmpty {
                    Section {
                        let fields = editor.isAlbum ? TagField.albumWide : [.title, .track, .artist, .album, .year]
                        ForEach(Array(editor.suggestions.enumerated()), id: \.offset) { index, suggestion in
                            TagSuggestionRow(suggestion: suggestion, fields: fields, index: index) { editor.accept(suggestion) }
                                .listRowBackground(Theme.card)
                                .listRowInsets(Self.rowInsets)
                        }
                    } header: {
                        Self.header("Suggested tags")
                    }
                }
                if editor.loading {
                    Section { ProgressView().frame(maxWidth: .infinity) }
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else if editor.isAlbum {
                    albumFields
                    songRows
                } else if let row = editor.row {
                    songFields(row)
                }
                if !editor.loading, let subjects = openInSubjects {
                    let sections = OpenIn.sections(subjects)
                    if !sections.isEmpty {
                        Section {
                            TagOpenInRow(sections: sections)
                                .listRowBackground(Theme.card)
                                .listRowInsets(Self.rowInsets)
                        }
                    }
                }
                if TagKeyHints.keyboard {
                    Section {
                        TagKeyHints(hints: [("⌘↩", "save"), ("⌘Z", "undo"), ("esc", "close")])
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(14)
            .contentMargins(.top, 4, for: .scrollContent)
            .environment(\.defaultMinListRowHeight, 38)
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

    // MARK: Head

    /// The insets of an inspector row: the name column starts close to the edge of its block, and pills keep a small
    /// margin on the right.
    static let rowInsets = EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 10)

    /// The cover, which changes the cover of every song that the sheet edits, and the names of what the sheet edits.
    private var head: some View {
        Section {
            HStack(spacing: 12) {
                // The songs of Singles and Live each keep the cover of the single they came from.
                if !editor.isAlbum || editor.shelf == nil {
                    TagCoverTile(song: headSong, pending: editor.isAlbum ? editor.draft.rows.first?.cover : editor.row?.cover, size: 56, badge: true) { jpeg in
                        if editor.isAlbum {
                            editor.draft.setCover(jpeg)
                        } else if let row = editor.row {
                            editor.draft.setCover(jpeg, rows: [row.id])
                        }
                    }
                    .disabled(editor.loading || editor.row.map { !$0.editable } ?? false)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(headTitle)
                        .font(Theme.font(16, .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if let line = headLine {
                        Text(line)
                            .font(Theme.font(13))
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                    if !editor.isAlbum, let error = editor.row?.error {
                        errorPill(error).padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 8, trailing: 4))
        }
    }

    /// The song whose cover the head shows, also while its tags load.
    private var headSong: Song? {
        if editor.isAlbum { return editor.songs.first }
        return editor.songs.indices.contains(editor.current) ? editor.songs[editor.current] : nil
    }

    /// The title as it is typed, or the song's name in the library while the title tag is empty.
    private var headTitle: String {
        if editor.isAlbum {
            if let album = editor.draft.shared(.album)?.trimmed, !album.isEmpty { return album }
            if case let .album(title) = editor.mode { return title }
            return ""
        }
        if let title = editor.row?[.title].trimmed, !title.isEmpty { return title }
        return headSong?.title ?? ""
    }

    /// The artist as it is typed, and an album's number of songs after it.
    private var headLine: String? {
        if editor.isAlbum {
            let artist = [TagField.albumArtist, .artist].lazy.compactMap { editor.draft.shared($0)?.trimmed }.first { !$0.isEmpty } ?? ""
            let count = editor.draft.rows.isEmpty ? editor.songs.count : editor.draft.rows.count
            let songs = count == 1 ? "1 song" : "\(count) songs"
            return artist.isEmpty ? songs : "\(artist) · \(songs)"
        }
        let artist = editor.row?[.artist].trimmed ?? headSong?.artist ?? ""
        return artist.isEmpty ? nil : artist
    }

    // MARK: One song

    @ViewBuilder private func songFields(_ row: TagRow) -> some View {
        let alone = editor.releaseRows([row.id])
        Section {
            field(.title, row: row)
            field(.track, row: row)
            field(.artist, row: row)
            field(.album, row: row, trailing: alone.isEmpty ? AnyView(ShelfChips(small: true, picked: { editor.draft.onShelf($0, rows: [row.id], from: editor.shelf) },
                                                                                  toggle: { editor.draft.toggleShelf($0, rows: [row.id], from: editor.shelf) })) : nil)
            field(.albumArtist, row: row)
            field(.year, row: row)
            field(.genre, row: row)
            if !alone.isEmpty {
                releaseRow(alone)
            }
        } footer: {
            if editor.draft.rows.count > 1 {
                Text("\(editor.current + 1) of \(editor.draft.rows.count)")
                    .font(Theme.font(12))
                    .foregroundStyle(Theme.muted)
            }
        }
        .disabled(!row.editable)
    }

    private func field(_ field: TagField, row: TagRow, trailing: AnyView? = nil) -> some View {
        let cell = TagCell(row: row.id, field: field)
        let changed = row.editable && row[field].trimmed != field.text(in: row.tags)
        return TagInspectorField(name: field.name, text: Binding(get: { editor.draft[cell] }, set: { editor.draft.set($0, row: row.id, field: field, remember: false) }),
                                 numeric: field.numeric, disabled: !row.editable, identifier: "tag-\(field.rawValue)", completes: field.completesArtists,
                                 focus: { focus = cell }, trailing: trailing)
            .focused($focus, equals: cell)
            .onSubmit { advance(from: cell) }
            .listRowBackground(Self.background(changed))
            .listRowInsets(Self.rowInsets)
    }

    /// Single, Live or Album for the only song of an album, as a row of its own.
    private func releaseRow(_ alone: Set<String>) -> some View {
        HStack(spacing: 8) {
            Text("Release")
                .font(Theme.font(14))
                .foregroundStyle(Theme.muted)
                .frame(width: TagInspectorField.nameWidth, alignment: .leading)
            ReleaseChips(label: false, small: true, picked: { editor.draft.isRelease($0, rows: alone) }, pick: { editor.draft.setRelease($0, rows: alone) })
            Spacer(minLength: 0)
        }
        .frame(minHeight: 40)
        .listRowBackground(Theme.card)
        .listRowInsets(Self.rowInsets)
    }

    /// The card behind a row, tinted while its value differs from the file's.
    private static func background(_ changed: Bool) -> some View {
        ZStack {
            Theme.card
            if changed { Theme.honeyTint }
        }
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
            .frame(height: 24)
            .background(Theme.redTint, in: Capsule())
            .accessibilityIdentifier("tag-error")
    }

    // MARK: An album

    /// Album, Album artist, Year and Genre once for every song, "Mixed" where the songs differ.
    private var albumFields: some View {
        let alone = editor.draft.rows.count == 1 ? editor.releaseRows(Set(editor.draft.rows.map(\.id))) : []
        return Section {
            albumField(.album, trailing: alone.isEmpty ? AnyView(ShelfChips(small: true, picked: { editor.draft.onShelf($0, from: editor.shelf) },
                                                                             toggle: { editor.draft.toggleShelf($0, from: editor.shelf) })) : nil)
            albumField(.albumArtist)
            albumField(.year)
            albumField(.genre)
            if !alone.isEmpty {
                releaseRow(alone)
            }
        }
    }

    /// The focus of an album-wide field, which belongs to no single row.
    static let albumRow = "\u{1F}album"

    private func albumField(_ field: TagField, trailing: AnyView? = nil) -> some View {
        let shared = editor.draft.shared(field)
        let cell = TagCell(row: Self.albumRow, field: field)
        let changed = editor.draft.rows.contains { $0.editable && $0[field].trimmed != field.text(in: $0.tags) }
        // A field that gets the focus remembers the rows once, so Undo takes back the whole text typed into it.
        return TagInspectorField(name: field.name, text: Binding(get: { shared ?? "" }, set: { editor.draft.setAll(field, $0, remember: false) }),
                                 placeholder: shared == nil ? "Mixed" : "", numeric: field.numeric, identifier: "tag-album-\(field.rawValue)",
                                 completes: field.completesArtists, focus: { focus = cell }, trailing: trailing)
            .focused($focus, equals: cell)
            .onSubmit { advance(from: cell) }
            .listRowBackground(Self.background(changed))
            .listRowInsets(Self.rowInsets)
    }

    /// The album's songs, which a drag by their handle puts in a new order, numbered 1…n.
    private var songRows: some View {
        Section {
            ForEach(editor.draft.rows) { row in
                HStack(spacing: 8) {
                    songField(.track, row: row)
                        .frame(width: 30)
                    songField(.title, row: row)
                    if let error = row.error { errorPill(error) }
                }
                .opacity(row.editable ? 1 : 0.5)
                .listRowBackground(Self.background(row.editable && (row[.title].trimmed != TagField.title.text(in: row.tags) || row[.track].trimmed != TagField.track.text(in: row.tags))))
                .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 8))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("tag-song-\(row[.title])")
                .accessibilityAction(named: "Move \(row[.title]) up") { if editor.reorders { editor.draft.move(row.id, by: -1) } }
                .accessibilityAction(named: "Move \(row[.title]) down") { if editor.reorders { editor.draft.move(row.id, by: 1) } }
            }
            .onMove(perform: editor.reorders ? { editor.draft.move(fromOffsets: $0, toOffset: $1) } : nil)
        } header: {
            Self.header("Songs")
        }
    }

    /// A section's name, small and in the muted colour, so it doesn't outweigh the rows under it.
    static func header(_ text: String) -> some View {
        Text(text)
            .font(Theme.font(13, .semibold))
            .foregroundStyle(Theme.muted)
            .textCase(nil)
            .padding(.leading, -4)
            .padding(.bottom, -2)
    }

    /// The number or the title of a song in the album's list, without a name column: the list's heading names them.
    private func songField(_ field: TagField, row: TagRow) -> some View {
        let cell = TagCell(row: row.id, field: field)
        let name = field == .track ? "Track" : field.name
        return TextField(name, text: Binding(get: { editor.draft[cell] }, set: { editor.draft.set($0, row: row.id, field: field, remember: false) }),
                         prompt: Text(field == .track ? "#" : "").foregroundStyle(Theme.muted.opacity(0.45)))
            .font(field == .track ? Theme.font(15).monospacedDigit() : Theme.font(16))
            .foregroundStyle(field == .track ? Theme.muted : Theme.ink)
            .keyboardType(field.numeric ? .numberPad : .default)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .submitLabel(.next)
            .disabled(!row.editable)
            .accessibilityIdentifier("tag-\(field.rawValue)")
            .accessibilityLabel(name)
            .frame(minHeight: 38)
            .focused($focus, equals: cell)
            .onSubmit { advance(from: cell) }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
