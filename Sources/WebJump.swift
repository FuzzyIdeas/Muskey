import Foundation

/// Jump to in the web remote. `GET /api/jump?q=` ranks the songs, albums and artists of the music folders on the Mac,
/// the same way as the Mac's search bar, and `POST /api/jump` plays one of them in Muskey Player.
@MainActor enum WebJump {
    struct Result: Encodable {
        let kind: JumpSearch.Kind
        /// What `POST /api/jump` plays: a song by its id in the folder index, an album or an artist by its key.
        let id: String
        let title: String
        let subtitle: String
        /// The address of the cover of the result's album, for the page.
        let cover: String?
        /// The result has links to other sites, which a folder without tags hasn't.
        let openIn: Bool
        /// What the song's sound has of the search: "Piano 82%", "120 BPM".
        let values: String?
    }

    struct Answer: Encodable {
        let results: [Result]
        /// The results are the songs played last, for a query that is still empty.
        let recent: Bool
        /// The place of the best match among the results, which are listed by kind: artists, albums and then songs.
        let best: Int?
        /// Songs whose tags aren't read yet.
        let pending: Int
        /// The music folders in Settings > Library.
        let folders: Int
        /// Searches by sound to show while the search is empty, once songs were measured.
        var examples: [String]? = nil
    }

    struct Pick: Decodable {
        let kind: JumpSearch.Kind
        let id: String
    }

    /// The library is read again after a few seconds, so a search per letter typed doesn't group every song again.
    private static var cache: (library: JumpLibrary, ids: [String: String], at: Date, songs: Int)?

    private static func library() async -> (library: JumpLibrary, ids: [String: String]) {
        let index = await WebRemote.shared.folderIndex()
        if let cache, cache.songs == index.songs.count, Date().timeIntervalSince(cache.at) < 5 { return (cache.library, cache.ids) }
        let read = await WebLibrary.shared.albumTags(index)
        let plays = SongPlays.all
        let played = Dictionary(RecentSongs.load().filter(\.url.isFileURL).map { ($0.url.standardizedFileURL.path, $0.played) }, uniquingKeysWith: max)
        let hidden = HiddenAlbums.all
        let built = await Task.detached(priority: .userInitiated) {
            let library = JumpLibrary.build(albums: MacAlbums.group(index, tags: read.tags).filter { hidden[$0.id] == nil }, pending: read.pending, plays: plays, played: played)
            let ids = Dictionary(index.songs.map { ($0.url.path, $0.id) }, uniquingKeysWith: { first, _ in first })
            return (library, ids)
        }.value
        cache = (built.0, built.1, Date(), index.songs.count)
        return built
    }

    static func answer(_ query: String) async -> Answer {
        let folders = Preferences.shared.remoteFolders.count
        guard folders > 0 else { return Answer(results: [], recent: false, best: nil, pending: 0, folders: 0) }
        let (library, ids) = await library()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = trimmed.isEmpty ? library.index.recent(limit: 12) : library.index.search(trimmed, limits: JumpSearch.Limits(songs: 40, total: 50), sounds: library.sounds())
        let ranked = found.compactMap { result -> Result? in
            let row = JumpRow.of(result, in: library)
            let target = library.targets[result.index]
            let id: String
            var subtitle = row.subtitle
            switch target {
            case let .song(song, a):
                guard let songID = ids[song.url.path] else { return nil }
                id = songID
                // What matched by sound takes the album's place on a phone's narrow row.
                if !row.values.isEmpty, !library.albums[a].untagged { subtitle = library.albums[a].artist }
            case let .album(a): id = library.albums[a].id
            case let .artist(artist, _, _): id = artist
            }
            return Result(kind: result.kind, id: id, title: row.title, subtitle: subtitle,
                          cover: library.coverAlbum(target).map { coverAddress($0, ids: ids) }, openIn: !OpenIn.target(target, in: library).isEmpty,
                          values: row.values.isEmpty ? nil : row.values)
        }
        let (results, best) = trimmed.isEmpty ? (ranked, nil) : JumpSearch.sections(ranked, kind: \.kind)
        return Answer(results: results, recent: trimmed.isEmpty, best: best, pending: library.pending, folders: folders,
                      examples: trimmed.isEmpty && LibraryPresets.shared.library != nil ? SoundQuery.examples : nil)
    }

    /// The files that a pick plays, nil for one that is no longer in the library.
    static func paths(_ pick: Pick) async -> [String]? {
        let (library, ids) = await library()
        let target: JumpLibrary.Target? = switch pick.kind {
        case .song:
            ids.first { $0.value == pick.id }.flatMap { path, _ in
                library.targets.first { if case let .song(song, _) = $0 { song.url.path == path } else { false } }
            }
        case .album:
            library.albums.firstIndex { $0.id == pick.id }.map { .album($0) }
        case .artist:
            library.targets.first { if case let .artist(id, _, _) = $0 { id == pick.id } else { false } }
        }
        guard let target else { return nil }
        let paths = library.urls(target).map(\.path)
        return paths.isEmpty ? nil : paths
    }

    /// Open in for a song of the music folders by its file, nil for a file that isn't one of them.
    static func openIn(path: String) async -> [LinkSubject]? {
        let (library, _) = await library()
        for album in library.albums {
            if let song = album.songs.first(where: { $0.url.path == path }) { return OpenIn.song(song, in: album) }
        }
        return nil
    }

    /// Open in for an album of Jump to, by the id of its result.
    static func openIn(album id: String) async -> [LinkSubject]? {
        await library().library.albums.first { $0.id == id }.map(OpenIn.album)
    }

    /// Open in for an artist of Jump to, by the id of its result.
    static func openIn(artist id: String) async -> [LinkSubject]? {
        for target in await library().library.targets {
            if case let .artist(artist, name, _) = target, artist == id { return OpenIn.artist(name) }
        }
        return nil
    }

    private static let queryValue: CharacterSet = {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        return allowed
    }()

    /// The cover of an album by its artist and title, or the first song's cover for Singles and Live, which no song
    /// names as its album.
    private static func coverAddress(_ album: MacAlbum, ids: [String: String]) -> String {
        if album.shelf != nil, let first = album.songs.first, let id = ids[first.url.path] {
            return "/api/cover/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)"
        }
        let artist = album.artist.addingPercentEncoding(withAllowedCharacters: queryValue) ?? ""
        let title = album.title.addingPercentEncoding(withAllowedCharacters: queryValue) ?? ""
        return "/api/albumcover?artist=\(artist)&album=\(title)"
    }
}
