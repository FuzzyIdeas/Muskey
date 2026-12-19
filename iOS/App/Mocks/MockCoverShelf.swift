import Foundation

/// With `--mock-covers=<folder>`, the mock library comes from `covers.json` in that folder and the pictures beside it,
/// in place of the built-in mock songs: albums on the iPhone and the Studio Mac, each with its cover, and the song that
/// the scenarios play, with its lyrics. Read only while mocks are on (`--mock`). Without the flag, the mocks stay as
/// they are.
///
///     {
///       "playing": { "album": "Salt Hours", "song": "Breakwater", "lyrics": ["First line", "Second line"] },
///       "albums": [
///         { "file": "01.jpg", "album": "Salt Hours", "artist": "Harbour Static", "songs": ["Breakwater", "Low Fog"] }
///       ]
///     }
///
/// An album can name the artist of each song in `artists`, in the order of `songs`, for a playlist of several artists.
/// Other keys of an album, such as its year or genre, are ignored. Without `playing`, the first song of the first
/// album plays, with the built-in mock lyrics.
enum MockCoverShelf {
    private struct Shelf: Decodable, Sendable {
        struct Playing: Decodable, Sendable {
            let album: String?
            let song: String?
            let lyrics: [String]?
        }

        struct Album: Decodable, Sendable {
            let file: String
            let album: String
            let artist: String
            let songs: [String]
            let artists: [String]?
        }

        let playing: Playing?
        let albums: [Album]
    }

    /// The folder of `--mock-covers`, as the simulator's app reads it.
    static let folder: URL? = {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--mock"), let path = args.first(where: { $0.hasPrefix("--mock-covers=") })?.dropFirst(14), !path.isEmpty
        else { return nil }
        return URL(filePath: String(path), directoryHint: .isDirectory)
    }()

    private static let shelf: Shelf? = {
        guard let folder, let data = try? Data(contentsOf: folder.appending(path: "covers.json")) else { return nil }
        return try? JSONDecoder().decode(Shelf.self, from: data)
    }()

    static var active: Bool { !albums.isEmpty }

    /// The songs of each album, in the order of `covers.json`. Every other album is on the iPhone and the rest on the
    /// Studio Mac. The album that plays is always on the iPhone: a Mac song loads only after its copy, which comes
    /// after the player hooks have set the time and the waveform has read its bars. Keys, tempos and lengths vary from
    /// song to song, so rows and the key ring don't all read the same.
    static let albums: [[Song]] = {
        guard let shelf else { return [] }
        let playingAlbum = shelf.playing?.album ?? shelf.albums.first?.album
        let keys = ["E", "C#m", "A", "F#m", "G", "Em", "D", "Bm", "Bb", "Gm", "C", "Am", "F", "Dm", "Eb", "Cm"]
        var count = 0
        var albums: [[Song]] = []
        for (index, album) in shelf.albums.enumerated() where !album.songs.isEmpty {
            let local = index % 2 == 0 || album.album == playingAlbum
            var songs: [Song] = []
            for (offset, title) in album.songs.enumerated() {
                let n = offset + 1
                let path = "\(album.artist)/\(album.album)/\(n) \(title).m4a"
                var song = Song(id: local ? "local:\(path)" : "mac:mock:Music/\(path)",
                                source: local ? .local(path: path) : .mac(macID: "mock", songID: "Music/\(path)"),
                                title: title, artist: album.artists.flatMap { $0.indices.contains(offset) ? $0[offset] : nil } ?? album.artist, album: album.album, trackNumber: n,
                                discNumber: 1, duration: 166 + Double(count * 37 % 140), size: 7_200_000, key: keys[count % keys.count],
                                bpm: 72 + Double(count * 13 % 64))
                if album.artists != nil { song.albumArtist = album.artist }
                songs.append(song)
                count += 1
            }
            albums.append(songs)
        }
        return albums
    }()

    static let songs: [Song] = albums.flatMap { $0 }

    /// The song that the scenarios play: the one that `playing` names, or the first song of the first album.
    static let playing: Song? = {
        let named = shelf?.playing.flatMap { playing in
            songs.first { ($0.album == playing.album || playing.album == nil) && $0.title == playing.song }
        }
        return named ?? songs.first
    }()

    /// The lyrics of the song that plays, when `covers.json` has them.
    static var lyrics: [String]? {
        guard let lines = shelf?.playing?.lyrics, !lines.isEmpty else { return nil }
        return lines
    }

    /// The cover of a song's album, as its file holds it.
    static func cover(for song: Song) -> Data? {
        guard let folder, let shelf else { return nil }
        let album = shelf.albums.first { $0.artist == song.artist && $0.album == song.album } ?? shelf.albums.first { $0.album == song.album }
        return album.flatMap { try? Data(contentsOf: folder.appending(path: $0.file)) }
    }

    /// The first song of every fifth album after the one that plays, for Recents.
    static var recentIDs: [String] {
        let start = albums.firstIndex { $0.contains { $0.id == playing?.id } } ?? 0
        return stride(from: 5, to: 5 * 7, by: 5).compactMap { step in
            let album = albums[(start + step) % albums.count]
            return album.first?.id
        }
    }
}

extension MockServices {
    /// The song that the scenarios play: the one of `--mock-covers`, or Paper Lanterns.
    static var opening: Song { MockCoverShelf.playing ?? songs[0] }

    /// The library of `--mock-covers` in place of the mock songs, with Recents of six of its albums.
    static func coverShelf(_ model: AppModel) {
        model.library.localSongs = MockCoverShelf.songs.filter(\.isLocal)
        model.library.macSongs = MockCoverShelf.songs.filter { !$0.isLocal }
        (model.mac as? MockMac)?.songList = model.library.macSongs
        model.library.recentIDs = MockCoverShelf.recentIDs
    }

    /// The library scenario with `--mock-covers`: the song plays, with a Queue of three songs from other albums and the
    /// Mac's song from another app taken from one more.
    static func coverShelfLibrary(_ model: AppModel) {
        let albums = MockCoverShelf.albums
        let opening = Self.opening
        let others = albums.filter { !$0.contains { $0.id == opening.id } }
        if let song = others.dropFirst(3).first?.dropFirst().first ?? others.first?.first {
            (model.mac as? MockMac)?.nowPlayingSong = Song(id: "stream:mock", source: .macStream(macID: "mock"), title: song.title,
                                                          artist: song.artist, album: song.album, trackNumber: 0, discNumber: 1,
                                                          duration: song.duration, size: 0, key: song.key, bpm: song.bpm)
        }
        let queue = [1, 7, 12].compactMap { others.indices.contains($0) ? others[$0].dropFirst(2).first?.id : nil }
        // The Queue is filled after the song starts, because starting another album clears it.
        Task {
            await model.player.play(opening, context: .album(id: opening.albumID))
            model.library.queueIDs = queue
        }
        model.face = .songs
    }
}
