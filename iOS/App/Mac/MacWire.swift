import CryptoKit
import Foundation

/// The answers of the Mac's remote server, as the Mac app's WebRemote.swift, WebLibrary.swift and WebSync.swift write
/// them. Only the fields that the iPhone reads are decoded.
enum MacWire {
    /// `GET /api/hello`: the Mac's id and name, and where it can be reached.
    struct Hello: Codable, Equatable, Sendable {
        var id: String
        var name: String
        var version: String?
        var addresses: [String]
        var tailscale: String?
        var https: Bool
        var syncFolder: String?
        /// Missing on Macs that can't separate songs for the iPhone.
        var compute: Compute?
        /// What kind of Mac it is (`MacKind`). Missing from older Macs.
        var kind: String?
    }

    /// How fast the Mac separates a song, and whether it separates one now.
    struct Compute: Codable, Equatable, Sendable {
        /// Seconds of song separated in each second, learned from the Mac's last whole songs. Nil before the first.
        var stems: Double?
        var runs: Int
        var busy: Bool
        /// The models are loaded, so a separation starts at once.
        var warm: Bool?
        /// Seconds that loading the models took before a separation, when they weren't loaded.
        var startup: Double?
        /// Seconds of audio heard in each second for notes, for lyrics timing and for lyrics written by Whisper, learned
        /// from the Mac's last jobs.
        var notes: Double?
        var lyrics: Double?
        var writing: Double?
        /// The Mac has the models. Nil from a Mac that can't do notes or lyrics timing for the iPhone.
        var stemsModel: Bool?
        var notesModel: Bool?
        var lyricsModel: Bool?
        /// Whisper and the separation model are on the Mac, so it writes the lyrics of a song that no source has. Nil
        /// from a Mac that can't.
        var whisper: Bool?
        /// The Mac transcribes notes, times lyrics or writes lyrics for an iPhone now.
        var working: Bool?
        /// The Mac encodes the stems that it sends as AAC when they are asked for with `packed=aac`. Nil from a Mac that doesn't.
        var packedStems: Bool?
        /// The Mac gives the level of each instrument in each window of a file of windows (`api/instruments`), and has
        /// the models for it. Nil from a Mac that can't.
        var instruments: Bool?
    }

    /// `POST /api/instruments`: the level of each instrument in each window, in dBFS, in the order of `Stem`.
    struct InstrumentLevels: Codable, Equatable, Sendable {
        var levels: [[Float]]
    }

    /// `POST /api/lyrics` with `"write": true`: the lines that Whisper heard in the vocals, with the second at which each
    /// one starts, and an empty line over a long pause in the singing.
    struct WrittenLyrics: Codable, Equatable, Sendable {
        var lines: [LyricLine]
        /// Words heard in the whole song.
        var words: Int
        var language: String?
    }

    /// `GET /api/library`: the songs of the Mac's music folders with their tags.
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

    /// `GET` and `POST /api/settings`: the Mac's settings that the iPhone shows in its Settings. A change names only the
    /// settings that it changes, and the Mac answers with every setting after the change.
    struct Settings: Codable, Sendable {
        var onlineKeys: Bool?
    }

    /// `POST /api/library/trash`: what the Mac did with each path that the iPhone sent, songs of its folders and files
    /// of its Synced folder.
    struct Trashed: Codable, Equatable, Sendable {
        var moved: [String]
        var synced: [String]
        var missing: [String]
        var refused: [String]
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
        /// The artist that the album is listed under, when the file names one. An older Mac doesn't send it.
        var albumArtist: String?

        /// The song as the songs face lists it. Songs without tags are grouped under their folder's name.
        func song(macID: String) -> Song {
            let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            return Song(id: "mac:\(macID):\(path)", source: .mac(macID: macID, songID: path), title: title,
                        artist: artist ?? folder, album: album ?? folder, trackNumber: track, discNumber: max(disc, 1),
                        duration: duration, size: size, key: key, bpm: bpm, loudness: loudness, peak: peak, melodyLow: melodyLow, melodyHigh: melodyHigh, contentHash: hash,
                        untagged: artist == nil, albumFromFolder: artist != nil && album == nil,
                        sourceLink: SourceLinks.clean(source), albumSourceLink: SourceLinks.clean(albumSource),
                        added: added.map(Date.init(timeIntervalSince1970:)), shelfMark: AlbumShelfMark(text: shelf),
                        albumArtist: artist == nil ? nil : albumArtist)
        }
    }

    /// `POST /api/link`: what a link holds, read by the Mac before anything downloads. A song has its own `link`; a
    /// playlist or an album lists its songs in `entries`, each with the link that downloads it.
    struct LinkDetails: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case song, list }

        struct Entry: Codable, Equatable, Sendable, Identifiable {
            var title: String
            var artist: String?
            /// Seconds.
            var duration: Double?
            var cover: String?
            /// The page of the song, or for a Spotify song a YouTube search that the Mac downloads the first result of.
            var link: String
            /// A Spotify song's URI. Its download is named as on Spotify, not as the video it comes from.
            var uri: String?
            /// The video's title and channel as the site gives them, which Add Album on the iPhone asks the language
            /// model to name the song from. Nil in a Mac's answer, and for a song that the site names.
            var video: String? = nil
            var channel: String? = nil

            var id: String { link }
        }

        var kind: Kind
        /// The site's name: YouTube, Spotify, SoundCloud.
        var site: String
        var title: String
        /// The artist of a song, or the owner of a list.
        var artist: String?
        var duration: Double?
        var cover: String?
        var link: String?
        var uri: String?
        /// How many songs the site says the list holds, which can be more than `entries`.
        var count: Int?
        /// How many of the songs that were read can't be played, like the videos of a YouTube playlist that were taken
        /// down or made private. `count` includes them, and `entries` leaves them out. Nil when there are none, and in
        /// the answer of an older Mac.
        var unavailable: Int?
        var entries: [Entry]?

        /// The songs of a list: the ones listed, the ones that the site holds that can be played, which is more than
        /// the listed ones when only the first part of a long list was read, and the ones that can't be played.
        var songCounts: (listed: Int, playable: Int, unavailable: Int) {
            let listed = entries?.count ?? 0
            let unavailable = max(0, unavailable ?? 0)
            return (listed, max((count ?? listed) - unavailable, listed), unavailable)
        }

        /// The song itself as an entry, for a song link.
        var song: Entry? {
            guard kind == .song else { return nil }
            return Entry(title: title, artist: artist, duration: duration, cover: cover, link: link ?? "", uri: uri)
        }
    }

    /// The answer of `/api/link`.
    struct LinkAnswer: Codable, Equatable, Sendable {
        var details: LinkDetails?
        var error: String?
        /// `yt-dlp` when the Mac needs yt-dlp to read the link.
        var needs: String?
    }

    /// The names that a Spotify song's download is tagged with on the Mac.
    struct LinkNames: Equatable, Sendable {
        var title: String?
        var artist: String?
        var album: String?
        var cover: String?
        /// The page that the file keeps as the song's: its Spotify page for a Spotify song, whose link is a search.
        var source: String? = nil
        /// The link of the playlist or the album that the song is part of.
        var albumSource: String? = nil

        /// The names of `of(_:in:)` with the links that the downloaded file keeps.
        static func download(_ entry: LinkDetails.Entry, in details: LinkDetails) -> LinkNames {
            var names = of(entry, in: details) ?? LinkNames()
            names.source = SourceLinks.songSource(link: entry.link, uri: entry.uri)
            // The album's page, as the song's: a Spotify album read without its link keeps its page, not its URI.
            names.albumSource = details.kind == .list ? SourceLinks.clean(details.link ?? details.uri) : nil
            return names
        }

        /// A Spotify song keeps the names that Spotify gives it, and the cover of its album.
        static func of(_ entry: LinkDetails.Entry, in details: LinkDetails) -> LinkNames? {
            guard entry.uri != nil else { return nil }
            let album = details.uri?.hasPrefix("spotify:album:") == true ? details.title : nil
            return LinkNames(title: entry.title, artist: entry.artist, album: album, cover: entry.cover)
        }
    }

    /// A job of the Mac, like a play or a download, which is asked about until it is done.
    struct Job: Codable, Sendable {
        var error: String?
        var message: String?
        var job: String?
        var step: String?
        var progress: Double?
        var done: Bool
        var file: String?
    }

    /// `GET /api/state`: the song that plays on the Mac.
    struct State: Codable, Sendable {
        var title: String?
        var artist: String?
        var app: String?
        var playing: Bool
        /// Muskey listens for the key now. Missing on older Macs.
        var listening: Bool?
        var key: String?
        var shift: Int
        var bpm: Double?
        var speed: Double
        var song: String?
        var position: Double?
        var duration: Double?
        var seekable: Bool
        var mac: String
        var source: String?
        var sourceApp: String?
        var listeners: Int?
        /// By the instrument's name in lowercase, for the instruments that don't play at 100%.
        var stemVolumes: [String: Double]?
        /// How far the Mac separated the song that plays, while it separates it. Missing on older Macs.
        var separating: Double?
        /// Changes when the Mac has new levels of the song for `/api/waveform`: another song, or more of a song from
        /// another app heard. Nil while the Mac has none.
        var wave: Int?
    }

    /// `GET /api/waveform`: the levels that the Mac keeps of the song that it plays, `rate` a second and one byte
    /// each (base64), as its Waveform.swift writes them. Only the whole song's row is read.
    struct Wave: Codable, Sendable {
        var duration: Double
        var rate: Double
        var levels: String

        /// The heights of the bars, 0…1, and -1 for a moment that the Mac hasn't heard yet, worked out as the iPhone's
        /// own waveform is (WaveLevels).
        func bars() -> [Float]? {
            guard rate > 0, let data = Data(base64Encoded: levels), !data.isEmpty else { return nil }
            // A byte is 0 for a moment not heard, and otherwise 1 plus the square root of the RMS over 0.7 in 254 steps.
            let squares = data.map { byte -> Float in
                guard byte > 0 else { return -1 }
                let rms = 0.7 * pow(Float(byte - 1) / 254, 2)
                return rms * rms
            }
            return WaveLevels.song(squares, rate: rate).levels
        }
    }

    /// `GET /api/sync/folders`: the folders of a folder of the Mac's home folder, for the folder picker of Settings >
    /// Synced folder. Paths have their links followed.
    struct Folders: Codable, Equatable, Sendable {
        struct Folder: Codable, Hashable, Sendable {
            var name: String
            var path: String
        }

        var path: String
        var name: String
        var home: String
        /// Nil for the home folder.
        var parent: String?
        var folders: [Folder]
        /// The Mac's Synced folder, or nil without one.
        var synced: String?
        /// False for the home folder, which can't be the Synced folder.
        var usable: Bool
    }

    /// `GET /api/sync/size`: the Synced folder, or a folder that may become it, by its files' sizes. Missing from older
    /// Macs, which answer 404.
    struct SyncSize: Codable, Sendable {
        struct File: Codable, Sendable {
            var path: String
            var size: Int64
        }

        var name: String
        var bytes: Int64
        var count: Int
        /// Each file, for `files=1`.
        var files: [File]?
    }

    /// `POST /api/sync/folder`: the folder that became the Synced folder.
    struct SyncFolderSet: Codable, Sendable {
        var name: String
        var path: String
    }

    /// `GET /api/sync`: the files of the Mac's Synced folder and the tombstones of the removed ones.
    struct SyncListing: Codable, Sendable {
        var name: String
        /// Made by the Mac for each folder that the setting points at. Missing from older Macs.
        var id: String?
        var files: [SyncEntry]
        var tombstones: [SyncTombstone]
        /// Files and folders that the Mac couldn't read this time, which the sync leaves alone. Missing from older Macs.
        var held: [String]?
        /// Files that the Mac moved after edits of their tags in the last 30 days, oldest first. Missing from older Macs.
        var moves: [SyncMove]?
        /// What the Mac can do beyond the first sync: `clone` a file that it has under another path, and receive only the
        /// `tail` of a file that starts like one of its files. Missing from older Macs, which get whole files.
        var features: [String]?
    }
}

/// A hash of a file that stays the same when the file is copied: SHA-256 of its size, its first 256 KiB and its last
/// 256 KiB, as 32 hex digits. The Mac computes the same hash (ContentHash in its WebLibrary.swift).
enum ContentHash {
    static let edge = 256 * 1024

    /// With `length`, the hash of the file as if it ended after that many bytes, which is how FileClone gives the start
    /// of a song its own hash. Nil when the file is shorter.
    static func of(_ url: URL, length: Int64? = nil) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard var size = try? handle.seekToEnd() else { return nil }
        if let length {
            guard length >= 0, UInt64(length) <= size else { return nil }
            size = UInt64(length)
        }
        var hasher = SHA256()
        hasher.update(data: Data("\(size)\n".utf8))
        do {
            try handle.seek(toOffset: 0)
            if size <= UInt64(edge * 2) {
                hasher.update(data: try (length == nil ? handle.readToEnd() : handle.read(upToCount: Int(size))) ?? Data())
            } else {
                hasher.update(data: try handle.read(upToCount: edge) ?? Data())
                try handle.seek(toOffset: size - UInt64(edge))
                hasher.update(data: try handle.read(upToCount: edge) ?? Data())
            }
        } catch {
            return nil
        }
        return hasher.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Where the song that streams from the Mac is, from the Mac's last answer and the time since.
struct MacPlayback: Equatable, Sendable {
    /// The Mac's id of the song that plays, when it plays one of its folders.
    var song: String?
    var title: String?
    var playing: Bool
    var position: TimeInterval?
    var duration: TimeInterval?
    var speed: Double
    var shift: Int
    /// How far the Mac separated the song, while it separates it.
    var separating: Double? = nil
    /// The key that the Mac found for the song that the iPhone streams, once it isn't listening anymore.
    var key: String? = nil
    /// The version of the Mac's levels of the song (`MacWire.State.wave`).
    var wave: Int? = nil
    /// When the Mac answered.
    var at: Date

    /// The moment that is heard: the Mac's position moved on by the time since it answered, and on the iPhone a
    /// little behind, since the stream reaches it later.
    func heard(at now: Date = Date(), output: MacOutput?) -> TimeInterval {
        guard var position else { return 0 }
        if playing {
            position += now.timeIntervalSince(at) * speed
            if output == .iPhone { position -= MacPlayback.streamDelay * speed }
        }
        return max(0, min(position, duration ?? .infinity))
    }

    /// How long the iPhone hears the Mac's sound after the Mac plays it: the AAC encoder, the network and the buffer of
    /// the player.
    static let streamDelay: TimeInterval = 0.35
}
