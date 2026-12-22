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
    /// The year wheel, open under the Year row. A field that gets the focus closes it.
    @State private var yearOpen = false

    var body: some View {
        NavigationStack {
            List {
                head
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
            .onChange(of: focus) { _, cell in
                guard cell != nil else { return }
                editor.draft.checkpoint()
                yearOpen = false
            }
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
                Button("Undo") {
                    yearOpen = false
                    Task { await editor.undo() }
                }
                    .accessibilityIdentifier("tag-undo")
                    .keyboardShortcut("z", modifiers: .command)
            }
            if editor.canClean {
                Button {
                    focus = nil
                    let ids = editor.isAlbum ? editor.draft.rows.map(\.id) : editor.row.map { [$0.id] } ?? []
                    Task { await editor.clean(editor.cleanedFields, rows: ids) }
                } label: {
                    if editor.cleaning.isEmpty { Image(systemName: "wand.and.sparkles") } else { ProgressView() }
                }
                .disabled(!editor.cleaning.isEmpty || editor.saving)
                .help(editor.isAlbum ? MagicButton.allHelp : "Clean up the title and the artist")
                .accessibilityLabel(editor.isAlbum ? MagicButton.allHelp : "Clean up the title and the artist")
                .accessibilityIdentifier("tag-magic-all")
            }
            Button(editor.savedNow ? "Saved" : "Save") { Task { await save() } }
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
                    Group {
                        if editor.isAlbum {
                            AlbumCoverTile(editor: editor, size: 56)
                        } else {
                            TagCoverTile(song: headSong, pending: editor.row?.cover, size: 56, badge: true) { jpeg in
                                if let row = editor.row { editor.draft.setCover(jpeg, rows: [row.id]) }
                            }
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
                if let url = editor.suggestedCover { coverPill(url) }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 8, trailing: 4))
        }
    }

    /// The suggested cover in small, with Use, which makes it the cover of the songs.
    private func coverPill(_ url: URL) -> some View {
        Button {
            editor.useCover()
            Haptics.tap()
        } label: {
            HStack(spacing: 6) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Theme.fill
                }
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                Text("Use")
                    .font(Theme.font(14, .semibold))
                    .foregroundStyle(Theme.ink)
            }
            .padding(.leading, 4)
            .padding(.trailing, 12)
            .frame(height: 30)
            .background(Theme.fill, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tag-cover-use")
        .accessibilityLabel("Use the suggested cover")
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
            let artist = editor.draft.shared(.artist)?.trimmed ?? ""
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
            field(.album, row: row, trailing: { room in
                AnyView(TagReleaseMenu(current: editor.draft.release(rows: [row.id], alone: alone, from: editor.shelf), one: true, room: room, playlist: editor.isPlaylist([row.id])) { mark in
                    pickRelease(mark, rows: [row.id], alone: alone, cell: TagCell(row: row.id, field: .album))
                })
            })
            yearField(row: row)
        } footer: {
            if editor.draft.rows.count > 1 {
                Text("\(editor.current + 1) of \(editor.draft.rows.count)")
                    .font(Theme.font(12))
                    .foregroundStyle(Theme.muted)
            }
        }
        .disabled(!row.editable)
    }

    private func field(_ field: TagField, row: TagRow, trailing: ((CGFloat) -> AnyView)? = nil) -> some View {
        let cell = TagCell(row: row.id, field: field)
        let changed = row.editable && row[field].trimmed != field.text(in: row.tags)
        return TagInspectorField(name: field.name, text: Binding(get: { editor.draft[cell] }, set: { editor.draft.set($0, row: row.id, field: field, remember: false) }),
                                 numeric: field.numeric, disabled: !row.editable, identifier: "tag-\(field.rawValue)", completes: field.completesArtists,
                                 focus: { focus = cell }, trailing: trailing, suggestion: editor.suggested(field, row: row)?.text,
                                 use: { editor.use(field, row: editor.draft.rows.first { $0.id == row.id }) },
                                 alternatives: editor.alternatives(field, row: row),
                                 pick: { editor.pick($0, field: field, row: editor.draft.rows.first { $0.id == row.id }) },
                                 magic: editor.canClean && editor.cleanedFields.contains(field) ? { Task { await editor.clean([field], rows: [row.id]) } } : nil,
                                 magicking: editor.cleaning.contains(cell), original: editor.cleanedOriginal(field, row: row.id),
                                 restore: { editor.restoreCleaned(field, row: row.id) })
            .focused($focus, equals: cell)
            .onSubmit { advance(from: cell) }
            .listRowBackground(Self.background(changed))
            .listRowInsets(Self.rowInsets)
    }

    /// The wheel takes the keyboard's place, and every year that it turns past while it stays open is one step of Undo,
    /// like the typing in a field.
    private func openingYear() {
        focus = nil
        editor.draft.checkpoint()
    }

    private func yearField(row: TagRow) -> some View {
        let changed = row.editable && row[.year] != TagField.year.text(in: row.tags)
        return TagYearField(name: TagField.year.name,
                            year: Binding(get: { editor.draft[TagCell(row: row.id, field: .year)] },
                                          set: { editor.draft.set($0, row: row.id, field: .year, remember: false) }),
                            disabled: !row.editable, identifier: "tag-year", suggestion: editor.suggested(.year, row: row)?.text,
                            use: { editor.use(.year, row: editor.draft.rows.first { $0.id == row.id }) },
                            alternatives: editor.alternatives(.year, row: row),
                            pick: { editor.pick($0, field: .year, row: editor.draft.rows.first { $0.id == row.id }) },
                            open: $yearOpen, opening: openingYear)
            .listRowBackground(Self.background(changed))
            .listRowInsets(Self.rowInsets)
    }

    /// A pick of the Release menu. A song left without an album name stays on its shelf, so its Album field gets the
    /// focus for a name.
    private func pickRelease(_ mark: AlbumShelfMark, rows ids: Set<String>?, alone: Set<String>, cell: TagCell) {
        if editor.draft.pickRelease(mark, rows: ids, alone: alone, from: editor.shelf) != nil { focus = cell }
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
            let fields = TagField.albumWide.filter { !$0.picked }
            if let i = fields.firstIndex(of: cell.field), i + 1 < fields.count {
                focus = TagCell(row: Self.albumRow, field: fields[i + 1])
            } else if let first = editor.draft.rows.first {
                focus = TagCell(row: first.id, field: .track)
            }
            return
        }
        let order: [TagField] = editor.isAlbum ? [.track, .title] : [.title, .track, .artist, .album]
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

    /// Album, Artist and Year once for every song, "Mixed" where the songs differ.
    private var albumFields: some View {
        let alone = editor.draft.rows.count == 1 ? editor.releaseRows(Set(editor.draft.rows.map(\.id))) : []
        return Section {
            albumField(.album, trailing: { room in
                AnyView(TagReleaseMenu(current: editor.draft.release(alone: alone, from: editor.shelf), one: editor.draft.rows.count == 1, room: room, playlist: editor.isPlaylist()) { mark in
                    pickRelease(mark, rows: nil, alone: alone, cell: TagCell(row: Self.albumRow, field: .album))
                })
            })
            albumField(.artist)
            albumYearField
        }
    }

    /// The focus of an album-wide field, which belongs to no single row.
    static let albumRow = "\u{1F}album"

    private func albumField(_ field: TagField, trailing: ((CGFloat) -> AnyView)? = nil) -> some View {
        let shared = editor.draft.shared(field)
        let cell = TagCell(row: Self.albumRow, field: field)
        let changed = editor.draft.rows.contains { $0.editable && $0[field].trimmed != field.text(in: $0.tags) }
        // A field that gets the focus remembers the rows once, so Undo takes back the whole text typed into it.
        return TagInspectorField(name: field.name, text: Binding(get: { shared ?? "" }, set: { editor.draft.setAll(field, $0, remember: false) }),
                                 placeholder: shared == nil ? "Mixed" : "", numeric: field.numeric, identifier: "tag-album-\(field.rawValue)",
                                 completes: field.completesArtists, focus: { focus = cell }, trailing: trailing,
                                 suggestion: editor.suggested(field)?.text, use: { editor.use(field) },
                                 alternatives: editor.alternatives(field), pick: { editor.pick($0, field: field) })
            .focused($focus, equals: cell)
            .onSubmit { advance(from: cell) }
            .listRowBackground(Self.background(changed))
            .listRowInsets(Self.rowInsets)
    }

    private var albumYearField: some View {
        let shared = editor.draft.shared(.year)
        let changed = editor.draft.rows.contains { $0.editable && $0[.year] != TagField.year.text(in: $0.tags) }
        return TagYearField(name: TagField.year.name, year: Binding(get: { shared ?? "" }, set: { editor.draft.setAll(.year, $0, remember: false) }),
                            mixed: shared == nil, identifier: "tag-album-year", suggestion: editor.suggested(.year)?.text,
                            use: { editor.use(.year) }, alternatives: editor.alternatives(.year), pick: { editor.pick($0, field: .year) },
                            open: $yearOpen, opening: openingYear)
            .listRowBackground(Self.background(changed))
            .listRowInsets(Self.rowInsets)
    }

    /// The album's songs, which a drag by their handle puts in a new order, numbered 1…n.
    private var songRows: some View {
        Section {
            ForEach(editor.draft.rows) { row in
                let original = editor.cleanedOriginal(.title, row: row.id)
                HStack(alignment: .top, spacing: 8) {
                    songField(.track, row: row)
                        .frame(width: 30)
                    // A title that a cleanup changed keeps its text from before under it, also while it is edited.
                    VStack(alignment: .leading, spacing: 0) {
                        songField(.title, row: row)
                        if let original {
                            TagOriginalText(original: original, name: TagField.title.name)
                                .padding(.bottom, 8)
                        }
                    }
                    if let error = row.error { errorPill(error).frame(minHeight: 38) }
                    if let original {
                        MagicButton(label: MagicButton.restoreHelp(TagField.title.name), symbol: "arrow.uturn.backward", identifier: "tag-restore",
                                    disabled: !row.editable) { editor.restoreCleaned(.title, row: row.id) }
                            .accessibilityValue(original)
                    } else if editor.canClean {
                        MagicButton(label: MagicButton.help(.title), working: editor.cleaning.contains(TagCell(row: row.id, field: .title)), disabled: !row.editable) {
                            Task { await editor.clean([.title], rows: [row.id]) }
                        }
                    }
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

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
