import SwiftUI

/// Turns the whole disc, the record with the ring around it, over around its horizontal middle to show the songs that
/// the song plays among on its back. A slide up on the record turns it over. A slide down on the list's heading, a
/// pull down past the top of the list, a swipe left or right on it, or a tap on a song turns it back.
struct DiscTracks: ViewModifier {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let size: CGFloat

    func body(content: Content) -> some View {
        let progress = Self.frozenProgress ?? (model.discFace == .tracks ? 1.0 : 0.0)
        content.modifier(DiscFlip(progress: progress, back: TrackListDisc(ui: ui, size: size)))
    }

    /// A turn held at one point for screenshots: `--flip=0.4` (mock launches only).
    static let frozenProgress: Double? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--mock") else { return nil }
        return arguments.first { $0.hasPrefix("--flip=") }.flatMap { Double($0.dropFirst(7)) }
    }()
}

/// The turn itself, drawn frame by frame: the bottom edge comes up towards the eye, as the finger pushed it, and a
/// turn back brings the top edge down again, as the pull down past the top of the list does. The recording screen's
/// field turns over to its recordings the same way.
struct DiscFlip<Back: View>: ViewModifier, Animatable {
    var progress: Double
    let back: Back

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let angle = progress * 180
        let front = angle <= 90
        ZStack {
            content
                .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), perspective: 0.35)
                .opacity(front ? 1 : 0)
                .allowsHitTesting(front)
                .accessibilityHidden(!front)
            // The list is only built while the disc turns or shows it.
            if progress > 0.001 {
                back
                    .rotation3DEffect(.degrees(angle - 180), axis: (x: 1, y: 0, z: 0), perspective: 0.35)
                    .opacity(front ? 0 : 1)
                    .allowsHitTesting(!front)
                    .accessibilityHidden(front)
            }
        }
        // Drawn from `progress` alone, so the scroll view inside the list doesn't animate on its own (RootView).
        .transaction { $0.animation = nil }
    }
}

/// The songs of the album, the artist, the queue, Recents or the folder that the song was started from, on the back
/// of the disc: a square sleeve with rounded corners over the blurred cover, listed like the back of a record with
/// the number, the title, the key and the length of each song. The song that plays is in honey and scrolls to the
/// middle.
struct TrackListDisc: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let size: CGFloat
    /// The list fills the songs card beside the disc of a wide window held sideways (`PadCentreFace`), without the
    /// sleeve around it, and never turns the disc back.
    var panel = false

    /// The margin on every side of the sleeve, so the list sits in the square with the same space all around.
    private var inset: CGFloat { panel ? 12 : (size * 0.075).rounded() }
    /// The rows' highlight reaches this far past the text on each side.
    private static let rowPad: CGFloat = 8

    var body: some View {
        let player = model.player
        let list = TrackList(player: player, library: model.library)
        let current = player.song?.id
        let shape = RoundedRectangle(cornerRadius: size * 0.09, style: .continuous)
        let digits = String(list.songs.count).count
        let lengths = Self.lengthTemplate(list.songs)
        let tint = ui.cover?.listTint()
        // The rows sit in a well tinted with the cover's colour, a little wider than the highlight of a row.
        let wellMargin = max(4, inset - Self.rowPad - 6)
        let well = RoundedRectangle(cornerRadius: max(8, size * 0.09 - wellMargin), style: .continuous)
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                header(list)
                    .padding(.horizontal, inset)
                    .padding(.top, inset)
                    .padding(.bottom, 10)
            }
            // The heading doesn't scroll, so a slide down that starts on it turns the disc back to the record without
            // the list having to reach its top first.
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onEnded { value in
                        let dx = value.translation.width, dy = value.translation.height
                        guard !panel, dy > abs(dx) * 1.3, dy > 40 || value.predictedEndTranslation.height > 120 else { return }
                        ui.showTracks(false, of: model)
                    }
            )
            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(Array(list.songs.enumerated()), id: \.element.id) { index, song in
                            row(song, number: index + 1, digits: digits, lengths: lengths, current: song.id == current,
                                artist: list.showsArtist, tint: tint) {
                                choose(song, in: list)
                            }
                            .id(song.id)
                        }
                    }
                    .padding(.horizontal, inset - Self.rowPad - wellMargin)
                    .padding(.vertical, 8)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.always, axes: .vertical)
                // The pull that turns the disc back ends the scroll at once: a finger that kept scrolling the list
                // while it turns edge-on gives UIKit a NaN offset, and the app crashed.
                .scrollDisabled(!panel && model.discFace != .tracks)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, top in
                    // A pull down past the top of the list turns the disc back, the opposite way of the slide up that
                    // turned it over.
                    if !panel, top < -56 { ui.showTracks(false, of: model) }
                }
                .onAppear {
                    if let current { reader.scrollTo(current, anchor: .center) }
                }
                .onChange(of: current) {
                    guard let current else { return }
                    withAnimation(.smooth(duration: 0.4)) { reader.scrollTo(current, anchor: .center) }
                }
                // A shuffle puts the song that plays first, so the list shows it at the top with the new order under it.
                .onChange(of: list.songs.map(\.id)) {
                    guard let current else { return }
                    withAnimation(.smooth(duration: 0.4)) { reader.scrollTo(current, anchor: .center) }
                }
            }
            .mask {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.05),
                    .init(color: .black, location: 0.88),
                    .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
            }
            .background {
                well.fill((tint ?? Theme.ink).opacity(tint == nil ? 0.04 : 0.08))
                    .overlay { well.strokeBorder((tint ?? Theme.ink).opacity(tint == nil ? 0.1 : 0.2), lineWidth: 0.5) }
            }
            .padding([.horizontal, .bottom], wellMargin)
        }
        .frame(width: panel ? nil : size, height: panel ? nil : size)
        .background { if !panel { CoverBackdrop(cover: ui.cover, glow: ui.glow, size: size) } }
        .clipShape(panel ? AnyShape(Rectangle()) : AnyShape(shape))
        .overlay { if !panel { shape.strokeBorder(Theme.cardLine, lineWidth: 1) } }
        .compositingGroup()
        .shadow(color: .black.opacity(panel ? 0 : 0.22), radius: 18, y: 8)
        .contentShape(shape)
        .simultaneousGesture(
            DragGesture(minimumDistance: 24, coordinateSpace: .global)
                .onEnded { value in
                    // A swipe from a side of the screen turns the page back to the albums instead.
                    guard !panel, !EdgeSwipe.inBand(value.startLocation.x) else { return }
                    let dx = value.translation.width, dy = value.translation.height
                    guard abs(dx) > abs(dy) * 1.3, abs(dx) > 50 || abs(value.predictedEndTranslation.width) > 120 else { return }
                    ui.showTracks(false, of: model)
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tracks")
        .accessibilityIdentifier(panel ? "centreTracks" : "tracks")
        .accessibilityAction(named: "Record") { ui.showTracks(false, of: model) }
        // A list that empties while it shows (the Queue cleared, an album removed) turns the disc back to the record.
        .onChange(of: list.songs.isEmpty, initial: true) { _, empty in
            if empty, model.discFace == .tracks { ui.showTracks(false, of: model) }
        }
    }

    /// The list on the back of the disc has songs to show.
    static func hasSongs(in model: AppModel) -> Bool {
        !TrackList(player: model.player, library: model.library).songs.isEmpty
    }

    /// Room for the widest number in the list, so every title starts at the same place.
    /// The longest length of the list with zeros for digits, which the column of lengths is as wide as, so the keys
    /// beside it start on the same line in every row.
    private static func lengthTemplate(_ songs: [Song]) -> String {
        String(timeText(songs.map(\.duration).max() ?? 0).map { $0.isNumber ? "0" : $0 })
    }

    /// The name of the list across the whole width, with the album's artist under it, and on the artist's line the
    /// length of the whole list on the right, over the column of lengths. The name and the artist don't scroll: a long
    /// name wraps to a second line and a long artist is cut, so the only text that moves on the disc is the title of
    /// the song that plays.
    private func header(_ list: TrackList) -> some View {
        let total = list.songs.reduce(0) { $0 + max(0, $1.duration) }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 8) {
                Text(list.name)
                    .font(Theme.font(17, .heavy))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("tracksName")
                shuffleControls
                    // Centred on the first line of the name.
                    .padding(.top, -2)
            }
            // On a small disc the length of the list gets shorter and then gives way first, so the artist keeps its
            // whole name beside the buttons, and only an artist too long for what is left gets cut. A long list reads in
            // hours and days (`11 hours 9 minutes`, then `11h 9m`), never as thousands of minutes.
            ViewThatFits(in: .horizontal) {
                artistLine(list, total: total > 0 ? ListLength.text(total) : nil, cutsArtist: false)
                artistLine(list, total: total >= 3600 ? ListLength.short(total) : nil, cutsArtist: false)
                artistLine(list, total: nil, cutsArtist: false)
                artistLine(list, total: nil, cutsArtist: true)
            }
        }
    }

    /// Shuffle beside the name of a list that has songs to shuffle, and Save order beside it while an album plays in a
    /// shuffled order of its own.
    @ViewBuilder private var shuffleControls: some View {
        let player = model.player
        if player.canShuffle {
            HStack(spacing: 8) {
                if player.canSaveOrder {
                    SaveOrderButton(state: player.orderSave) { Task { await player.saveOrder() } }
                }
                ShuffleButton(shuffled: player.isShuffled, shuffle: { player.shuffleFromButton() }, playInOrder: { player.playInOrder() })
            }
        }
    }

    /// The artist on the left, and Open in, Analyze and the length of the list on the right.
    private func artistLine(_ list: TrackList, total: String?, cutsArtist: Bool) -> some View {
        HStack(alignment: .lastTextBaseline, spacing: 10) {
            if let artist = list.artist {
                Text(artist)
                    .font(Theme.font(13, .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.85))
                    .lineLimit(1)
                    .fixedSize(horizontal: !cutsArtist, vertical: false)
            }
            Spacer(minLength: 0)
            // Level with the text of Analyze and the length beside it.
            OpenInButton(subjects: list.subjects)
                .alignmentGuide(.lastTextBaseline) { $0[VerticalAlignment.center] + 4 }
            SongsAnalyzeButton(songs: list.songs)
            if let total {
                Text(total)
                    .font(Theme.font(12, .bold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .fixedSize()
                    .accessibilityLabel("Total length \(total)")
                    .accessibilityIdentifier("tracksLength")
            }
        }
    }

    private static func line(_ size: CGFloat, _ weight: UIFont.Weight) -> CGFloat {
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        return (font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? font).lineHeight
    }

    static let titleLine = line(15, .semibold)
    static let subtitleLine = line(12, .medium)
    /// The height of a title of 15 points over a line of 12 points, 1 point apart.
    static let tileSize = (titleLine + 1 + subtitleLine).rounded()

    private func row(_ song: Song, number: Int, digits: Int, lengths: String, current: Bool, artist: Bool, tint: Color?,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                // A tile as tall as the title and the line under it, with the number in its middle, or the bars of the
                // song that plays.
                Group {
                    if current {
                        SongsPlayingBars(playing: model.player.isPlaying)
                    } else {
                        Text(verbatim: SongsRow.paddedNumber(number, digits: digits))
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .kerning(0.25)
                            .minimumScaleFactor(0.7)
                            .lineLimit(1)
                            // In the cover's tint, or as faint as the veil over the cover allows.
                            .foregroundStyle(tint ?? Theme.muted.opacity(CoverVeil.mutedOpacity))
                    }
                }
                .frame(width: Self.tileSize, height: Self.tileSize)
                .background(current ? Color(Theme.honey).opacity(0.22) : tint?.opacity(0.14) ?? Theme.fill,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    // One size for every row, so a title never wraps differently when it becomes the one that plays.
                    Marquee(active: current) {
                        Text(song.title)
                            .font(Theme.font(15, current ? .heavy : .semibold))
                            .foregroundStyle(current ? Theme.honeyText : Theme.ink.opacity(0.86))
                    }
                    // The artist under the title in a list of several artists, and the length and tempo in an album of
                    // one artist.
                    let second = artist ? song.artist : SongsAlbumSongs.lengthLine(song)
                    if !second.isEmpty {
                        Marquee(active: current) {
                            Text(second)
                                .font(Theme.font(12, .medium))
                                .foregroundStyle(Theme.muted.opacity(CoverVeil.mutedOpacity))
                        }
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if artist {
                    // The key on the title's line and the length under it. The column is as wide as the longest
                    // length, and it keeps its place in a row without a key, so the keys and lengths of every row line up.
                    VStack(alignment: .leading, spacing: 1) {
                        key(of: song, current: current)
                            .frame(height: Self.titleLine)
                        ZStack(alignment: .leading) {
                            Text(verbatim: lengths).hidden()
                            Text(song.duration > 0 ? timeText(song.duration) : "")
                                .foregroundStyle(Theme.muted.opacity(CoverVeil.mutedOpacity))
                        }
                        .font(Theme.font(12, .semibold))
                        .monospacedDigit()
                        .frame(height: Self.subtitleLine)
                    }
                    .fixedSize()
                    .frame(height: Self.tileSize, alignment: .top)
                } else if song.key != nil || model.keys.working.contains(song.id) || model.keys.waiting.contains(song.id) {
                    // The column of keys takes no width in a row without a key, so the title gets the rest of the row
                    // and scrolls only when it really doesn't fit.
                    key(of: song, current: current)
                        .frame(height: Self.titleLine)
                        .frame(height: Self.tileSize, alignment: .top)
                }
            }
            .padding(.horizontal, Self.rowPad)
            .padding(.vertical, 6)
            .background(current ? Color(Theme.honey).opacity(0.1) : .clear, in: .rect(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { OpenInMenu(subjects: OpenIn.song(song)) }
        .accessibilityAddTraits(current ? [.isSelected] : [])
        .accessibilityIdentifier("track-\(song.title)")
    }

    /// The key that the song plays in, as the song rows show it: with the shift that plays for the current song, and
    /// the saved shift for the others, in honey when shifted. While Analyze reads it, a spinner or a dot holds its place,
    /// and it fades in.
    private func key(of song: Song, current: Bool) -> some View {
        SongsKeyPress.column(size: Self.keySize) {
            if let key = song.key.flatMap(MusicKey.init) {
                let shift = current ? model.player.semitones : (model.player.memory[song]?.semitones ?? 0)
                SongsKeyPress(key: key, shift: shift, size: Self.keySize, pressed: false)
                    .transition(.opacity)
            } else if song.key == nil, model.keys.working.contains(song.id) || model.keys.waiting.contains(song.id) {
                SongsKeyWaiting(id: song.id)
            }
        }
        .animation(.easeOut(duration: 0.35), value: song.key)
    }

    /// The size of a key beside a title of 15 points, in the same proportion as in an album's list.
    static let keySize: CGFloat = 14

    /// Plays the song from the same list and turns the disc back to the record.
    private func choose(_ song: Song, in list: TrackList) {
        let player = model.player
        if song.id != player.song?.id {
            Task { await player.play(song, context: list.context) }
        }
        ui.showTracks(false, of: model)
    }
}

/// What the back of the disc lists: the list that the song was started from, or the song's album when it was played
/// on its own or from a search.
private struct TrackList {
    var name: String
    var songs: [Song]
    var context: PlaybackContext
    /// The album's artist, under the name of an album.
    var artist: String?
    /// The rows carry the artist too, where the songs come from different artists.
    var showsArtist: Bool
    /// The album or the artist that the list names, for Open in. Nothing for the queue, Recents and folders.
    var subjects: [LinkSubject] = []

    @MainActor
    init(player: Player, library: Library) {
        context = player.context
        songs = player.contextSongs
        showsArtist = false
        switch player.context {
        case let .album(id):
            let album = library.album(id: id)
            name = album?.title ?? player.song?.album ?? ""
            artist = album?.artist ?? player.song?.albumOwner
            showsArtist = album?.severalArtists == true
            subjects = album.map { OpenIn.album($0) } ?? []
        case let .artist(artist):
            name = artist
            subjects = OpenIn.artist(artist)
        case .queue:
            name = "Queue"
            showsArtist = true
        case .recents:
            name = "Recents"
            showsArtist = true
        case let .folder(id):
            let path = id.split(separator: ":").last.map(String.init) ?? ""
            name = (path as NSString).lastPathComponent
            showsArtist = true
        case .search, .single:
            if let song = player.song, let album = library.album(of: song) {
                name = album.title
                artist = album.artist
                songs = album.songs
                showsArtist = album.severalArtists
                context = .album(id: album.id)
                subjects = OpenIn.album(album)
            } else {
                name = player.song?.album ?? ""
            }
        }
    }
}
