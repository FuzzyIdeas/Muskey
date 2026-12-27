import Foundation

/// The Mac's listing of its music folders, which the iPhone and the Apple TV both read.
extension MacWire {
    /// `GET /api/library`: the songs of the Mac's music folders with their tags.
    /// `GET /api/analyze`: how far the Mac got with measuring how its songs sound.
    struct Analyze: Codable, Equatable, Sendable {
        var installed: Bool
        /// The download size of the model.
        var modelSize: Int?
        var running: Bool
        var done: Int
        var total: Int
    }

    struct Library: Codable, Sendable {
        var mac: String
        var id: String
        var folders: [String]
        var songs: [LibrarySong]
        /// Files whose tags the Mac hasn't read yet.
        var pending: Int
        var full: Bool
        /// The folder that is also the Mac's Synced folder, empty when none is. Missing from Macs too old to say.
        var synced: String?
        /// The Mac has Noiseblend integration on, so the iPhone may ask Noiseblend for the Spotify pages of its links.
        var online: Bool?
    }

    struct LibrarySong: Codable, Equatable, Sendable {
        /// The Mac's id for the song, which its play, file, cover and stems requests take.
        var id: String
        /// The music folder by its name, then the path inside it.
        var path: String
        var title: String
        var artist: String?
        var album: String?
        var track: Int
        var disc: Int
        var duration: Double
        var size: Int64
        var modified: Double
        var hash: String?
        var cover: Bool
        var stems: Bool
        var key: String?
        var bpm: Double?
        /// The loudness and peak from the file's ReplayGain tags. An older Mac doesn't send them.
        var loudness: Double?
        var peak: Double?
        var melodyLow: Double?
        var melodyHigh: Double?
        /// The page that the song was downloaded from and its album's link, for a song that Muskey downloaded.
        var source: String?
        var albumSource: String?
        /// When the file came to the Mac's music folder, in seconds since 1970.
        var added: Double?
        /// Single, Live or Album for the only song of an album (`AlbumShelfMark`).
        var shelf: String?
        /// True for the song whose cover its album shows.
        var albumCover: Bool?
        /// The same for the artist's Singles or Live, and the name of the picture that either shows in its place.
        var shelfCover: Bool?
        var albumPicture: String?
        /// The artist that the album is listed under, when the file names one. An older Mac doesn't send it.
        var albumArtist: String?
        /// How far the lines of the lyrics are moved (`LyricsTiming.text`). An older Mac doesn't send it.
        var lyricsTiming: String?

        /// The song as the songs face lists it. Songs without tags are grouped under their folder's name.
        func song(macID: String) -> Song {
            let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            return Song(id: "mac:\(macID):\(path)", source: .mac(macID: macID, songID: path), title: title,
                        artist: artist ?? folder, album: album ?? folder, trackNumber: track, discNumber: max(disc, 1),
                        duration: duration, size: size, key: key, bpm: bpm, loudness: loudness, peak: peak, melodyLow: melodyLow, melodyHigh: melodyHigh, contentHash: hash,
                        untagged: artist == nil, albumFromFolder: artist != nil && album == nil,
                        sourceLink: SourceLinks.clean(source), albumSourceLink: SourceLinks.clean(albumSource),
                        added: added.map(Date.init(timeIntervalSince1970:)), shelfMark: AlbumShelfMark(text: shelf),
                        albumCover: albumCover, shelfCover: shelfCover, albumPicture: albumPicture,
                        albumArtist: artist == nil ? nil : albumArtist, lyricsTiming: lyricsTiming)
        }
    }
}

extension MacWire {
    /// `GET /api/recordings`: a recording of the Mac's Recordings tab, which `/api/recordings/file?id=` gives the file of.
    /// The Apple TV lists them in its Recordings box. An older Mac answers 404.
    struct Recording: Codable, Equatable, Sendable {
        var id: String
        var name: String
        /// When it was recorded, in seconds since 1970.
        var date: Double
        /// In seconds, 0 when the Mac couldn't read it.
        var duration: Double
        var ext: String
    }
}
