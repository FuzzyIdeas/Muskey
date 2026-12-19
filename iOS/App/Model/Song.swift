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
    /// The id of the long recording that the song is a track of, for the albums that Muskey makes of sessions. Nil for
    /// every other song.
    var session: String? = nil
    /// The artist that the song's album is listed under, when the file names one. A compilation or an album made from
    /// a playlist names one, and each of its songs names its own artist.
    var albumArtist: String? = nil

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
    var coverID: String { albumless && isLocal ? "song\u{1F}\(memoryKey)" : albumID }
}

/// An album as the songs face and CarPlay show it.
struct Album: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var artist: String
    var songs: [Song]
    /// Singles or Live, which collect songs of several albums. Nil for an album of the tags.
    var shelf: AlbumShelf?
    /// Song whose cover stands for the album.
    var coverSong: Song? { songs.first }
    /// A folder of files without tags, named after the folder.
    var untagged: Bool { songs.allSatisfy { $0.untagged == true } }
    /// An album that Muskey made of a long recording, which sits on the Sessions shelf above the other albums.
    var session: Bool { songs.contains { $0.session != nil } }
    /// When the newest track of a session came to the library, which orders the Sessions shelf newest first.
    var sessionDate: Date { songs.compactMap(\.added).max() ?? .distantPast }
    /// Some songs name an artist other than the one that the album is listed under, as on a compilation.
    var severalArtists: Bool { songs.contains { otherArtist(of: $0) != nil } }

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

    /// The song with what its tags keep of Analyze: the key in Muskey's notation, the tempo and the loudness.
    func with(_ analysis: AnalysisTags.Values) -> Song {
        var song = self
        if song.key == nil, let text = analysis.key { song.key = MusicKey(text)?.shortName }
        if song.bpm == nil { song.bpm = analysis.bpm }
        if song.loudness == nil, let loudness = analysis.loudness {
            song.loudness = loudness
            song.peak = analysis.peak
        }
        return song
    }
}

enum PlaybackContext: Hashable, Codable, Sendable {
    case album(id: String)
    case artist(name: String)
    case recents
    case folder(id: String)
    case queue
    case search
    case single

    /// An album, an artist or a folder, which clears the Queue when it starts playing.
    var startsAfresh: Bool {
        switch self {
        case .album, .artist, .folder: true
        case .recents, .queue, .search, .single: false
        }
    }
}

/// The instruments of Muskey's stems, with the raw values of the Mac's `Stem`: the seven of the live separation, in the
/// order of the Mac's stems cache planes, then the finer stems that only the Mac's accurate separation gives.
enum Stem: Int, CaseIterable, Codable, Sendable, Identifiable {
    case bass = 0, drums, other, vocals, guitar, piano, winds
    case acousticGuitar, electricGuitar, keys, strings, mallets, sitar, effects

    var id: Int { rawValue }

    var name: String {
        switch self {
        case .bass: "Bass"
        case .drums: "Drums"
        case .other: "Other"
        case .vocals: "Vocals"
        case .guitar: "Guitar"
        case .piano: "Piano"
        case .winds: "Winds"
        case .acousticGuitar: "Acoustic guitar"
        case .electricGuitar: "Electric guitar"
        case .keys: "Keys"
        case .strings: "Strings"
        case .mallets: "Mallets"
        case .sitar: "Sitar"
        case .effects: "Effects"
        }
    }

    /// The name under the instrument's circle, where the guitar's symbol already says which instrument it is.
    var short: String {
        switch self {
        case .acousticGuitar: "Acoustic"
        case .electricGuitar: "Electric"
        default: name
        }
    }

    /// The stems of the live separation, which the iPhone separates and which every stems file of version 1 holds,
    /// in the order of the file's planes.
    static let live: [Stem] = [.bass, .drums, .other, .vocals, .guitar, .piano, .winds]

    /// The stems of the Mac's accurate separation. Other is what its model leaves out of the song.
    static let accurate: [Stem] = [.vocals, .drums, .bass, .piano, .acousticGuitar, .electricGuitar, .keys, .strings, .winds, .mallets,
                                   .sitar, .effects, .other]

    /// The live stem that a finer stem of the accurate separation is part of.
    var parent: Stem {
        switch self {
        case .acousticGuitar, .electricGuitar: .guitar
        case .keys, .strings, .mallets, .sitar, .effects: .other
        default: self
        }
    }

    /// The finer stems of the accurate separation whose sound adds up to this live stem.
    var parts: [Stem] {
        switch self {
        case .guitar: [.acousticGuitar, .electricGuitar]
        case .other: [.keys, .strings, .mallets, .sitar, .effects, .other]
        default: [self]
        }
    }

    /// Order of the instruments row on screen, as in the web remote.
    static let displayOrder: [Stem] = [.bass, .drums, .guitar, .piano, .vocals, .winds, .other]

    /// Order of the accurate stems on screen: each finer stem in the place of the live stem that it splits, with Other
    /// last.
    static let accurateDisplayOrder: [Stem] = [.bass, .drums, .acousticGuitar, .electricGuitar, .piano, .vocals, .winds, .keys, .strings,
                                               .mallets, .sitar, .effects, .other]
}
