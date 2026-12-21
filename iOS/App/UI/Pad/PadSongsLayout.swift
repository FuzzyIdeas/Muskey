import SwiftUI

/// The songs face of an upright iPad window, in two columns over the row of buttons: the riffle, or the grid, on the
/// left, and on the right the front album (its title, the back of its sleeve and the other albums of its artist), or
/// the sidebar. The song that plays stands at the foot of the right column, above the row.
struct PadSongsLayout: View {
    @Bindable var state: SongsState
    @Environment(AppModel.self) private var model

    /// The space at the window's edges and between the two columns.
    static let margin: CGFloat = 24
    /// The space above the columns, under the status bar.
    static let top: CGFloat = 8
    /// The space between the player and the column above it, and between the columns and the row of buttons.
    static let gap: CGFloat = 16
    /// The space inside the sidebar around the player at its foot.
    static let sidebarInset: CGFloat = 8

    /// The width of each column in a window `width` points wide.
    static func columnWidth(_ width: CGFloat) -> CGFloat {
        max(0, ((width - 3 * margin) / 2).rounded(.down))
    }

    /// The room that the row of buttons takes at the bottom, with the space above it.
    static var rowRoom: CGFloat {
        SongsFloatingControls.size + SongsMiniPlayer.bottom(toast: false) + (SongsMiniPlayer.outer - SongsFloatingControls.size) / 2 + gap
    }

    /// The sidebar opening or closing.
    static func sidebarMotion(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.32)
    }

    var body: some View {
        let (shelf, albums, hidden) = state.shelvedAlbums()
        let all = shelf + albums + hidden
        GeometryReader { space in
            let width = Self.columnWidth(space.size.width)
            let height = max(0, space.size.height - Self.rowRoom)
            ZStack(alignment: .topLeading) {
                // The riffle stands in a frame as tall as the screen, from its left edge to the middle of the gap
                // between the columns, so its stacks go on under the status bar and the row of buttons, and their blur
                // spreads past the column's sides.
                if state.showsCabinet {
                    SongsSleeveFlow(albums: all, shelf: shelf.count, hidden: hidden.count, state: state, bleed: Self.margin,
                                    foot: Self.rowRoom)
                        .frame(width: width + 2 * Self.margin, height: space.size.height)
                        .scratchZone()
                }
                HStack(alignment: .top, spacing: Self.margin) {
                    if state.showsCabinet {
                        Color.clear.frame(width: width, height: height)
                    } else {
                        SongsList(state: state, column: true)
                            .frame(width: width, height: height)
                            .scratchZone()
                    }
                    right(all, width: width, height: height)
                        .frame(width: width, height: height, alignment: .top)
                }
                .padding(.horizontal, Self.margin)
            }
        }
        .background { PadFrontWatcher(albums: all, state: state) }
    }

    /// The album, or the sidebar, over the player.
    private func right(_ albums: [Album], width: CGFloat, height: CGFloat) -> some View {
        let playing = model.player.song != nil
        let sidebar = state.padSidebar != nil
        let player = playing ? PadSongsPlayer.height : 0
        return ZStack(alignment: .bottom) {
            if sidebar {
                PadSongsSidebar(state: state, playerRoom: playing ? player + 2 * Self.sidebarInset : 0)
                    .padding(.top, Self.top)
                    .transition(.opacity)
            } else if let album = shownAlbum(albums) {
                PadAlbumColumn(album: album, albums: albums, state: state, width: width,
                               height: height - Self.top - (playing ? player + Self.gap : 0))
                    .padding(.top, Self.top)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
            }
            if playing {
                PadSongsPlayer(state: state)
                    .padding(sidebar ? Self.sidebarInset : 0)
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    /// The album that the right side shows. The riffle's front album is read only until the watcher has picked one, so
    /// a riffle doesn't build this view again for every sleeve that passes.
    private func shownAlbum(_ albums: [Album]) -> Album? {
        state.padAlbumID.flatMap { id in albums.first { $0.id == id } } ?? {
            let front = state.albumFlow.front
            return albums.indices.contains(front) ? albums[front] : albums.first
        }()
    }
}

/// Picks the album that the right side shows from the riffle's front sleeve, once a riffle slows down, and a moment
/// after a pick has brought the riffle to the album that was picked.
private struct PadFrontWatcher: View {
    let albums: [Album]
    let state: SongsState

    var body: some View {
        let front = state.albumFlow.front
        let id = albums.indices.contains(front) ? albums[front].id : nil
        Color.clear
            .task(id: id) {
                guard let id, id != state.padAlbumID else { return }
                if state.padAlbumID != nil {
                    // A riffle passes several sleeves a second, and a pick riffles to the album that it picked.
                    let hold = state.padPickedAt.addingTimeInterval(1.2).timeIntervalSinceNow
                    try? await Task.sleep(for: .seconds(max(0.15, hold)))
                    guard !Task.isCancelled else { return }
                }
                state.padAlbumID = id
            }
            .accessibilityHidden(true)
    }
}

// MARK: Album

/// The front album on the right side: its title with Play and Shuffle, the back of its sleeve and the other albums of
/// its artist, or of the artists of a playlist.
private struct PadAlbumColumn: View {
    let album: Album
    /// Every album of the riffle, in its order.
    let albums: [Album]
    let state: SongsState
    let width: CGFloat
    /// The height that the column has above the player.
    let height: CGFloat
    @Environment(AppModel.self) private var model

    /// The space between the header and the back.
    static let headerGap: CGFloat = 18
    /// The space between the back and the albums under it.
    static let albumsGap: CGFloat = 24
    /// The back keeps at least this height, and the albums under it take one row or none to leave it that.
    static let smallestBack: CGFloat = 280
    /// The back keeps this height with two rows of albums under it.
    static let backWithTwoRows: CGFloat = 400

    var body: some View {
        let others = PadArtistAlbums.albums(for: album, in: model.library)
        let layout = SongsSleeveLayout(width: width)
        // The back is as tall as its songs, up to the height that the albums under it leave.
        let wanted = PadSleeveBack.height(album, sides: PadSleeveBack.sides(album, model.player))
        let room = height - PadAlbumHeader.height - Self.headerGap
        let two = room - Self.albumsGap - PadArtistAlbums.height(rows: 2, layout: layout)
        let one = room - Self.albumsGap - PadArtistAlbums.height(rows: 1, layout: layout)
        let rows = others.albums.isEmpty ? 0
            : others.albums.count > 3 && two >= min(wanted, Self.backWithTwoRows) ? 2
            : one >= min(wanted, Self.smallestBack) ? 1 : 0
        let back = min(wanted, rows == 2 ? two : rows == 1 ? one : room)
        VStack(alignment: .leading, spacing: 0) {
            PadAlbumHeader(album: album, state: state)
            PadSleeveBack(album: album, state: state)
                .frame(height: max(0, back))
                .padding(.top, Self.headerGap)
            if rows > 0 {
                PadArtistAlbums(heading: others.heading, count: others.count, albums: others.albums, oneArtist: others.oneArtist,
                                state: state, layout: layout, rows: rows)
                    .padding(.top, Self.albumsGap)
            }
        }
        .frame(height: max(0, height), alignment: .top)
    }
}

/// The front album's title over its artist, with Play and Shuffle on the right, as tall as the two lines.
private struct PadAlbumHeader: View {
    let album: Album
    let state: SongsState
    @Environment(AppModel.self) private var model

    /// The height of the round buttons, and of the title over the artist.
    static let height: CGFloat = 52

    var body: some View {
        let player = model.player
        let loaded = player.song.map(model.library.albumID(of:)) == album.id
        let shuffled = SongsAlbumSongs.shuffled(album, player)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title)
                    .font(Theme.font(26, .bold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("pad-album-title")
                Text(SongsSleeveFlow.subtitle(album))
                    .font(Theme.font(16, .medium))
                    .foregroundStyle(Theme.muted.opacity(0.75))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The album that plays pauses and plays again here, as in the dock.
            if loaded {
                PlayPauseOrb(size: Self.height, identifier: "pad-album-play")
            } else {
                HoneyOrbButton(systemImage: "play.fill", label: "Play album", identifier: "pad-album-play", size: Self.height) {
                    Haptics.tap()
                    state.playAlbum(album)
                }
            }
            if album.songs.count > 1 {
                Button {
                    state.shuffleAlbum(album, turnsPage: false)
                } label: {
                    SongsFloatingControls.glyph("shuffle", size: Self.height, ink: shuffled ? Theme.honeyText : Theme.ink)
                }
                .buttonStyle(.plain)
                .faceGlass(.regular.interactive(), in: .circle)
                .accessibilityLabel("Shuffle album")
                .accessibilityValue(shuffled ? "Shuffled" : "")
                .accessibilityIdentifier("pad-album-shuffle")
            }
        }
        .frame(height: Self.height)
    }
}

/// The back of the front album's sleeve: the artist and title printed small at the top, the songs on Side A and
/// Side B, and the album's facts at the foot. The songs scroll inside the card, and play as in the album's sheet.
private struct PadSleeveBack: View {
    let album: Album
    let state: SongsState
    @Environment(AppModel.self) private var model
    @State private var cover: UIImage?

    static let radius: CGFloat = 22
    /// The space between the card's edges and its text.
    static let inset: CGFloat = 16
    static let printedHeight: CGFloat = inset + 14 + 4
    static let sideHeight: CGFloat = 32
    static let factsHeight: CGFloat = 10 + 18 + inset - 2
    /// A song's row: a tile as tall as its two lines, with room above and under it.
    static let rowHeight: CGFloat = SongsRow.tileSize + 20

    /// A record of a few songs, or one that plays shuffled, lists its songs without the two sides.
    static func sides(_ album: Album, _ player: Player) -> Bool {
        album.songs.count >= 4 && !SongsAlbumSongs.shuffled(album, player)
    }

    /// The height of the whole back, with every song in view.
    static func height(_ album: Album, sides: Bool) -> CGFloat {
        printedHeight + 8 + CGFloat(album.songs.count) * rowHeight + (sides ? 2 * sideHeight : 0) + factsHeight
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        let tint = (cover ?? album.coverSong.flatMap(model.artwork.cachedThumbnail))?.listTint()
        let count = album.songs.count
        let sides = Self.sides(album, model.player)
        let half = (count + 1) / 2
        let rows = EdgeInsets(top: 0, leading: Self.inset - 4, bottom: 0, trailing: Self.inset - 4)
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "\(album.artist) · \(album.title)".uppercased())
                .font(Theme.font(11, .bold))
                .kerning(1.1)
                .foregroundStyle(Theme.muted.opacity(0.55))
                .lineLimit(1)
                .padding(.horizontal, Self.inset)
                .padding(.top, Self.inset)
                .padding(.bottom, 4)
                // The header above the card says the same.
                .accessibilityHidden(true)
            List {
                if sides {
                    side("Side A")
                    SongsAlbumSongs(album: album, state: state, rowBackground: .clear, tint: tint, tracks: 0 ..< half)
                        .listRowInsets(rows)
                    side("Side B")
                    SongsAlbumSongs(album: album, state: state, rowBackground: .clear, tint: tint, tracks: half ..< count)
                        .listRowInsets(rows)
                } else {
                    SongsAlbumSongs(album: album, state: state, rowBackground: .clear, tint: tint)
                        .listRowInsets(rows)
                }
            }
            .listStyle(.plain)
            .songsTwoFingerPick(state: state)
            .onDisappear { if state.albumSelecting == album.id { state.stopSelecting() } }
            .animation(.snappy(duration: 0.25), value: state.albumSelecting)
            .scrollContentBackground(.hidden)
            .scrollIndicators(.hidden)
            .environment(\.defaultMinListRowHeight, 32)
            .contentMargins(.vertical, 4, for: .scrollContent)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.03),
                                       .init(color: .black, location: 0.95), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            PadSleeveFacts(album: album)
                .padding(.horizontal, Self.inset)
                .padding(.top, 10)
                .padding(.bottom, Self.inset - 2)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Theme.separator)
                        .frame(height: 0.5)
                        .padding(.horizontal, Self.inset)
                }
        }
        .background(Theme.card, in: shape)
        .clipShape(shape)
        .task(id: model.coverRequest(album.coverSong)) {
            guard let song = album.coverSong else { return }
            cover = await model.artwork.thumbnail(for: song)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tracks")
        .accessibilityIdentifier("pad-back")
    }

    /// The heading of one side of the record, as a row of the list, since the list's own section headings stick to
    /// its top on a bar of their own.
    private func side(_ name: String) -> some View {
        SongsHeader(name)
            .listRowInsets(EdgeInsets(top: 4, leading: Self.inset, bottom: 0, trailing: Self.inset))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// The foot of the back: the key that most songs are in and the range of their tempos on the left, and the number of
/// songs and the album's length on the right. The key leads, in the ink and the style of the keys on the songs face,
/// and the rest stays quieter.
private struct PadSleeveFacts: View {
    let album: Album

    var body: some View {
        let songs = album.songs
        let key = Self.commonKey(songs)
        let tempo = Self.tempo(songs)
        let total = songs.reduce(0) { $0 + max(0, $1.duration) }
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let key {
                SongsKeyName(key: key)
                    .font(Theme.font(15, .bold))
                    .foregroundStyle(Theme.ink)
                    .accessibilityLabel(key.longName)
            }
            if let tempo {
                Text(verbatim: tempo)
                    .font(Theme.font(13, .medium))
                    .foregroundStyle(Theme.muted.opacity(0.7))
            }
            Spacer(minLength: 8)
            Text(verbatim: songs.count == 1 ? "1 song" : "\(spacedCount(songs.count)) songs")
                .font(Theme.font(13, .semibold))
                .foregroundStyle(Theme.ink.opacity(0.85))
            if total > 0 {
                Text(verbatim: "·")
                    .font(Theme.font(13, .medium))
                    .foregroundStyle(Theme.muted.opacity(0.4))
                    .accessibilityHidden(true)
                Text(verbatim: ListLength.words(minutes: max(1, Int((total / 60).rounded()))))
                    .font(Theme.font(13, .medium))
                    .foregroundStyle(Theme.muted.opacity(0.7))
            }
        }
        .lineLimit(1)
        .monospacedDigit()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pad-back-facts")
    }

    /// The key that the most songs of the album are in, or nil when none has a key.
    static func commonKey(_ songs: [Song]) -> MusicKey? {
        let keys = songs.compactMap { $0.key.flatMap(MusicKey.init) }
        let counts = Dictionary(grouping: keys, by: \.shortName)
        return counts.max { $0.value.count < $1.value.count }?.value.first
    }

    /// "92 BPM", or "72–130 BPM" for songs of several tempos, or nil when no song has a tempo.
    static func tempo(_ songs: [Song]) -> String? {
        let tempos = songs.compactMap(\.bpm).filter { $0 > 0 }.map { Int($0.rounded()) }
        guard let low = tempos.min(), let high = tempos.max() else { return nil }
        return low == high ? "\(low) BPM" : "\(low)–\(high) BPM"
    }
}

/// The other albums of the front album's artist under the back, or the albums of the artists of a playlist, as the
/// grid's sleeves. A tap brings the album to the riffle's front.
private struct PadArtistAlbums: View {
    let heading: String
    let count: String
    let albums: [Album]
    /// The albums share the front album's artist, so the line under each sleeve gives its song count instead.
    let oneArtist: Bool
    let state: SongsState
    let layout: SongsSleeveLayout
    let rows: Int

    static let rowSpacing: CGFloat = 12
    /// The heading and the space under it.
    static let headingHeight: CGFloat = 34

    /// The height of a sleeve with its title and the line under it.
    static func tileHeight(_ layout: SongsSleeveLayout) -> CGFloat {
        layout.sleeve + 6 + 40
    }

    static func height(rows: Int, layout: SongsSleeveLayout) -> CGFloat {
        headingHeight + CGFloat(rows) * tileHeight(layout) + CGFloat(max(0, rows - 1)) * rowSpacing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SongsHeader(heading) { Pill(text: count) }
            ScrollView(.horizontal) {
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(Self.tileHeight(layout)), spacing: Self.rowSpacing, alignment: .top), count: rows),
                          alignment: .top, spacing: SongsSleeveLayout.gutter) {
                    ForEach(albums) { album in
                        SongsSleeveTile(album: album, rowID: "pad-albums", layout: layout, state: state,
                                        subtitleText: oneArtist ? album.songs.count == 1 ? "1 song" : "\(spacedCount(album.songs.count)) songs" : nil)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .frame(height: Self.height(rows: rows, layout: layout) - Self.headingHeight)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pad-artist-albums")
    }

    /// The albums to show under the back of `album`: its artist's other albums, or for a playlist of several artists,
    /// the albums of those artists. The heading names the artist or says Artists, and the count goes in its pill.
    @MainActor static func albums(for album: Album, in library: Library) -> (heading: String, count: String, albums: [Album], oneArtist: Bool) {
        if album.severalArtists {
            var names: [String] = []
            for song in album.songs where !names.contains(song.artist) { names.append(song.artist) }
            let byName = Dictionary(library.artists.map { ($0.name, $0.albums) }, uniquingKeysWith: { first, _ in first })
            var seen: Set<String> = [album.id]
            var albums: [Album] = []
            for name in names {
                for other in byName[name] ?? [] where seen.insert(other.id).inserted { albums.append(other) }
            }
            return ("Artists", spacedCount(names.count), albums, false)
        }
        let all = library.artists.first { $0.name == album.artist }?.albums ?? []
        let count = max(all.count, 1)
        return (album.artist, count == 1 ? "1 album" : "\(spacedCount(count)) albums", all.filter { $0.id != album.id }, true)
    }
}

// MARK: Player

/// The song that plays, at the foot of the right column: its row as the songs face lists it, a waveform to seek in and
/// the dock's buttons. A tap on the row turns the page to Now Playing.
struct PadSongsPlayer: View {
    let state: SongsState
    @Environment(AppModel.self) private var model
    /// The bars of the song, read for this waveform, whose width and zoom are its own.
    @State private var wave = WaveModel()
    /// How far the skip buttons have turned, as in the dock.
    @State private var skipTurn: Double?

    static let radius: CGFloat = 22
    static let padding: CGFloat = 14
    static let waveHeight: CGFloat = 44
    static let row: CGFloat = 44
    static let orb: CGFloat = 52
    static let clocks: CGFloat = 15
    /// The waveform keeps a strip under its bars for the close-up of a zoom.
    static let waveStrip: CGFloat = 17
    static let spacing: CGFloat = 8

    static var height: CGFloat {
        2 * padding + row + spacing + waveHeight + waveStrip + 4 + clocks + 4 + orb
    }

    var body: some View {
        let player = model.player
        if let song = player.song {
            let pair = model.settings.skipButtons
            VStack(spacing: 0) {
                SongsRow(song: song, context: .single, subtitle: song.artist, state: state, testID: "pad-player")
                    .frame(height: Self.row)
                WaveformView(wave: wave, fixedHeight: Self.waveHeight)
                    .padding(.top, Self.spacing)
                Clocks(wave: wave)
                    .frame(height: Self.clocks)
                    .padding(.top, 4)
                HStack(spacing: 22) {
                    SkipButton(forward: false, pair: pair, keeps: true, turn: $skipTurn)
                    PlayPauseOrb(size: Self.orb, identifier: "pad-player-play")
                    SkipButton(forward: true, pair: pair, keeps: true, turn: $skipTurn)
                }
                .frame(height: Self.orb)
                .padding(.top, 4)
            }
            .padding(Self.padding)
            .frame(height: Self.height)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
            .task(id: song.id) { await wave.load(player: player) }
            // A swipe on the dock's buttons flips these too, since both keep the choice in Skip buttons.
            .onChange(of: pair) { _, pair in
                guard let turn = skipTurn, SkipButton.pair(at: turn) != pair else { return }
                withAnimation(SkipButton.flip) { skipTurn = turn + 180 }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("pad-player")
        }
    }
}
