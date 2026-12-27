import Foundation

/// Where a song's audio lives.
enum SongSource: Hashable, Codable, Sendable {
    /// A file in the app's Documents folder (On My iPhone › Muskey), by path relative to it.
    case local(path: String)
    /// A song in one of a paired Mac's folders, by the Mac's id and the song id that the Mac's API gives.
    case mac(macID: String, songID: String)
    /// Something that only plays on the Mac and streams to the iPhone: Spotify or another app's song.
    case macStream(macID: String)

    /// Path of a local file in the Muskey folder, or of a song in the Mac's folders.
    var path: String? {
        switch self {
        case let .local(path): path
        case let .mac(_, songID): songID
        case .macStream: nil
        }
    }
}

/// One song, wherever it lives. Tags come from the file (local) or the Mac's folder index.
struct Song: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var source: SongSource
    var title: String
    var artist: String
    var album: String
    var trackNumber: Int
    var discNumber: Int
    var duration: TimeInterval
    /// Size of the file in bytes, when known (Mac songs, for the copy-or-stream rule).
    var size: Int64
    /// Key that was detected or that the Mac knows, as a Muskey key name like "F#m" or "E".
    var key: String?
    var bpm: Double?
    /// Integrated loudness in LUFS and the sample peak (1 at full scale), from the file's ReplayGain tags or measured
    /// by Analyze, for loudness normalization. Nil until known.
    var loudness: Double? = nil
    var peak: Double? = nil
    /// The lowest and highest MIDI notes sung in the song, from the vocals (used by Voice range detection).
    var melodyLow: Double?
    var melodyHigh: Double?
    /// Stable hash of the audio content, so per-song memory survives a copy from the Mac.
    var contentHash: String?
    /// True for a file with no artist tag, whose artist and album are then its folder's name. Nil when unknown.
    var untagged: Bool?
    /// True for a file with an artist tag but no album tag, whose album is then its folder's name, or "iPhone" at the
    /// top of the Muskey folder. Nil when unknown, as for the songs of an index written before it was read.
    var albumFromFolder: Bool?
    /// True for a song that a link downloaded on its own: Muskey is its encoder and it has no track number. A Mac with
    /// Add downloads to Apple Music moves such a song from the top of the folder into the place that Music gives it, so this
    /// still marks it there. Nil for the songs of an index written before it was read.
    var downloadedAlone: Bool?
    /// The page that the song was downloaded from, and the link of its album or playlist, which Muskey keeps in the
    /// files that it downloads.
    var sourceLink: String? = nil
    var albumSourceLink: String? = nil
    /// When the file came to the Muskey folder or to the Mac's music folder, for the Smart order. Nil when unknown.
    var added: Date? = nil
    /// Single, Live or Album for the only song of an album, as its file says (`AlbumShelfMark`).
    var shelfMark: AlbumShelfMark? = nil
    /// True for the song whose cover its album shows, as picked in the tag editor and kept in the song's file.
    var albumCover: Bool? = nil
    /// The same for the artist's Singles or Live.
    var shelfCover: Bool? = nil
    /// The name of the picture that the album or the shelf shows in place of this song's cover (`TagEdit.Tags.albumPicture`).
    var albumPicture: String? = nil
    /// The shelf that the song stands for as its picked cover, whose cover is kept apart from the song's. Only
    /// `Album.coverSong` sets it.
    var coverOfShelf: String? = nil
    /// True for a song of an album whose songs may carry different covers, as in a playlist, so the song shows its own
    /// while it plays and in lists. The library sets it (`AlbumGrouping.ownCovers`), and `Album.coverSong` takes it away.
    var ownCover: Bool? = nil
    /// The id of the long recording that the song is a track of, for the albums that Muskey makes of sessions. Nil for
    /// every other song.
    var session: String? = nil
    /// The artist that the song's album is listed under, when the file names one. A compilation or an album made from
    /// a playlist names one, and each of its songs names its own artist.
    var albumArtist: String? = nil
    /// How far the lines of the lyrics are moved, as the file's tags keep it (`LyricsTiming.text`).
    var lyricsTiming: String? = nil

    var isLocal: Bool {
        if case .local = source { return true }
        return false
    }

    /// A song that only plays on the Mac from another app, which has no file and no tags to edit.
    var isStream: Bool {
        if case .macStream = source { return true }
        return false
    }

    var macID: String? {
        switch source {
        case .local: nil
        case let .mac(macID, _), let .macStream(macID): macID
        }
    }

    /// Key used for per-song memory and recents: the content hash when known, else the id.
    var memoryKey: String { contentHash ?? id }

    /// The artist that the song's album and its shelves are listed under: the album artist when the file names one,
    /// else the song's artist.
    var albumOwner: String { albumArtist ?? artist }

    /// The album that the song's tags name. Singles and Live hold songs of several such albums, so the album that
    /// lists a song is `Library.albumID(of:)`.
    var albumID: String { "\(albumOwner.lowercased())\u{1F}\(album.lowercased())" }

    /// The song has no album of its own: its file has no album tag. A song that an older index read counts when it
    /// sits at the top of the Muskey folder, where such files are named "iPhone".
    var albumless: Bool {
        albumFromFolder ?? (isLocal && source.path?.contains("/") == false && album == "iPhone")
    }

    /// What a cover is kept under: the album's, shared by its songs, or the song's own for a song with no album, since
    /// the songs that a link downloaded one at a time each bring their own cover.
    var coverID: String {
        if let coverOfShelf { return coverOfShelf }
        if albumless, isLocal { return "song\u{1F}\(memoryKey)" }
        return ownCover == true ? ownCoverID : albumID
    }

    private var ownCoverID: String { "own\u{1F}\(memoryKey)" }

    /// Every id that the song's cover and its album's may be kept under, to forget them after an edit.
    var coverIDs: Set<String> { [coverID, ownCoverID, albumID] }

    /// The song as one of its album's, with the cover of the album.
    var withAlbumCover: Song {
        var song = self
        song.ownCover = nil
        return song
    }
}

/// An album as the songs face and CarPlay show it.
struct Album: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var artist: String
    var songs: [Song]
    /// Singles or Live, which collect songs of several albums. Nil for an album of the tags.
    var shelf: AlbumShelf?
    /// Song whose cover stands for the album: the one picked in the tag editor, else the first.
    var coverSong: Song? { (pickedCover ?? songs.first)?.withAlbumCover }
    /// The songs of Singles and Live may be picked for the albums they come from, so a shelf has a mark of its own.
    var pickedCover: Song? { Self.pickedCover(among: songs, shelf: shelf == nil ? nil : id) }

    /// The picked song of an album, or of the shelf with the id `shelf`.
    static func pickedCover(among songs: [Song], shelf: String?) -> Song? {
        guard let shelf else { return songs.first { $0.albumCover == true } }
        guard var song = songs.first(where: { $0.shelfCover == true }) else { return nil }
        song.coverOfShelf = shelfCoverID(shelf)
        return song
    }

    static func shelfCoverID(_ shelf: String) -> String { "shelf\u{1F}" + shelf }
    /// A folder of files without tags, named after the folder.
    var untagged: Bool { songs.allSatisfy { $0.untagged == true } }
    /// An album that Muskey made of a long recording, which sits on the Sessions shelf above the other albums.
    var session: Bool { songs.contains { $0.session != nil } }
    /// When the newest song of the album came to the library, for Recently added and the Smart order.
    var arrival: Date { songs.compactMap(\.added).max() ?? .distantPast }
    /// When the newest track of a session came to the library, which orders the Sessions shelf newest first.
    var sessionDate: Date { songs.compactMap(\.added).max() ?? .distantPast }
    /// Some songs name an artist other than the one that the album is listed under, as on a compilation.
    var severalArtists: Bool { songs.contains { otherArtist(of: $0) != nil } }

    /// Songs that were mastered together, as one artist's album: each names the album's artist, alone or with guests. A
    /// compilation, a playlist made into an album, Singles and Live collect songs of different loudness.
    var masteredTogether: Bool { shelf == nil && songs.allSatisfy { $0.artist.localizedCaseInsensitiveContains(artist) } }

    /// The song's artist when it isn't the album's, for the rows of an album of several artists.
    func otherArtist(of song: Song) -> String? {
        song.artist.caseInsensitiveCompare(artist) == .orderedSame ? nil : song.artist
    }
}

/// Where the song that plays was started from, which decides what plays next.
extension Song {
    /// What the smart shuffle orders the song by.
    var shuffleItem: SmartShuffle.Item {
        SmartShuffle.Item(id: id, artist: artist, album: album, key: key.flatMap(MusicKey.init).map { ($0.tonic, $0.minor) }, bpm: bpm)
    }
}

enum PlaybackContext: Hashable, Codable, Sendable {
    case album(id: String)
    case artist(name: String)
    case recents
    case folder(id: String)
    /// A queue of songs that match a preset (`SongPreset`).
    case preset(id: String)
    case queue
    case search
    case single

    /// An album, an artist, a folder or a preset, which clears the Queue when it starts playing.
    var startsAfresh: Bool {
        switch self {
        case .album, .artist, .folder, .preset: true
        case .recents, .queue, .search, .single: false
        }
    }
}

