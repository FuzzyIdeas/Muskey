import os
import SwiftUI
import UIKit

private let playlistLog = Logger(subsystem: "com.lowtechguys.Muskey", category: "Playlists")

/// Take Out of Playlist and Add to Playlist on the iPhone and iPad, and Select on an album's songs, which picks the
/// songs for both. The iPhone's own files are written here with `PlaylistSongs`, and a Mac's songs by that Mac
/// (`/api/playlist-songs`), the same way as from its own song lists.
extension SongsState {
    // MARK: Playlists

    /// The album is made from a YouTube playlist: its songs keep the playlist's link as their album's.
    func isPlaylist(_ album: Album) -> Bool { PlaylistSongs.isPlaylist(album.sourceLink) }

    /// The playlist album that lists the song, which Take Out of Playlist takes it out of.
    func playlist(of song: Song) -> Album? {
        let id = library.albumID(of: song)
        return library.playlistAlbums.first { $0.id == id }
    }

    /// The playlist albums that the songs can be added to, by title, except the album `except` and the hidden ones.
    func playlists(for songs: [Song], except: String? = nil) -> [Album] {
        Library.playlists(library.playlistAlbums.filter { $0.id != except && !library.isHidden($0) }, taking: songs, macSongs: library.macSongs)
    }

    // MARK: Select

    /// Select on a song's menu, or a two-finger drag over the songs: a tap on a song of the album picks it instead of
    /// playing it, and the bar at the bottom acts on the songs picked.
    func startSelecting(_ album: Album, with song: Song? = nil) {
        Haptics.tick()
        albumSelecting = album.id
        albumPicked = song.map { [$0.id] } ?? []
    }

    func stopSelecting() {
        guard albumSelecting != nil else { return }
        albumSelecting = nil
        albumPicked = []
    }

    func togglePicked(_ song: Song) {
        Haptics.tick()
        if let index = albumPicked.firstIndex(of: song.id) { albumPicked.remove(at: index) } else { albumPicked.append(song.id) }
    }

    /// The songs picked, in the album's order.
    var pickedSongs: [Song] {
        guard let id = albumSelecting, let album = library.album(id: id) else { return [] }
        let picked = Set(albumPicked)
        return album.songs.filter { picked.contains($0.id) }
    }

    // MARK: Take out and add

    /// Takes songs out of their playlist album. A song that the library has in another album too goes to the Trash,
    /// and the others lose the album's tags, so the library puts them in Singles, Live or the album that Noiseblend
    /// finds for them.
    func takeOut(_ songs: [Song], of playlist: Album) {
        let songs = songs.filter { !moving.contains($0.id) && !$0.isStream }
        guard !songs.isEmpty, let link = playlist.sourceLink else { return }
        Haptics.tap()
        stopSelecting()
        let name = songs.count == 1 ? songs.first?.title : nil
        moving.formUnion(songs.map(\.id))
        show(SongsToast(text: PlaylistSongs.working(songs.count, name: name, playlist: playlist.title)))
        Task {
            var outcome = Outcome()
            let local = songs.filter(\.isLocal)
            if !local.isEmpty { outcome.add(await takeOutHere(local, of: playlist)) }
            let fromMac = songs.filter { !$0.isLocal }
            if !fromMac.isEmpty { outcome.add(await onMac(fromMac, from: link, to: nil)) }
            // A later sync of the playlist leaves the songs out.
            let videos = songs.compactMap { PlaylistFeed.videoID(of: $0.sourceLink) }
            PlaylistSyncs.shared.takenOut(videos, of: link, folder: playlist.muskeyFolder)
            moving.subtract(songs.map(\.id))
            show(SongsToast(text: outcome.text(songs.count, name: name, action: .takeOut, playlist: playlist.title)))
        }
    }

    /// Adds songs to a playlist album, as copies with the playlist's tags after its last song. The songs stay where
    /// they were too.
    func add(_ songs: [Song], to playlist: Album) { place(songs, in: playlist, move: false) }

    /// Moves songs into a playlist album: adds them, then moves each original to the Trash. A song that the playlist
    /// lists already only loses its original.
    func move(_ songs: [Song], to playlist: Album) { place(songs, in: playlist, move: true) }

    private func place(_ songs: [Song], in playlist: Album, move: Bool) {
        let songs = songs.filter { !moving.contains($0.id) && !$0.isStream }
        guard !songs.isEmpty, let link = playlist.sourceLink else { return }
        Haptics.tap()
        stopSelecting()
        let name = songs.count == 1 ? songs.first?.title : nil
        moving.formUnion(songs.map(\.id))
        Task {
            var outcome = Outcome()
            if songs.allSatisfy(\.isLocal) {
                outcome.add(await addHere(songs, to: playlist, link: link, move: move))
            } else {
                outcome.add(await onMac(songs, from: nil, to: link, move: move))
            }
            moving.subtract(songs.map(\.id))
            show(SongsToast(text: outcome.text(songs.count, name: name, action: move ? .move : .add, playlist: playlist.title)))
        }
    }

    /// How many songs moved, were in the playlist already, or failed.
    private struct Outcome {
        var moved = 0
        var already = 0
        var failed = 0

        mutating func add(_ other: Outcome) {
            moved += other.moved
            already += other.already
            failed += other.failed
        }

        func text(_ count: Int, name: String?, action: PlaylistSongs.Action, playlist: String) -> String {
            if moved == 0, already > 0 { return "Already in \(PlaylistSongs.quotedSong(playlist))" }
            if moved == 0 { return PlaylistSongs.failed(max(failed, 1), action: action, playlist: playlist) }
            let done = PlaylistSongs.done(moved, name: moved == count ? name : nil, action: action, playlist: playlist)
            return failed > 0 ? "\(done), \(failed) failed" : done
        }
    }

    private static func copy(_ song: Song) -> PlaylistSongs.Copy? {
        guard case let .local(path) = song.source else { return nil }
        return PlaylistSongs.Copy(url: Library.folder.appendingPathComponent(path), title: song.title, artist: song.artist, duration: song.duration,
                                  link: song.sourceLink, albumCover: song.albumCover == true)
    }

    private func takeOutHere(_ songs: [Song], of playlist: Album) async -> Outcome {
        // Another copy of a song is looked for among the iPhone's songs that no playlist lists.
        let playlists = Set(library.playlistAlbums.map(\.id))
        let others = library.localSongs.filter { !playlists.contains(library.albumID(of: $0)) }.compactMap(Self.copy)
        var twins: [Song] = []
        var edits: [(song: Song, change: TagEdit.Change)] = []
        for song in songs {
            guard let mine = Self.copy(song) else { continue }
            let twin = await Task.detached(priority: .userInitiated) { PlaylistSongs.twin(of: mine, among: others) }.value
            if twin != nil {
                twins.append(song)
                continue
            }
            let tags = (try? await TagEdit.read(mine.url)) ?? TagBackends.shown(song)
            edits.append((song, PlaylistSongs.takeOut(found: await PlaylistSongs.foundAlbum(of: mine.url, tags: tags))))
        }
        var outcome = Outcome()
        if !twins.isEmpty {
            let trashed = await trash(twins, control: .album(playlist.id)) { [weak self] in self?.takeOut(twins, of: playlist) }
            if trashed { outcome.moved += twins.count } else { outcome.failed += twins.count }
        }
        if !edits.isEmpty {
            // A playlist left with one song keeps being an album.
            let taken = Set(songs.map(\.id))
            let left = playlist.songs.filter { !taken.contains($0.id) }
            let kept = left.count == 1 ? left.first.flatMap { $0.isLocal ? $0 : nil } : nil
            // Through the tag editor's save, so the iPhone's Undo has it and the Mac that syncs gets the new tags.
            let saved = await model.tags.save(edits + (kept.map { [($0, PlaylistSongs.keepsAlbum)] } ?? []), order: nil, album: false)
            let failed = edits.filter { saved.failed[$0.song.id] != nil }.count
            outcome.failed += failed
            outcome.moved += edits.count - failed
            await library.scanLocal()
        }
        playlistLog.info("took \(outcome.moved) songs out of a playlist, \(twins.count) of them copies")
        return outcome
    }

    private func addHere(_ songs: [Song], to playlist: Album, link: String, move: Bool) async -> Outcome {
        // A playlist that only the Mac has gets the folder that a download of it would make here.
        let folder = playlist.muskeyFolder ?? AlbumNames.folder(albumArtist: playlist.artist, album: playlist.title)
        let target = PlaylistSongs.Target(title: playlist.title, artist: playlist.artist, link: link, folder: Library.folder.appending(path: folder))
        // The playlist's songs that are only on the Mac have no file here to compare with. A song that matches one of
        // them stays where it is, also on a move.
        let onlyOnMac = playlist.songs.filter { !$0.isLocal }
        let new = songs.filter { song in !onlyOnMac.contains { Library.sameSong($0, song) } }
        let files = new.compactMap(Self.copy).map(\.url)
        let result = await PlaylistSongs.add(files, to: target, has: playlist.songs.compactMap(Self.copy),
                                             after: onlyOnMac.map(\.trackNumber).max() ?? 0)
        let there = songs.count - new.count
        var outcome = Outcome(moved: result.written.count, already: result.already + there, failed: result.failed + new.count - files.count)
        if move {
            // The originals of the songs that the playlist lists now, by their files.
            let placed = Set(result.placed.map { TagEdit.resolved($0.from).path })
            let originals = songs.filter { Self.copy($0).map { placed.contains(TagEdit.resolved($0.url).path) } ?? false }
            outcome = Outcome(already: result.own + there, failed: outcome.failed + result.placed.count - originals.count)
            if !originals.isEmpty {
                // The playlists that the songs leave, read before the songs go.
                let sources = Dictionary(grouping: originals) { library.albumID(of: $0) }
                    .compactMap { id, gone in library.playlistAlbums.first { $0.id == id && $0.id != playlist.id }.map { (album: $0, gone: gone) } }
                let trashed = await trash(originals, control: .album(playlist.id)) { [weak self] in self?.move(originals, to: playlist) }
                if trashed {
                    outcome.moved = originals.count
                    await DownloadSender.shared.trashed(originals)
                    await leave(sources)
                } else {
                    outcome.failed += originals.count
                }
            }
        }
        if !result.written.isEmpty || outcome.moved > 0 {
            await library.scanLocal()
            // The folder sync carries the new songs to the Mac.
            if !result.written.isEmpty, model.mac?.current != nil { try? await model.mac?.sync() }
        }
        playlistLog.info("\(move ? "moved" : "added", privacy: .public) \(outcome.moved) songs to a playlist, \(outcome.already) were there")
        return outcome
    }

    /// The playlists that moved songs left: a later sync leaves their songs out, and one left with a single song keeps
    /// being an album.
    private func leave(_ sources: [(album: Album, gone: [Song])]) async {
        for (album, gone) in sources {
            guard let link = album.sourceLink else { continue }
            PlaylistSyncs.shared.takenOut(gone.compactMap { PlaylistFeed.videoID(of: $0.sourceLink) }, of: link, folder: album.muskeyFolder)
            let ids = Set(gone.map(\.id))
            let left = album.songs.filter { !ids.contains($0.id) }
            if left.count == 1, let kept = left.first, kept.isLocal {
                _ = await model.tags.save([(kept, PlaylistSongs.keepsAlbum)], order: nil, album: false)
            }
        }
    }

    /// The Mac's answer of `/api/playlist-songs`.
    private struct MacAnswer: Decodable {
        var moved: Int
        var already: Int
        var failed: Int
    }

    /// Songs of a Mac, which that Mac takes out of their playlist (with no `to`), or adds or moves to the playlist `to`.
    private func onMac(_ songs: [Song], from: String?, to: String?, move: Bool = false) async -> Outcome {
        guard let link = model.mac as? MacLink, let macID = songs.first?.macID, let mac = link.mac(id: macID) else { return Outcome(failed: songs.count) }
        var ids: [String] = []
        for song in songs {
            if let entry = await link.entry(of: song) { ids.append(entry.id) }
        }
        guard !ids.isEmpty else { return Outcome(failed: songs.count) }
        var body: [String: Any] = ["songs": ids]
        if let from { body["from"] = from }
        if let to { body["to"] = to }
        if move { body["move"] = true }
        do {
            let answer: MacAnswer = try await link.post("/api/playlist-songs", body, mac: mac, asks: true)
            await loadMacSongs()
            return Outcome(moved: answer.moved, already: answer.already, failed: answer.failed + songs.count - ids.count)
        } catch {
            playlistLog.error("the Mac didn't take songs of a playlist: \(error.localizedDescription, privacy: .public)")
            return Outcome(failed: songs.count)
        }
    }
}

// MARK: Menu

/// The menu of a song row's long press: Edit Song, Open in library, Select in an album, Take Out of Playlist, Add to Playlist, Move to
/// Playlist and Add to preset.
struct SongsSongMenu: View {
    let song: Song
    let context: PlaybackContext
    let state: SongsState

    var body: some View {
        Button { state.editTags(song) } label: { Label("Edit Song", systemImage: "pencil") }
        OpenInLibraryMenu {
            var shown: String?
            if case let .album(id) = context { shown = id }
            return state.model.libraryPlaces(of: song, in: shown)
        }
        if case let .album(id) = context, let album = state.library.album(id: id) {
            Button { state.startSelecting(album, with: song) } label: { Label("Select", systemImage: "checkmark.circle") }
        }
        if let playlist = state.playlist(of: song) {
            Button { state.takeOut([song], of: playlist) } label: { Label("Take Out of Playlist", systemImage: PlaylistSongs.Action.takeOut.icon) }
        }
        let targets = state.playlists(for: [song], except: state.library.albumID(of: song))
        if !targets.isEmpty {
            Menu {
                ForEach(targets) { target in
                    Button(target.title) { state.add([song], to: target) }
                }
            } label: {
                Label("Add to Playlist", systemImage: PlaylistSongs.Action.add.icon)
            }
            Menu {
                ForEach(targets) { target in
                    Button(target.title) { state.move([song], to: target) }
                }
            } label: {
                Label("Move to Playlist", systemImage: PlaylistSongs.Action.move.icon)
            }
        }
        if !song.isStream { SongsPresetMenu(song: song, state: state) }
    }
}

// MARK: Select bar

/// The bar at the bottom while Select is on for an album's songs: how many are picked, Add to Playlist, Move to
/// Playlist, Take Out of Playlist in a playlist album, and Done.
struct SongsSelectBar: View {
    let state: SongsState

    var body: some View {
        if let id = state.albumSelecting, let album = state.library.album(id: id) {
            bar(album)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func bar(_ album: Album) -> some View {
        let songs = state.pickedSongs
        let targets = state.playlists(for: songs.isEmpty ? album.songs : songs, except: album.id)
        let actions = (state.isPlaylist(album) ? [PlaylistSongs.Action.takeOut] : []) + (targets.isEmpty ? [] : [.add, .move])
        let first = actions.first
        let rest = Array(actions.dropFirst())
        // No row is left half empty. When everything fits in one row, the bar is only as wide as its buttons and sits
        // in the middle. Otherwise the first action widens between the count and Done, and the others share the
        // second row's whole width.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                count(songs.count).padding(.trailing, 6)
                ForEach(actions, id: \.self) { action($0, songs: songs, album: album, targets: targets, fill: false) }
                done
            }
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    count(songs.count)
                    if let first { action(first, songs: songs, album: album, targets: targets, fill: true) }
                    done
                }
                if !rest.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(rest, id: \.self) { action($0, songs: songs, album: album, targets: targets, fill: true) }
                    }
                }
            }
            // Only when the count and the first action don't fit beside Done, such as with the largest text.
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    count(songs.count)
                    Spacer(minLength: 4)
                    done
                }
                ForEach(actions, id: \.self) { action($0, songs: songs, album: album, targets: targets, fill: true) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .faceGlass(.regular, in: .rect(cornerRadius: 22))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("select-bar")
    }

    private func count(_ picked: Int) -> some View {
        Text("\(spacedCount(picked)) \(picked == 1 ? "song" : "songs")")
            .font(Theme.font(15, .semibold))
            .foregroundStyle(Theme.ink)
            .lineLimit(1)
            .fixedSize()
            .accessibilityIdentifier("select-count")
    }

    /// Take Out of Playlist as a button, Add to Playlist and Move to Playlist as menus of the playlists. With `fill`,
    /// the capsule widens to its share of the row.
    @ViewBuilder private func action(_ action: PlaylistSongs.Action, songs: [Song], album: Album, targets: [Album], fill: Bool) -> some View {
        switch action {
        case .takeOut:
            SongsCapsuleButton(title: "Take Out of Playlist", systemImage: action.icon, fill: fill) { state.takeOut(songs, of: album) }
                .disabled(songs.isEmpty)
                .accessibilityIdentifier("select-take-out")
        case .add:
            playlistMenu("Add to Playlist", icon: action.icon, songs, targets: targets, fill: fill) { state.add(songs, to: $0) }
                .accessibilityIdentifier("select-add")
        case .move:
            playlistMenu("Move to Playlist", icon: action.icon, songs, targets: targets, fill: fill) { state.move(songs, to: $0) }
                .accessibilityIdentifier("select-move")
        }
    }

    /// A menu of the playlists, with a label drawn like `SongsCapsuleButton`.
    private func playlistMenu(_ title: String, icon: String, _ songs: [Song], targets: [Album], fill: Bool,
                              action: @escaping (Album) -> Void) -> some View {
        Menu {
            ForEach(targets) { target in
                Button(target.title) { action(target) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 12, weight: .bold))
                Text(title).themeFont(14, .bold)
            }
            .fixedSize()
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 12)
            .frame(maxWidth: fill ? .infinity : nil)
            .frame(height: 30)
            .background(Theme.fill, in: .capsule)
            .contentShape(.capsule)
        }
        .fixedSize(horizontal: !fill, vertical: true)
        .disabled(songs.isEmpty)
        .opacity(songs.isEmpty ? 0.45 : 1)
    }

    private var done: some View {
        SongsCapsuleButton(title: "Done") {
            Haptics.tick()
            withAnimation(.snappy(duration: 0.25)) { state.stopSelecting() }
        }
        .accessibilityIdentifier("select-done")
    }
}

// MARK: Two-finger drag

/// Where each song row of an album's list sits on screen, which the two-finger drag finds the song under the fingers
/// with. Kept outside the observed state, since the rows write it on every frame of a scroll.
@MainActor final class SongsRowFrames {
    var frames: [String: (frame: CGRect, album: String)] = [:]

    /// The song under `point`, of the album `album` when one is given.
    func song(at point: CGPoint, album: String?) -> (id: String, album: String)? {
        frames.first { entry in
            (album == nil || entry.value.album == album) && entry.value.frame.minY <= point.y && point.y < entry.value.frame.maxY
                && entry.value.frame.insetBy(dx: -40, dy: 0).minX <= point.x && point.x <= entry.value.frame.maxX + 40
        }.map { ($0.key, $0.value.album) }
    }
}

extension View {
    /// The row reports where it is to the two-finger drag of its list.
    func songsPickFrame(_ song: Song, album: Album, state: SongsState) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { state.rowFrames.frames[song.id] = ($0, album.id) }
            .onDisappear { state.rowFrames.frames[song.id] = nil }
    }

    /// A drag with two fingers over an album's songs starts Select and picks the songs that it passes, as in Mail and
    /// Files. A drag that starts on a picked song unpicks the songs instead.
    func songsTwoFingerPick(state: SongsState) -> some View {
        gesture(SongsTwoFingerPick(state: state))
    }
}

/// The two-finger drag of `songsTwoFingerPick`. The list stops scrolling with two fingers, so that the drag gets them.
struct SongsTwoFingerPick: UIGestureRecognizerRepresentable {
    let state: SongsState

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let frames: SongsRowFrames
        /// Gives the fingers' place in the same space as the rows' frames, which inside a sheet isn't the window's.
        let converter: CoordinateSpaceConverter
        /// The album and the song that the drag started on, the songs picked before it, and whether it unpicks.
        var album: String?
        var anchor: Int?
        var before: [String] = []
        var unpicks = false

        init(frames: SongsRowFrames, converter: CoordinateSpaceConverter) {
            self.frames = frames
            self.converter = converter
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // The list would take a drag with two fingers as a scroll.
            var view = touch.view
            while let current = view {
                if let scroll = current as? UIScrollView {
                    if scroll.panGestureRecognizer.maximumNumberOfTouches != 1 { scroll.panGestureRecognizer.maximumNumberOfTouches = 1 }
                    break
                }
                view = current.superview
            }
            return true
        }

        /// Only a drag that starts over the songs of an album picks songs.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            frames.song(at: converter.location(in: .global), album: nil) != nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            false
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(frames: state.rowFrames, converter: converter) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let point = context.converter.location(in: .global)
        let coordinator = context.coordinator
        switch recognizer.state {
        case .began:
            guard let found = state.rowFrames.song(at: point, album: nil), let album = state.library.album(id: found.album),
                  let index = album.songs.firstIndex(where: { $0.id == found.id })
            else {
                coordinator.album = nil
                return
            }
            if state.albumSelecting != album.id { state.startSelecting(album) }
            coordinator.album = album.id
            coordinator.anchor = index
            coordinator.before = state.albumPicked
            coordinator.unpicks = state.albumPicked.contains(found.id)
            pick(through: index, album: album, coordinator: coordinator)
        case .changed:
            guard let id = coordinator.album, let album = state.library.album(id: id),
                  let found = state.rowFrames.song(at: point, album: id), let index = album.songs.firstIndex(where: { $0.id == found.id })
            else { return }
            pick(through: index, album: album, coordinator: coordinator)
        default:
            coordinator.album = nil
        }
    }

    /// The songs from the one that the drag started on to `index`, added to the songs picked before the drag, or taken
    /// from them.
    private func pick(through index: Int, album: Album, coordinator: Coordinator) {
        guard let anchor = coordinator.anchor else { return }
        let range = album.songs[min(anchor, index) ... max(anchor, index)].map(\.id)
        let picked: [String] = if coordinator.unpicks {
            coordinator.before.filter { !range.contains($0) }
        } else {
            coordinator.before + range.filter { !coordinator.before.contains($0) }
        }
        guard picked != state.albumPicked else { return }
        Haptics.tick()
        state.albumPicked = picked
    }
}
