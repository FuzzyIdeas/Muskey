import SwiftUI

/// Open in library: the album of a song with the song in sight, an album, a playlist or an artist, from the menus of the
/// player and of the songs face.
extension AppModel {
    /// Where a song is in the library: its album, the playlists that have it too, and its artist. `album` is the one whose
    /// songs show already, which gets no row. With `song`, the album's row stands for the song. A hidden song and a hidden
    /// playlist are nowhere in the library to open.
    func libraryPlaces(of song: Song, in album: String? = nil) -> [LibraryPlace] {
        guard !song.isStream, !library.hides(song), let own = library.album(of: song) else { return [] }
        var places: [LibraryPlace] = []
        if own.id != album { places.append(place(own, song: song)) }
        places += library.playlistAlbums.filter { $0.id != own.id && $0.id != album && !library.isHidden($0) }.compactMap { playlist in
            playlist.songs.first { Library.sameSong($0, song) }.map { place(playlist, song: $0) }
        }
        return places + artistPlace(own, unless: album == own.id)
    }

    /// The rows of an Open in menu: the song itself comes first, and its album next.
    func openInPlaces(of song: Song) -> [LibraryPlace] {
        guard !song.isStream, !library.hides(song), let own = library.album(of: song) else { return [] }
        return [LibraryPlace(kind: .song, title: song.title) { [weak self] in self?.openInLibrary(own, song: song) }]
            + libraryPlaces(of: song).map { place in
                // The album's row shows the album from its start.
                place.kind == .album ? self.place(own) : place
            }
    }

    /// `here` for the menus of an album that shows in the library already.
    func libraryPlaces(of album: Album, here: Bool = false) -> [LibraryPlace] {
        (here || library.isHidden(album) ? [] : [place(album)]) + artistPlace(album, unless: here)
    }

    func libraryPlaces(ofArtist name: String) -> [LibraryPlace] {
        guard let first = library.artists.first(where: { $0.name == name })?.albums.first else { return [] }
        return [LibraryPlace(kind: .artist, title: name) { [weak self] in self?.openInLibrary(first) }]
    }

    private func place(_ album: Album, song: Song? = nil) -> LibraryPlace {
        LibraryPlace(kind: PlaylistSongs.isPlaylist(album.sourceLink) ? .playlist : .album, title: album.title) { [weak self] in self?.openInLibrary(album, song: song) }
    }

    /// The artist of an album, by the first of the albums. An artist whose only album shows already leads nowhere.
    private func artistPlace(_ album: Album, unless here: Bool) -> [LibraryPlace] {
        guard !album.untagged, !album.session, !PlaylistSongs.isPlaylist(album.sourceLink) else { return [] }
        if here, SongsArtistAlbums.others(of: album, in: library).isEmpty { return [] }
        return libraryPlaces(ofArtist: album.artist)
    }

    /// Turns to the songs face and brings the album into view there, with the song in sight in its list.
    func openInLibrary(_ album: Album, song: Song? = nil) {
        Haptics.tap()
        let state = SongsState.shared(model: self)
        guard face != .songs else { return state.reveal(album, song: song) }
        face = .songs
        Task { @MainActor in
            // The page has turned by then.
            try? await Task.sleep(for: .milliseconds(450))
            guard self.face == .songs else { return }
            state.reveal(album, song: song)
        }
    }
}

extension Song {
    /// The row of a song in the list of its album. Recents, the Queue and the albums share a list, where a song can have a
    /// row in each.
    var albumRowID: String { "album-song." + id }
}

extension View {
    /// Scrolls a list of an album's songs to the one that Open in library asks for.
    func songsRevealed(in album: Album, state: SongsState) -> some View {
        ScrollViewReader { proxy in
            onChange(of: state.revealSongID, initial: true) { _, id in
                guard let id, let song = album.songs.first(where: { $0.id == id }) else { return }
                Task { @MainActor in
                    // The list is laid out, and a sheet has come up.
                    try? await Task.sleep(for: .milliseconds(350))
                    withAnimation(.snappy(duration: 0.35)) { proxy.scrollTo(song.albumRowID, anchor: .center) }
                }
            }
        }
    }
}
