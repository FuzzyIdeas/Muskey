import Foundation

/// An album of the music folders in Settings > Library, grouped the way the iPhone app groups the Mac's songs: by the
/// album artist (or the artist when there is none) and album tags, a song without an artist tag under its folder's name,
/// as its artist and its album, and a song without an album in its artist's Singles or Live (`AlbumShelves`).
struct MacAlbum: Identifiable, Hashable, Sendable {
    struct Song: Hashable, Sendable {
        let url: URL
        let title: String
        let track: Int
        let disc: Int
        let duration: Double
        /// The page that the song was downloaded from.
        var source: String? = nil
        /// The title, artist and album tags that the song's key is known by, as the iPhone's songs and Now Playing name
        /// it: the song's own tags, not the folder's name or the shelf that the album shows for them.
        var keyName: [String?]? = nil
        /// The tempo that Analyze saved in the file's tags, or that a short listen found.
        var bpm: Double? = nil
        /// The album shows this song's cover, as picked in the tag editor.
        var albumCover = false

        /// The song's own artist tag, which differs from the album's artist on a compilation or a playlist.
        var artist: String? { keyName.flatMap { $0.count > 1 ? $0[1] : nil } }
    }

    /// The artist and the album in lower case, as the iPhone's `Song.albumID` and the covers of `WebLibrary` key them.
    let id: String
    let title: String
    let artist: String
    /// In the order of the discs and their tracks, then of their file names.
    let songs: [Song]
    /// A folder of songs without tags, named after the folder.
    let untagged: Bool
    /// When the newest of its songs was added to its folder.
    let added: Date
    /// The link that the album was added from, which most of its songs keep.
    var source: String? = nil
    /// The artist's Singles or Live, which hold songs of several albums, or of none. Nil for an album of the tags or a
    /// folder.
    var shelf: AlbumShelf? = nil

    var urls: [URL] { songs.map(\.url) }

    static func id(artist: String, album: String) -> String { "\(artist.lowercased())\u{1F}\(album.lowercased())" }
}

enum MacAlbums {
    /// The albums of the songs of `index`, from the tags that `WebLibrary.albumTags` read, one for each song. A song
    /// whose tags aren't read yet counts as one without tags until they are. By artist, then by title, with the artist's
    /// Singles and Live after their albums.
    static func group(_ index: FolderIndex, tags: [WebLibrary.AlbumTags?]) -> [MacAlbum] {
        let shelfOf = Self.shelves(index, tags: tags)
        var order: [String] = []
        var byID: [String: (title: String, artist: String, untagged: Bool, added: Date, songs: [MacAlbum.Song], links: [String?],
                            shelf: AlbumShelf?)] = [:]
        for (i, song) in index.songs.enumerated() {
            let tag = i < tags.count ? tags[i] : nil
            let folder = index.folders[song.folder].name
            // The songs of an album with an album artist stay together under that artist, as on a compilation or an
            // album made from a playlist, whose songs each name their own artist.
            let artist = tag?.albumOwner ?? folder
            let shelf = shelfOf[i]
            let album = shelf?.title ?? tag?.album ?? folder
            let id = shelf.map { AlbumShelves.id(artist: artist, shelf: $0) } ?? MacAlbum.id(artist: artist, album: album)
            let keyName = [tag?.title ?? SongName.title(song.url.deletingPathExtension().lastPathComponent), tag?.artist, tag?.album]
            let entry = MacAlbum.Song(url: song.url, title: tag?.title ?? song.name, track: tag?.track ?? 0, disc: max(tag?.disc ?? 1, 1),
                                      duration: tag?.duration ?? 0, source: tag?.links?.song, keyName: keyName, bpm: tag?.bpm,
                                      albumCover: tag?.albumCover ?? false)
            if var group = byID[id] {
                group.songs.append(entry)
                group.untagged = group.untagged && tag?.artist == nil
                group.added = max(group.added, song.added)
                group.links.append(tag?.links?.album)
                byID[id] = group
            } else {
                order.append(id)
                byID[id] = (album, artist, tag?.artist == nil, song.added, [entry], [tag?.links?.album], shelf)
            }
        }
        AlbumNames.rememberArtists(byID.values.filter { !$0.untagged }.map(\.artist))
        LibraryNames.remember(tags)
        let albums = order.compactMap { id -> MacAlbum? in
            guard let group = byID[id] else { return nil }
            let shelf = group.shelf
            // A shelf lists its songs by title, as the iPhone does, since they come from several albums.
            let songs = group.songs.sorted { a, b in
                if shelf != nil { return a.title.localizedStandardCompare(b.title) == .orderedAscending }
                if a.disc != b.disc { return a.disc < b.disc }
                if a.track != b.track { return a.track < b.track }
                return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
            }
            return MacAlbum(id: id, title: group.title, artist: group.artist, songs: songs, untagged: group.untagged, added: group.added,
                            source: shelf == nil ? SourceLinks.albumSource(group.links) : nil, shelf: shelf)
        }
        return albums.sorted { a, b in
            let artists = a.artist.localizedStandardCompare(b.artist)
            if artists != .orderedSame { return artists == .orderedAscending }
            let (one, two) = (place(a.shelf), place(b.shelf))
            if one != two { return one < two }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }

    /// The albums of the tags first, then Singles, then Live.
    private static func place(_ shelf: AlbumShelf?) -> Int {
        shelf.flatMap { AlbumShelf.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
    }

    /// The shelf of each song of `index`, by the rules that the iPhone uses too. A song whose tags aren't read yet has
    /// none.
    static func shelves(_ index: FolderIndex, tags: [WebLibrary.AlbumTags?]) -> [AlbumShelf?] {
        AlbumShelves.shelves(of: index.songs.indices.map { i in
            let tag = i < tags.count ? tags[i] : nil
            return entry(tag, name: index.songs[i].name)
        })
    }

    private static func entry(_ tag: WebLibrary.AlbumTags?, name: String) -> AlbumShelves.Entry {
        AlbumShelves.Entry(title: tag?.title ?? name, artist: tag?.albumOwner ?? "", album: tag?.album, track: tag?.track ?? 0, tagged: tag?.artist != nil,
                           mark: tag?.shelf)
    }

    /// The paths of the songs of `index` that are the only song of their album in the library, among `urls`, for the
    /// tag sheet's Single, Live and Album.
    static func alone(_ urls: [URL], index: FolderIndex, tags: [WebLibrary.AlbumTags?]) -> Set<String> {
        let wanted = Set(urls.map { realPath($0.path) })
        let alone = AlbumShelves.alone(index.songs.indices.map { i in entry(i < tags.count ? tags[i] : nil, name: index.songs[i].name) })
        return Set(index.songs.indices.filter { alone[$0] && wanted.contains(index.songs[$0].url.path) }.map { index.songs[$0].url.path })
    }

    /// Reads the artists of the music folders for the names of downloaded videos, when the vinyl cabinet hasn't read
    /// them yet.
    static func rememberArtists() async {
        guard !AlbumNames.knowsArtists, !Preferences.shared.remoteFolders.isEmpty else { return }
        let index = await WebRemote.shared.folderIndex()
        let read = await WebLibrary.shared.albumTags(index)
        _ = group(index, tags: read.tags)
    }

    /// The album that holds a file of the music folders, with its songs in order. Nil for a file outside the folders.
    /// The album of a downloaded album whose songs the library had, every one: the album of the same name and artist, or
    /// else the album that has at least half of the songs.
    static func album(named name: String, artist: String, titles: [String], in albums: [MacAlbum]) -> MacAlbum? {
        func key(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespaces) }
        if let named = albums.first(where: { key($0.title) == key(name) && key($0.artist) == key(artist) }) { return named }
        let wanted = Set(titles.map(key).filter { !$0.isEmpty })
        guard !wanted.isEmpty else { return nil }
        let best = albums.map { album in (album, album.songs.count { wanted.contains(key($0.title)) }) }.max { $0.1 < $1.1 }
        return best.flatMap { $0.1 > 0 && $0.1 * 2 >= wanted.count ? $0.0 : nil }
    }

    static func album(of url: URL) async -> MacAlbum? {
        let index = await WebRemote.shared.folderIndex()
        let read = await WebLibrary.shared.albumTags(index)
        return album(of: url, index: index, tags: read.tags)
    }

    /// The album that holds a file of `index`: its album, or its artist's Singles or Live, with every song of it. The
    /// whole library is grouped, since a shelf holds songs of several albums and an album's size decides its shelf.
    static func album(of url: URL, index: FolderIndex, tags: [WebLibrary.AlbumTags?]) -> MacAlbum? {
        let path = realPath(url.path)
        guard index.songs.contains(where: { $0.url.path == path }) else { return nil }
        return group(index, tags: tags).first { album in album.songs.contains { $0.url.path == path } }
    }
}
