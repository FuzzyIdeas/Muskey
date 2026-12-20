import SwiftUI

/// The albums as vinyl sleeves in a grid that fills the width. In A–Z they are sorted by artist, and a library of more
/// than 24 albums is split under the first letters of its artists, which the index on the right edge jumps to, with
/// folders of songs without tags last. Smart and Random show one Albums section in the order of the last draw. The
/// first heading picks the order, as in CarPlay. A tap on a sleeve plays the album, and a long press opens its songs
/// under its row, which the list then scrolls to the top so they start on screen. The Album view setting can show the
/// vinyl cabinet in place of the grid, in any order. The top shelf comes first: the Recordings box while there are
/// recordings, and the albums put on the shelf, newest first. The hidden albums come last, under Hidden, newest first.
struct SongsAlbumGrid: View {
    let state: SongsState
    /// The width of a row of the list, which the first row measures.
    @Binding var width: CGFloat
    @Environment(AppModel.self) private var model

    var body: some View {
        let layout = SongsSleeveLayout(width: width)
        let groups = Self.groups(state: state, model: model)
        // The album order stays on the albums' first heading, under the top shelf and never on Hidden.
        let first = groups.first { !$0.shelf && !$0.hidden }?.id
        ForEach(groups) { group in
            let rows = group.rows(of: layout.columns)
            let open = rows.firstIndex { row in row.albums.contains { $0.id == state.expandedAlbumID } }
            Section {
                sleeveRows(rows.prefix(open.map { $0 + 1 } ?? rows.count), layout: layout)
            } header: {
                SongsHeader(group.title, id: group.hidden ? "hidden-heading" : nil) {
                    // The row of buttons under the two columns of an upright iPad window has them already.
                    if group.id == first, !state.padColumns { SongsAlbumOrderControls(state: state) }
                }
            }
            .sectionIndexLabel(group.indexLabel)
            .listSectionSpacing(.compact)
            // The open album's songs go under the row that holds its sleeve, and the rows after it follow them.
            if let open, let album = rows[open].albums.first(where: { $0.id == state.expandedAlbumID }) {
                openAlbumSongs(album)
                if open + 1 < rows.count {
                    Section {
                        sleeveRows(rows.suffix(from: open + 1), layout: layout)
                    }
                }
            }
        }
    }

    /// The sections of the grid: the top shelf, with the Recordings box first while there are recordings and the
    /// shelf's albums after it, newest first, then the other albums under letters in A–Z or under one heading in the
    /// other orders, and the hidden albums last.
    @MainActor static func groups(state: SongsState, model: AppModel) -> [SongsAlbumGroup] {
        let (shelf, albums, hidden) = state.shelvedAlbums()
        let box = RecordingsBox(model.studio?.recordings ?? [])
        let top = shelf.isEmpty && box == nil ? [] : [SongsAlbumGroup(title: SongsAlbumGroup.shelfTitle, albums: shelf.reversed(), shelf: true, box: box)]
        let bottom = hidden.isEmpty ? [] : [SongsAlbumGroup(title: SongsAlbumGroup.hiddenTitle, albums: hidden, hidden: true)]
        return top + (model.settings.songsAlbums == .alphabetical ? SongsAlbumGroup.groups(albums) : SongsAlbumGroup.drawn(albums)) + bottom
    }

    /// The id of the row of sleeves that holds an album, for a list `width` wide.
    @MainActor static func row(of albumID: String, state: SongsState, model: AppModel, width: CGFloat) -> String? {
        let layout = SongsSleeveLayout(width: width)
        for group in groups(state: state, model: model) {
            if let row = group.rows(of: layout.columns).first(where: { $0.albums.contains { $0.id == albumID } }) { return row.id }
        }
        return nil
    }

    /// The songs of the open album, under the row of sleeves that holds it.
    private func openAlbumSongs(_ album: Album) -> some View {
        Section {
            SongsAlbumSongs(album: album, state: state, rowBackground: Theme.card)
        } header: {
            SongsOpenAlbumHeader(album: album, state: state)
        }
    }

    /// The rows of one section. The list rounds the corners of a section's first and last rows, so those get more
    /// room above or below, which keeps the sleeves and the titles clear of the rounding.
    private func sleeveRows(_ rows: ArraySlice<SongsSleeveRowItems>, layout: SongsSleeveLayout) -> some View {
        // The scroll id is the row's identity in the ForEach, so the list can scroll to a row below the fold that it
        // hasn't built yet: an id set with `.id` inside the row is only known once the row is built.
        ForEach(rows, id: \.scrollID) { row in
            SongsSleeveRow(row: row, layout: layout, state: state, width: $width,
                           top: row.id == rows.first?.id ? 14 : 5, bottom: row.id == rows.last?.id ? 18 : 5)
        }
    }
}

/// The albums under one heading of the grid: a letter, Untagged, or Albums for a small library.
struct SongsAlbumGroup: Identifiable {
    var title: String
    var indexLabel: String?
    var albums: [Album]
    /// The albums of the top shelf.
    var shelf = false
    /// The Recordings box, at the start of the top shelf.
    var box: RecordingsBox?
    /// The hidden albums of the bottom shelf.
    var hidden = false

    var id: String { shelf ? "top-shelf" : hidden ? "hidden-shelf" : title }

    static let shelfTitle = "Top shelf"
    static let hiddenTitle = "Hidden"

    /// Up to this many albums show under one Albums heading, without letters.
    static let unlettered = 24

    /// The albums in A–Z, under the first letters of their artists once there are more than `unlettered`.
    static func groups(_ albums: [Album]) -> [SongsAlbumGroup] {
        guard albums.count > unlettered else { return albums.isEmpty ? [] : [SongsAlbumGroup(title: "Albums", albums: albums)] }
        // The albums come by artist, so an artist's albums are next to each other.
        var artists: [(name: String, albums: [Album])] = []
        for album in albums {
            if let last = artists.indices.last, artists[last].name == album.artist {
                artists[last].albums.append(album)
            } else {
                artists.append((album.artist, [album]))
            }
        }
        var groups: [SongsAlbumGroup] = []
        for artist in artists {
            let untagged = artist.albums.allSatisfy(\.untagged)
            let title = untagged ? "Untagged" : letter(of: artist.name)
            if let last = groups.indices.last, groups[last].title == title {
                groups[last].albums += artist.albums
            } else {
                groups.append(SongsAlbumGroup(title: title, indexLabel: untagged ? nil : title, albums: artist.albums))
            }
        }
        return groups
    }

    /// The first letter of a name without its accent, as the index shows it: Ș is under S, and digits under #.
    static func letter(of name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespaces).first else { return "#" }
        let letter = String(first).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).uppercased()
        return letter.first?.isLetter == true ? letter : "#"
    }

    /// Recently added, Smart and Random: every album under one heading, in the order of the songs face.
    static func drawn(_ albums: [Album]) -> [SongsAlbumGroup] {
        albums.isEmpty ? [] : [SongsAlbumGroup(title: "Albums", albums: albums)]
    }

    /// The rows of the section. The Recordings box takes the first place of the first row.
    func rows(of columns: Int) -> [SongsSleeveRowItems] {
        guard let box else {
            return stride(from: 0, to: albums.count, by: columns).map { SongsSleeveRowItems(albums: Array(albums[$0 ..< min($0 + columns, albums.count)])) }
        }
        let first = min(max(columns - 1, 0), albums.count)
        return [SongsSleeveRowItems(albums: Array(albums[..<first]), box: box)]
            + stride(from: first, to: albums.count, by: columns).map { SongsSleeveRowItems(albums: Array(albums[$0 ..< min($0 + columns, albums.count)])) }
    }
}

/// The albums of one row of the grid, after the Recordings box on the first row of the top shelf.
struct SongsSleeveRowItems: Identifiable {
    var albums: [Album]
    var box: RecordingsBox?
    var id: String { box != nil ? "recordings-box" : albums.first?.id ?? "" }

    /// The id that the list scrolls to, for the row whose first album has this id.
    static func scrollID(_ id: String) -> String { "sleeve-row." + id }
    var scrollID: String { Self.scrollID(id) }
}

/// The size of the sleeves: as many columns as fit, at least three, and each sleeve as wide as its column allows once
/// the room for the record beside it is left.
struct SongsSleeveLayout {
    let columns: Int
    let tile: CGFloat
    let sleeve: CGFloat

    static let gutter: CGFloat = 10
    static let smallestTile: CGFloat = 112
    /// The share of a sleeve's width that the record shows beside it, resting and pulled out.
    static let restingPeek: CGFloat = 0.08
    static let pulledPeek: CGFloat = 0.18

    /// `width` is the width of a row of the list, the same as its cards, or 0 before a row measured it.
    init(width: CGFloat) {
        let room = width > 0 ? width : 3 * Self.smallestTile + 2 * Self.gutter
        columns = max(3, Int((room + Self.gutter) / (Self.smallestTile + Self.gutter)))
        tile = (room - Self.gutter * CGFloat(columns - 1)) / CGFloat(columns)
        sleeve = tile / (1 + Self.pulledPeek)
    }
}

/// One row of sleeves, as wide as the cards of the list, so the grid lines up with the rows above and below it.
private struct SongsSleeveRow: View {
    let row: SongsSleeveRowItems
    let layout: SongsSleeveLayout
    let state: SongsState
    @Binding var width: CGFloat
    var top: CGFloat = 5
    var bottom: CGFloat = 5

    var body: some View {
        HStack(alignment: .top, spacing: SongsSleeveLayout.gutter) {
            if let box = row.box {
                SongsRecordingsTile(box: box, layout: layout)
            }
            ForEach(row.albums) { album in
                SongsSleeveTile(album: album, rowID: row.id, layout: layout, state: state)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured in
            if abs(measured - width) > 0.5 { width = measured }
        }
        .padding(.top, top)
        .padding(.bottom, bottom)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

/// An album as a record in its sleeve: the cover printed on the sleeve and the record showing at its open side. The
/// record slides further out while the album is open or plays, and turns while it plays. In the two columns of an
/// upright iPad window, a tap picks the album that the right side shows, and that album's sleeve has the honey ring.
struct SongsSleeveTile: View {
    let album: Album
    /// The row that holds the sleeve, which the list scrolls to once the album opens.
    let rowID: String
    let layout: SongsSleeveLayout
    let state: SongsState
    /// The line under the title in place of the artist, as the song count under the albums of one artist.
    var subtitleText: String?
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var longPressed = false

    private var expanded: Bool { state.expandedAlbumID == album.id }
    /// The album that the right side of an upright iPad window shows.
    private var picked: Bool { state.padColumns && state.padAlbumID == album.id }

    var body: some View {
        let playing = model.player.song.map(model.library.albumID(of:)) == album.id
        // Every song of the album waits for a Mac that doesn't answer: the sleeve is dimmed, and a tap opens its songs.
        let waiting = !album.songs.contains(where: model.canPlay)
        let side: CGFloat = layout.sleeve
        let record: CGFloat = side * 0.92
        let peek: CGFloat = expanded || playing ? SongsSleeveLayout.pulledPeek : SongsSleeveLayout.restingPeek
        let pulled: CGFloat = side * (1 + peek) - record
        let tile = Button {
            guard !longPressed else {
                longPressed = false
                return
            }
            if state.padColumns {
                state.pickPadAlbum(album)
            } else {
                state.playAlbum(album, row: rowID)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                ZStack(alignment: .leading) {
                    SongsRecord(song: album.coverSong, size: record, spinning: playing && model.player.isPlaying)
                        .offset(x: pulled)
                        .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.2), value: peek)
                    SongsSleeve(song: album.coverSong, side: side, open: expanded || picked)
                }
                .frame(width: layout.tile, height: side, alignment: .leading)
                .padding(.bottom, 6)
                Text(album.title)
                    .font(Theme.font(13, .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(subtitle)
                    .font(Theme.font(12, .medium))
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .lineLimit(1)
            }
            .opacity(waiting ? SongsRow.waitingOpacity : 1)
            .frame(width: layout.tile, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(SongsPressStyle())
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in
            // The tap that ends a long press doesn't play the album.
            longPressed = true
            state.toggleAlbum(album.id, row: rowID)
            Task {
                try? await Task.sleep(for: .seconds(1))
                longPressed = false
            }
        })
        accessible(tile, waiting: waiting)
    }

    /// The tile for VoiceOver: the album, its artist, and what the long press and the swipes do as actions.
    private func accessible(_ tile: some View, waiting: Bool) -> some View {
        let value: String = waiting ? "\(subtitle), Not reachable" : subtitle
        let songs: LocalizedStringKey = expanded ? "Close songs" : "Songs"
        return tile
            .accessibilityLabel(album.title)
            .accessibilityValue(value)
            .accessibilityAddTraits(expanded || picked ? .isSelected : [])
            .accessibilityAction(named: songs) { state.toggleAlbum(album.id, row: rowID) }
            .accessibilityAction(named: "Queue") { state.queueAlbum(album) }
            .accessibilityAction(named: model.library.isHidden(album) ? "Unhide album" : "Hide album") { state.toggleHidden(album) }
            .accessibilityAction(named: "Delete album") { state.askDelete(album.songs, name: album.title, from: .album(album.id)) }
            .accessibilityIdentifier("album-tile.\(album.title)")
    }

    /// The artist, or for a folder of songs without tags (named after the folder, like its artist), its song count.
    private var subtitle: String {
        if let subtitleText { return subtitleText }
        guard album.untagged else { return album.artist }
        return album.songs.count == 1 ? "1 song" : "\(spacedCount(album.songs.count)) songs"
    }
}

/// A record sleeve: the cover printed on thin card, with a paper edge and a soft shadow. The sleeves of the flow go
/// without the shadow, since it would be drawn again on every frame that they move.
struct SongsSleeve: View {
    let song: Song?
    let side: CGFloat
    let open: Bool
    var shadow = true
    var radius = Self.radius
    /// The styles of the riffle's sleeves. The grid's sleeves stay clean.
    var wear: SleeveWear?

    static let radius: CGFloat = 3

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        SongsCover(song: song, size: side, radius: radius, wear: wear)
            // Card under the cover, so a sleeve without a cover hides its record like the others.
            .background { shape.fill(Theme.card) }
            .overlay {
                // The light on printed card. A dark shade by the open side read as a smudge on pale covers.
                LinearGradient(stops: [.init(color: .white.opacity(0.1), location: 0), .init(color: .clear, location: 0.45)],
                               startPoint: .leading, endPoint: .trailing)
                    .clipShape(shape)
                    .allowsHitTesting(false)
            }
            .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75) }
            .overlay { shape.strokeBorder(SongsPalette.honey, lineWidth: open ? 3 : 0) }
            .modifier(SongsShadow(on: shadow, radius: side * 0.035, y: side * 0.025))
    }
}

/// The soft shadow under a sleeve or a record, left out where it would be drawn on every frame of a motion.
struct SongsShadow: ViewModifier {
    let on: Bool
    let radius: CGFloat
    let y: CGFloat
    /// One shadow for the whole view, rather than one for each of its layers.
    var composite = true

    func body(content: Content) -> some View {
        if !on {
            content
        } else if composite {
            content.compositingGroup().shadow(color: Theme.shadow, radius: radius, y: y)
        } else {
            content.shadow(color: Theme.shadow, radius: radius, y: y)
        }
    }
}

/// Queue's icon and name, or its icon alone in a crowded heading.
private struct QueueLabelStyle: LabelStyle {
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        if compact {
            configuration.icon
        } else {
            Label(configuration)
        }
    }
}

/// The buttons of an open album's heading, in their order from the left.
enum SongsAlbumAction: CaseIterable {
    case fullAlbum, analyze, queue, shuffle, openIn, more
}

/// The heading over an open album's songs: the artist, which plays all of the artist's albums on a tap, Queue, which
/// adds the album to the Queue, the ↗ button with the album and its artist on other sites, and the More menu, which
/// hides or deletes the album or its artist. The sleeves keep their long press for opening the album, so these actions
/// live here. A Delete that failed shows its red pill here in place of Queue and More. A session album has its line
/// under it, with Edit parts.
struct SongsOpenAlbumHeader: View {
    let album: Album
    let state: SongsState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SongsArtistPlay(album: album, state: state)
                SongsPlaylistSyncButton(album: album, state: state)
                Spacer(minLength: 0)
                SongsSaveOrder(album: album)
                SongsAlbumActions(album: album, state: state)
            }
            .frame(minHeight: 28)
            if album.session {
                SessionAlbumLine(album: album)
            }
        }
        .textCase(nil)
    }
}

/// Some of the buttons of an open album's heading, in their order. A Delete or a Hide that failed, its spinner, and a
/// Full Album search that failed take the place of every button, in the group that holds More.
struct SongsAlbumActions: View {
    let album: Album
    let state: SongsState
    var actions = SongsAlbumAction.allCases
    @Environment(AppModel.self) private var model

    private var controls: [SongsControl] { [.album(album.id), .artist(album.artist)] }
    /// The album stands on the bottom shelf.
    private var hidden: Bool { model.library.isHidden(album) }

    var body: some View {
        HStack(spacing: 8) {
            if let control = controls.first(where: { state.controlFailures[$0] != nil }), let failure = state.controlFailures[control] {
                if has(.more) {
                    SongsControlFailure(failure: failure) { state.clearFailure(control) }
                }
            } else if controls.contains(where: state.working.contains) {
                if has(.more) {
                    ProgressView().controlSize(.small)
                }
            } else if FullAlbums.shared.failures[album.id] != nil {
                // Like the failures above, a failed Full Album search takes the place of the other buttons.
                if has(.more) {
                    SongsFullAlbumButton(album: album, state: state)
                }
            } else {
                if has(.fullAlbum) {
                    SongsFullAlbumButton(album: album, state: state)
                }
                if has(.analyze) {
                    SongsAnalyzeButton(songs: album.songs, offersStart: false)
                }
                if has(.queue) && !queueInMore {
                    queueButton
                }
                if has(.shuffle) && album.songs.count > 1 {
                    shuffleControls
                }
                if has(.openIn) && !openInMore {
                    OpenInButton(subjects: OpenIn.album(album))
                }
                if has(.more) {
                    moreMenu
                }
            }
        }
    }

    private func has(_ action: SongsAlbumAction) -> Bool { actions.contains(action) }

    /// Every button on one row, beside the artist's name.
    private var oneRow: Bool { actions.count == SongsAlbumAction.allCases.count }

    /// Full Album shows in this group of buttons.
    private var fullAlbumHere: Bool { has(.fullAlbum) && state.showsFullAlbum(album) }

    /// With a running Analyze beside Full Album as well, even Queue's icon leaves the artist's name a few letters on an
    /// iPhone, so on one row Queue moves into the More menu until one of the two is done.
    private var queueInMore: Bool {
        oneRow && fullAlbumHere && model.keys.isRunning(album.songs)
    }

    /// Analyze in the More menu, while a song of the album has no key that Muskey can read and Analyze isn't running.
    private var analyzeInMore: Bool {
        !model.keys.isRunning(album.songs) && model.keys.canAnalyze(album.songs)
    }

    /// Beside Full Album on one row, the ↗ button would leave the artist's name no width, so Open in moves into More.
    private var openInMore: Bool { oneRow && fullAlbumHere && !OpenIn.album(album).isEmpty }

    private var moreMenu: some View {
        SongsMoreMenu {
            // Edit first, since it is used the most.
            Button { state.editTags(album) } label: { Label("Edit Album", systemImage: "pencil") }
            if analyzeInMore {
                Button {
                    Haptics.tap()
                    model.keys.analyze(album.songs)
                } label: { Label("Analyze Keys", systemImage: "waveform") }
            }
            SongsPlaylistSyncToggle(album: album, state: state)
            Divider()
            // A hidden album stands on the bottom shelf, and only Unhide Album takes it off.
            if !hidden, model.library.shelved(album) != nil {
                Button { state.setTopShelf(album, false) } label: {
                    Label("Remove from Top Shelf", systemImage: "rectangle.stack.badge.minus")
                }
            } else if !hidden {
                Button { state.setTopShelf(album, true) } label: {
                    Label("Add to Top Shelf", systemImage: "rectangle.stack.badge.plus")
                }
            }
            if queueInMore {
                Button { state.queueAlbum(album) } label: {
                    Label("Queue Album", systemImage: "text.line.last.and.arrowtriangle.forward")
                }
            }
            if openInMore {
                OpenInMenu(subjects: OpenIn.album(album))
            }
            if queueInMore || openInMore {
                Divider()
            }
            if hidden {
                Button { state.toggleHidden(album) } label: { Label("Unhide Album", systemImage: "eye") }
            } else {
                Button { state.toggleHidden(album) } label: { Label("Hide Album", systemImage: "eye.slash") }
            }
            if !album.untagged {
                Button { state.hide(.artist(album.artist)) } label: { Label("Hide Artist", systemImage: "eye.slash") }
            }
            Divider()
            Button(role: .destructive) {
                state.askDelete(album.songs, name: album.title, from: .album(album.id))
            } label: { Label("Delete Album", systemImage: "trash") }
            if !album.untagged {
                Button(role: .destructive) {
                    state.askDelete(model.library.songs(ofArtist: album.artist), name: album.artist, from: .artist(album.artist))
                } label: { Label("Delete Artist", systemImage: "trash") }
            }
        }
        .accessibilityIdentifier("album-more")
    }

    /// Beside Full Album, or beside a running Analyze with every button on one row, Queue shows its icon alone rather
    /// than a name cut short.
    private var compactQueue: Bool {
        fullAlbumHere || oneRow && model.keys.isRunning(album.songs)
    }

    /// Shuffle, which plays the album in a new smart shuffle and lists its songs in that order.
    @ViewBuilder private var shuffleControls: some View {
        let player = model.player
        ShuffleButton(shuffled: player.context == .album(id: album.id) && player.isShuffled,
                      shuffle: { state.shuffleAlbum(album, turnsPage: false) },
                      playInOrder: { withAnimation(.snappy(duration: 0.35)) { player.playInOrder() } })
    }

    private var queueButton: some View {
        Button {
            state.queueAlbum(album)
        } label: {
            Label("Queue", systemImage: "text.line.last.and.arrowtriangle.forward")
                .labelStyle(QueueLabelStyle(compact: compactQueue))
                .font(Theme.font(12, .semibold))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Theme.fill, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Queue album")
        .accessibilityIdentifier("album-queue")
    }
}

/// Save order in an album's heading, while the album plays in a shuffled order that differs from its own.
struct SongsSaveOrder: View {
    let album: Album
    @Environment(AppModel.self) private var model

    var body: some View {
        let player = model.player
        if player.context == .album(id: album.id), player.canSaveOrder {
            SaveOrderButton(state: player.orderSave) { Task { await player.saveOrder() } }
                .transition(.opacity)
        }
    }
}

/// The artist of an open album, which plays all of the artist's albums on a tap.
struct SongsArtistPlay: View {
    let album: Album
    let state: SongsState

    var body: some View {
        Button {
            state.playArtist(album.artist)
        } label: {
            HStack(spacing: 6) {
                Marquee {
                    Text(album.artist)
                        .font(Theme.font(13, .semibold))
                        .foregroundStyle(Theme.muted.opacity(0.8))
                }
                Image(systemName: "play.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 22, height: 22)
                    .background(Theme.fill, in: .circle)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play \(album.artist)")
        .accessibilityIdentifier("artist-play.\(album.artist)")
    }
}

/// The ⋯ button of a heading, with its menu of Hide and Delete.
struct SongsMoreMenu<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu(content: content) {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.ink)
                .frame(width: 34, height: 26)
                .background(Theme.fill, in: .capsule)
                .contentShape(.capsule)
        }
        // The items keep their order when the menu opens upwards, low on the screen, so Edit stays at the top.
        .menuOrder(.fixed)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("More")
    }
}

/// The red pill of a heading or a folder row whose Delete or Remove failed, with Retry and the ✕.
struct SongsControlFailure: View {
    let failure: SongsRowFailure
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            if let pill = failure.pill {
                Pill(text: pill.text, tint: Theme.redTint, textColor: Theme.redText)
                    .fixedSize()
                    .accessibilityIdentifier("control-failure")
            }
            if let retry = failure.retry {
                SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText, height: 26) { retry() }
                    .accessibilityIdentifier("control-retry")
            }
            SongsDismissButton(action: dismiss)
                .accessibilityIdentifier("control-dismiss")
        }
    }
}

/// The order of the albums, on the right of the grid's first heading: a pill that names the order and opens a menu of
/// the three, as CarPlay's bar has it, and in Smart and Random the button that draws another order. The glass controls
/// at the bottom right carry them too, over the grid as over the vinyl cabinet.
struct SongsAlbumOrderControls: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let order = model.settings.songsAlbums
        HStack(spacing: 6) {
            AlbumViewSwitch(state: state)
            if order.draws {
                // Smart draws familiar and new albums in turns rather than a plain shuffle, so it gets a star.
                Button {
                    Haptics.tick()
                    withAnimation(.snappy(duration: 0.3)) { state.drawAlbumsAgain() }
                } label: {
                    Image(systemName: order == .smart ? "sparkle" : "shuffle")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 34, height: 26)
                        .background(Theme.fill, in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(order == .smart ? "Smart shuffle" : "Shuffle albums")
                .accessibilityIdentifier("albums-shuffle")
                .transition(.scale.combined(with: .opacity))
            }
            Menu {
                Picker("Album order", selection: Binding(get: { order }, set: { new in
                    withAnimation(.snappy(duration: 0.3)) { state.setAlbumOrder(new) }
                })) {
                    ForEach(AlbumOrder.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(order.title).font(Theme.font(14, .bold))
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Theme.fill, in: .capsule)
                .contentShape(.capsule)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Album order")
            .accessibilityValue(order.title)
            .accessibilityIdentifier("albums-order")
        }
        .textCase(nil)
    }
}

/// The vinyl cabinet or the grid, as two glyphs beside the album order, on the grid's first heading and in the glass
/// controls at the bottom right. A tap sets the Album view setting to the one that it shows, for every order, until
/// Settings sets it back to Adaptive.
struct AlbumViewSwitch: View {
    let state: SongsState
    /// The height of the capsule: 26 on the grid's heading, the glass controls' 48 at the bottom right.
    var height: CGFloat = 26
    var onPick: () -> Void = {}

    var body: some View {
        let cabinet = state.showsCabinet
        HStack(spacing: 2) {
            segment(.cabinet, symbol: "square.stack", label: "Vinyl cabinet", on: cabinet)
            segment(.grid, symbol: "square.grid.2x2", label: "Grid", on: !cabinet)
        }
        .padding(3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Album view")
    }

    private func segment(_ view: AlbumView, symbol: String, label: String, on: Bool) -> some View {
        Button {
            guard !on else { return }
            Haptics.tick()
            onPick()
            withAnimation(.snappy(duration: 0.3)) { state.setAlbumView(view) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: height > 30 ? 16 : 12, weight: .bold))
                .foregroundStyle(on ? Theme.ink : Theme.muted.opacity(0.7))
                .frame(width: height + 4, height: height - 6)
                .background(on ? Theme.ink.opacity(0.12) : .clear, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(view == .cabinet ? "albums-view-cabinet" : "albums-view-grid")
    }
}

/// An album's songs in a sheet from the bottom, after a long press on the front sleeve of Smart and Random: its title,
/// the heading that the grid's open album has (the artist, Queue and More) and its songs. A song plays and turns the
/// page, which closes the sheet.
struct SongsAlbumSheet: View {
    let album: Album
    let state: SongsState

    var body: some View {
        List {
            Section {
                SongsAlbumSongs(album: album, state: state, rowBackground: Theme.card)
            } header: {
                SongsAlbumTitle(album: album, state: state, titleID: "album-sheet-title")
                    .padding(.top, 14)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 40)
        .songsTwoFingerPick(state: state)
        .animation(.snappy(duration: 0.25), value: state.albumSelecting)
        .overlay(alignment: .bottom) { SongsToastView(state: state) }
        .onDisappear { if state.albumSelecting == album.id { state.stopSelecting() } }
        .songsDeleteDialogs(state: state)
        .songsTagEditor(state: state)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("album-sheet")
    }
}

/// The album's title over the artist, with the album's buttons, for the album's sheet and the back of the riffle's
/// front cover. The buttons sit beside the title, from the right, as long as the title still fits on one line beside
/// them, and the rest go on the artist's row. ↗ and More always sit beside the title, which then takes two lines when
/// it needs them. The artist's name gets the width that the buttons leave on its row.
struct SongsAlbumTitle: View {
    let album: Album
    let state: SongsState
    /// The title's identifier for UI tests, which tells the sheet from the back of the cover.
    let titleID: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            heading(raised: 5)
            heading(raised: 4)
            heading(raised: 3)
            heading(raised: 2)
        }
        .textCase(nil)
    }

    /// The title with the last `raised` buttons beside it, and the artist with the others.
    private func heading(raised: Int) -> some View {
        let all = SongsAlbumAction.allCases
        let wraps = raised == 2
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text(album.title)
                    .font(Theme.font(24, .bold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(wraps ? 2 : 1)
                    .fixedSize(horizontal: !wraps, vertical: false)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(titleID)
                Spacer(minLength: 0)
                SongsAlbumActions(album: album, state: state, actions: Array(all.suffix(raised)))
                    // Centred on the first line of the title.
                    .padding(.top, 2)
            }
            HStack(spacing: 8) {
                SongsArtistPlay(album: album, state: state)
                SongsPlaylistSyncButton(album: album, state: state)
                Spacer(minLength: 0)
                // On the artist's row, whose width never decides the heading, so the buttons beside the title stay
                // where they are when it shows.
                SongsSaveOrder(album: album)
                SongsAlbumActions(album: album, state: state, actions: Array(all.dropLast(raised)))
            }
            .frame(minHeight: 28)
            // The artist's name scrolls when it is too long, so its row never decides which of the headings fits.
            .frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            if album.session {
                SessionAlbumLine(album: album)
                    .frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// The album's songs as rows of a list, numbered by track, with the swipes of every song row. A song plays with the
/// album after it. While the album plays shuffled, the rows come in the order that plays, with their track numbers.
/// Every row has a second line: the song's artist in an album of several artists, with the length under the key, and
/// the length and tempo in an album of one artist.
struct SongsAlbumSongs: View {
    let album: Album
    let state: SongsState
    let rowBackground: Color
    /// The tint of the tiles, from the cover. Without one, the list loads the cover's thumbnail for it.
    var tint: Color?
    /// Only these songs of the album's own order, for one side of the record on an upright iPad window. Every song
    /// lists while the album plays shuffled.
    var tracks: Range<Int>?
    /// The marks of each track of a session album, by file name.
    @State private var marks: [String: Int] = [:]
    @State private var cover: UIImage?
    @Environment(AppModel.self) private var model

    /// The album's songs in the order that plays: the shuffled one while the album plays shuffled.
    private var songs: [Song] {
        let player = model.player
        guard Self.shuffled(album, player) else {
            guard let tracks else { return album.songs }
            return Array(album.songs[tracks.clamped(to: album.songs.indices)])
        }
        let byID = Dictionary(album.songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = player.contextSongs.compactMap { byID[$0.id] }
        let listed = Set(ordered.map(\.id))
        return ordered + album.songs.filter { !listed.contains($0.id) }
    }

    var body: some View {
        let digits = String(album.songs.map(\.trackNumber).max() ?? 0).count
        let artists = !album.session && album.songs.contains { album.otherArtist(of: $0) != nil }
        let tint = tint ?? (cover ?? album.coverSong.flatMap(model.artwork.cachedThumbnail))?.listTint()
        let first = album.songs.first?.id
        let widestLength = artists ? album.songs.map { timeText($0.duration) }.max { $0.count < $1.count } : nil
        ForEach(songs) { song in
            // A track of a session album shows its length, tempo and marks under its name.
            let file = song.source.path.map { ($0 as NSString).lastPathComponent } ?? ""
            let selecting = state.albumSelecting == album.id
            SongsRow(song: song, context: .album(id: album.id), leading: .track, numberDigits: digits, numberTiles: true,
                     tint: tint, widestLength: widestLength,
                     subtitle: album.session ? SessionAlbumInfo.trackLine(song, marks: marks[file]) : artists ? song.artist : Self.lengthLine(song),
                     state: state, testID: "album", selected: selecting ? state.albumPicked.contains(song.id) : nil,
                     select: selecting ? { state.togglePicked(song) } : nil)
                .songsSwipes(song, state: state)
                .songsPickFrame(song, album: album, state: state)
                .listRowBackground(rowBackground)
                .listRowSeparator(.hidden)
                // Only the first row loads the marks of a session album's tracks, and the cover for the tint.
                .task(id: album.session && song.id == first ? album.id : "") {
                    guard album.session, song.id == first else { return }
                    marks = await SessionAlbumInfo.marks(album)
                }
                .task(id: self.tint == nil && song.id == first ? album.coverSong?.coverID ?? "" : "") {
                    guard self.tint == nil, song.id == first, let coverSong = album.coverSong else { return }
                    cover = await model.artwork.thumbnail(for: coverSong)
                }
        }
    }

    /// The album plays in a shuffled order, which its list then follows.
    static func shuffled(_ album: Album, _ player: Player) -> Bool {
        player.isShuffled && player.context == .album(id: album.id)
    }

    /// "3:12 · 92 BPM", leaving out what isn't known.
    static func lengthLine(_ song: Song) -> String {
        [song.duration > 0 ? timeText(song.duration) : nil, RecordingText.bpm(song.bpm)].compactMap { $0 }.joined(separator: " · ")
    }
}
