import Foundation

/// How the songs of a library stand under their artists and albums, the same on the iPhone and on the Apple TV.
enum AlbumGrouping {
    /// The ids of the songs that show their own cover: those of playlists, of albums of several artists, of albums whose
    /// cover was picked among several, and the songs of Singles and Live that share an album tag. The other albums
    /// share one cover, which is then read and kept once.
    static func ownCovers(_ songs: [Song], shelves: [String: AlbumShelf]) -> Set<String> {
        var own: Set<String> = []
        for (_, songs) in Dictionary(grouping: songs, by: \.albumID) where songs.count > 1 {
            guard !songs.contains(where: { $0.session != nil }) else { continue }
            let mixed = songs.contains { song in
                song.albumCover == true || song.albumPicture != nil || shelves[song.id] != nil || song.albumSourceLink.map(SourceLinks.youtubeList(of:)) == .playlist
                    || song.artist.caseInsensitiveCompare(song.albumOwner) != .orderedSame
            }
            if mixed { own.formUnion(songs.map(\.id)) }
        }
        return own
    }

    /// The songs with `Song.ownCover` set for the ones in `own` and for no other.
    static func marked(_ songs: [Song], own: Set<String>) -> [Song] {
        songs.map { song in
            var song = song
            song.ownCover = own.contains(song.id) ? true : nil
            return song
        }
    }

    /// The albums of the songs under their artists. A song in `shelves` is listed in its artist's Singles or Live, by
    /// title, which come after the artist's albums. A song without a track number takes the one that `hints` holds
    /// for it in its album.
    /// `hintKey` names a song the way that `hints` know it.
    static func artists(of songs: [Song], shelves: [String: AlbumShelf] = [:], hints: [String: [String: Int]] = [:],
                        hintKey: (Song) -> String = { $0.title }) -> [(name: String, albums: [Album])] {
        let byAlbum = Dictionary(grouping: songs) { song in
            shelves[song.id].map { AlbumShelves.id(artist: song.albumOwner, shelf: $0) } ?? song.albumID
        }
        let albums = byAlbum.map { id, songs -> Album in
            if let shelf = shelves[songs[0].id] {
                return Album(id: id, title: shelf.title, artist: songs[0].albumOwner,
                             songs: songs.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }, shelf: shelf)
            }
            let albumHints = hints[id] ?? [:]
            func track(_ song: Song) -> Int {
                guard song.trackNumber == 0, !albumHints.isEmpty else { return song.trackNumber }
                return albumHints[hintKey(song)] ?? 0
            }
            return Album(id: id, title: songs[0].album, artist: songs[0].albumOwner,
                         songs: songs.sorted { ($0.discNumber, track($0), $0.title) < ($1.discNumber, track($1), $1.title) })
        }
        return Dictionary(grouping: albums, by: \.artist)
            .map { (name: $0.key, albums: $0.value.sorted { a, b in
                // Sessions newest first, then the albums of the tags, then Singles, then Live.
                if a.session, b.session, a.sessionDate != b.sessionDate { return a.sessionDate > b.sessionDate }
                if a.session != b.session { return a.session }
                func place(_ album: Album) -> Int { album.shelf.flatMap { AlbumShelf.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0 }
                if place(a) != place(b) { return place(a) < place(b) }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }) }
            .sorted { a, b in
                // The sessions' artist comes first, as the shelf above the albums.
                let (aSessions, bSessions) = (a.albums.allSatisfy(\.session), b.albums.allSatisfy(\.session))
                if aSessions != bSessions { return aSessions }
                let (aFolder, bFolder) = (a.albums.allSatisfy(\.untagged), b.albums.allSatisfy(\.untagged))
                if aFolder != bFolder { return bFolder }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }
}
