import Foundation

/// An album of the music folders in Settings > Library, grouped the way the iPhone app groups the Mac's songs: by the
/// artist and album tags, and a song without an artist tag under its folder's name, as its artist and its album.
struct MacAlbum: Identifiable, Hashable, Sendable {
    struct Song: Hashable, Sendable {
        let url: URL
        let title: String
        let track: Int
        let disc: Int
        let duration: Double
        /// The page that the song was downloaded from.
        var source: String? = nil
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

    var urls: [URL] { songs.map(\.url) }

    static func id(artist: String, album: String) -> String { "\(artist.lowercased())\u{1F}\(album.lowercased())" }
}

enum MacAlbums {
    /// The albums of the songs of `index`, from the tags that `WebLibrary.albumTags` read, one for each song. A song
    /// whose tags aren't read yet counts as one without tags until they are. By artist, then by title.
    static func group(_ index: FolderIndex, tags: [WebLibrary.AlbumTags?]) -> [MacAlbum] {
        var order: [String] = []
        var byID: [String: (title: String, artist: String, untagged: Bool, added: Date, songs: [MacAlbum.Song], links: [String?])] = [:]
        for (i, song) in index.songs.enumerated() {
            let tag = i < tags.count ? tags[i] : nil
            let folder = index.folders[song.folder].name
            let artist = tag?.artist ?? folder
            let album = tag?.album ?? folder
            let id = MacAlbum.id(artist: artist, album: album)
            let entry = MacAlbum.Song(url: song.url, title: tag?.title ?? song.name, track: tag?.track ?? 0, disc: max(tag?.disc ?? 1, 1),
                                      duration: tag?.duration ?? 0, source: tag?.links?.song)
            if var group = byID[id] {
                group.songs.append(entry)
                group.untagged = group.untagged && tag?.artist == nil
                group.added = max(group.added, song.added)
                group.links.append(tag?.links?.album)
                byID[id] = group
            } else {
                order.append(id)
                byID[id] = (album, artist, tag?.artist == nil, song.added, [entry], [tag?.links?.album])
            }
        }
        AlbumNames.rememberArtists(byID.values.filter { !$0.untagged }.map(\.artist))
        LibraryNames.remember(tags)
        let albums = order.compactMap { id -> MacAlbum? in
            guard let group = byID[id] else { return nil }
            let songs = group.songs.sorted { a, b in
                if a.disc != b.disc { return a.disc < b.disc }
                if a.track != b.track { return a.track < b.track }
                return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
            }
            return MacAlbum(id: id, title: group.title, artist: group.artist, songs: songs, untagged: group.untagged, added: group.added,
                            source: SourceLinks.albumSource(group.links))
        }
        return albums.sorted { a, b in
            let artists = a.artist.localizedStandardCompare(b.artist)
            if artists != .orderedSame { return artists == .orderedAscending }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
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
    static func album(of url: URL) async -> MacAlbum? {
        let index = await WebRemote.shared.folderIndex()
        let read = await WebLibrary.shared.albumTags(index)
        return album(of: url, index: index, tags: read.tags)
    }

    /// The album that holds a file of `index`, grouped from the songs that share its artist and album.
    static func album(of url: URL, index: FolderIndex, tags: [WebLibrary.AlbumTags?]) -> MacAlbum? {
        let path = realPath(url.path)
        guard let song = index.songs.firstIndex(where: { $0.url.path == path }) else { return nil }
        func key(_ i: Int) -> String {
            let folder = index.folders[index.songs[i].folder].name
            let tag = i < tags.count ? tags[i] : nil
            return MacAlbum.id(artist: tag?.artist ?? folder, album: tag?.album ?? folder)
        }
        let id = key(song)
        let members = index.songs.indices.filter { key($0) == id }
        let picked = FolderIndex(roots: index.roots, folders: index.folders, songs: members.map { index.songs[$0] }, newest: [], songIDs: [:],
                                 folderIDs: [:], full: false)
        return group(picked, tags: members.map { $0 < tags.count ? tags[$0] : nil }).first
    }
}
