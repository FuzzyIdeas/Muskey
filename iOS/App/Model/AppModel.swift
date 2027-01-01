import AVFoundation
import Foundation
import Observation
import os
import UIKit

let libraryLog = Logger(subsystem: "com.lowtechguys.Muskey", category: "Library")

/// Which side of the page is up.
enum Face: Equatable { case player, songs }

/// What the disc shows on the player face.
enum DiscFace: Equatable { case record, lyrics, tracks }

/// The Song title setting, with the same four places as the web remote.
enum SongTitlePlace: String, CaseIterable, Codable, Identifiable {
    case below, cover, top, grooves
    var id: String { rawValue }
    var name: String {
        switch self {
        case .below: "Below record"
        case .cover: "On cover"
        case .top: "Top row"
        case .grooves: "Grooves"
        }
    }
}

/// How the page turns between the player and the songs, the Transitions setting. Every style ends with a fast spring
/// that doesn't bounce.
enum PageTurnStyle: String, CaseIterable, Identifiable {
    case slide, tilt, zoom, flip
    var id: String { rawValue }
    var name: String { rawValue.capitalized }
}

/// What the two buttons beside Play in the dock skip: 5 seconds back and forward, or to the previous and next song. A
/// swipe up or down on either of them flips both to the other pair.
enum SkipButtons: String, CaseIterable, Identifiable {
    case seconds, songs
    var id: String { rawValue }
    var name: String {
        switch self {
        case .seconds: "5 seconds"
        case .songs: "Songs"
        }
    }
}

/// How songs of a Mac's folders play on the iPhone, while the Mac's output is the iPhone. Download first copies a song
/// before it plays when it arrives quickly, and otherwise behind the stream, and the copy stays in the cache for a week.
/// Stream directly only plays the Mac's sound, and copies nothing. Copies that are on the iPhone already play in both.
enum MacSongs: String, CaseIterable, Identifiable {
    case download, stream
    var id: String { rawValue }
    var name: String {
        switch self {
        case .download: "Download first"
        case .stream: "Stream directly"
        }
    }
}

/// Settings of the gear sheet, stored in UserDefaults.
@MainActor @Observable
final class AppSettings {
    var songTitle: SongTitlePlace { didSet { save("songTitle", songTitle.rawValue) } }
    var pageTurn: PageTurnStyle { didSet { save("pageTurn", pageTurn.rawValue) } }
    var skipButtons: SkipButtons { didSet { save("skipButtons", skipButtons.rawValue) } }
    /// Mac songs at most this size (and fast enough to arrive in about 3 seconds) are copied before they play.
    var sizeLimitMB: Int { didSet { save("sizeLimitMB", sizeLimitMB) } }
    var lyricsScreen: Bool { didSet { save("lyricsScreen", lyricsScreen) } }
    var dashboardLiveActivity: Bool { didSet { save("dashboardLiveActivity", dashboardLiveActivity) } }
    /// A link copied in another app is read when Muskey comes to the front, and the songs face offers to download it.
    var copiedLinks: Bool { didSet { save("copiedLinks", copiedLinks) } }
    /// Analyze writes the key, the tempo and ReplayGain into the tags of the iPhone's own files that lack them.
    var saveAnalysisTags: Bool { didSet { save("saveAnalysisTags", saveAnalysisTags) } }
    /// Songs that come to the library are measured without asking, on a device whose library no Mac measures.
    var analyzeNewSongs: Bool { didSet { save("analyzeNewSongs", analyzeNewSongs) } }
    /// The download of the song analysis model was declined, so Analyze in a list of songs doesn't ask again.
    var soundModelDeclined: Bool { didSet { save("soundModelDeclined", soundModelDeclined) } }
    /// A finger that rubs from side to side on the record or the albums plays a random album or playlist.
    var scratchToShuffle: Bool { didSet { save("scratchToShuffle", scratchToShuffle) } }
    /// Songs play at the same loudness: down to a common level, or up to it as far as their peaks allow.
    var loudnessNormalization: Bool { didSet { save("loudnessNormalization", loudnessNormalization) } }
    /// A song that is changed while it plays fades out, and the next one fades in. Songs that follow each other on
    /// their own play with no gap instead.
    var songFade: Bool { didSet { save("songFade", songFade) } }
    /// A pause fades the song out, and the play after it fades it in.
    var pauseFade: Bool { didSet { save("pauseFade", pauseFade) } }
    /// Without a synced folder, the songs downloaded here are sent to the Synced folder of the browsed Mac (DownloadSender).
    var sendDownloads: Bool { didSet { save("sendDownloads", sendDownloads) } }
    /// Path of the Mac folder that syncs with the Muskey folder, as the Mac names it.
    var syncedFolder: String? { didSet { save("syncedFolder", syncedFolder) } }
    /// The order of the albums in CarPlay's grids, which hold fewer albums than most libraries have.
    var carPlayAlbums: AlbumOrder { didSet { save("carPlayAlbums", carPlayAlbums.rawValue) } }
    /// How many covers the car shows on a line, or nil to work it out from the car's screen.
    var carPlayColumns: Int? { didSet { save("carPlayColumns", carPlayColumns) } }
    /// The order of the albums on the songs face, set from the albums' heading.
    var songsAlbums: AlbumOrder { didSet { save("songsAlbums", songsAlbums.rawValue) } }
    /// The grid or the vinyl cabinet on the songs face, or the one that suits the order. The vinyl cabinet when nothing
    /// was picked, since a value is only stored once the setting changes.
    var albumView: AlbumView { didSet { save("albumView", albumView.rawValue) } }
    /// Riffle or Scroll for the vinyl cabinet's column, or the device's own (`CabinetMotion.standard`) while nothing was
    /// picked.
    var cabinetMotion: CabinetMotion? { didSet { save("cabinetMotion", cabinetMotion?.rawValue) } }
    /// The vinyl cabinet's column riffles, as picked or as the device does by default.
    var riffles: Bool { (cabinetMotion ?? .standard) == .riffle }
    /// Songs of a Mac's folders are copied to the iPhone as they play, or only streamed from the Mac.
    var macSongs: MacSongs { didSet { save("macSongs", macSongs.rawValue) } }
    /// Setup showed once, on the first launch, or was skipped.
    var setupShown: Bool { didSet { save("setupShown", setupShown) } }
    /// How many times the dock opened with the wide Transcribe button in it. From the fourth time it is a pill beside
    /// Instruments, which opens the wide button again.
    var transcribeSeen: Int { didSet { save("transcribeSeen", transcribeSeen) } }
    /// Songs, albums, artists and folders left out of the songs face and CarPlay, newest last. AppModel's `hide` and
    /// `unhide` change it, since the library filters with a copy.
    var hidden: [HiddenItem] { didSet { save("hidden", try? JSONEncoder().encode(hidden)) } }
    /// The Session screen shows the disabled parts of a recording dimmed, or only its enabled time.
    var sessionShowDisabled: Bool { didSet { save("sessionShowDisabled", sessionShowDisabled) } }
    /// Play on the Session screen plays the disabled parts too, while they show.
    var sessionPlayDisabled: Bool { didSet { save("sessionPlayDisabled", sessionPlayDisabled) } }
    /// The Session screen marks the everyday sounds that the classifier heard, such as a dog or a doorbell. Off at first.
    var sessionSoundMarks: Bool { didSet { save("sessionSoundMarks", sessionSoundMarks) } }
    /// The format of the files that Share writes and of the album's tracks that Save writes, kept for both sheets.
    var sessionFormat: SessionFormat { didSet { save("sessionFormat", sessionFormat.stored) } }

    @ObservationIgnored let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        songTitle = SongTitlePlace(rawValue: defaults.string(forKey: "songTitle") ?? "") ?? .below
        pageTurn = PageTurnStyle(rawValue: defaults.string(forKey: "pageTurn") ?? "") ?? .tilt
        skipButtons = SkipButtons(rawValue: defaults.string(forKey: "skipButtons") ?? "") ?? .seconds
        sizeLimitMB = defaults.object(forKey: "sizeLimitMB") as? Int ?? 10
        lyricsScreen = defaults.object(forKey: "lyricsScreen") as? Bool ?? true
        dashboardLiveActivity = defaults.object(forKey: "dashboardLiveActivity") as? Bool ?? true
        copiedLinks = defaults.object(forKey: "copiedLinks") as? Bool ?? false
        saveAnalysisTags = defaults.object(forKey: "saveAnalysisTags") as? Bool ?? true
        analyzeNewSongs = defaults.object(forKey: "analyzeNewSongs") as? Bool ?? true
        soundModelDeclined = defaults.bool(forKey: "soundModelDeclined")
        scratchToShuffle = defaults.object(forKey: "scratchToShuffle") as? Bool ?? true
        loudnessNormalization = defaults.object(forKey: "loudnessNormalization") as? Bool ?? true
        songFade = defaults.object(forKey: "songFade") as? Bool ?? true
        sendDownloads = defaults.bool(forKey: "sendDownloads")
        pauseFade = defaults.object(forKey: "pauseFade") as? Bool ?? true
        syncedFolder = defaults.string(forKey: "syncedFolder")
        carPlayAlbums = AlbumOrder(rawValue: defaults.string(forKey: "carPlayAlbums") ?? "") ?? .smart
        carPlayColumns = defaults.object(forKey: "carPlayColumns") as? Int
        songsAlbums = AlbumOrder(rawValue: defaults.string(forKey: "songsAlbums") ?? "") ?? .alphabetical
        albumView = AlbumView(rawValue: defaults.string(forKey: "albumView") ?? "") ?? .cabinet
        cabinetMotion = defaults.string(forKey: "cabinetMotion").flatMap(CabinetMotion.init(rawValue:))
        macSongs = MacSongs(rawValue: defaults.string(forKey: "macSongs") ?? "") ?? .download
        setupShown = defaults.bool(forKey: "setupShown")
        transcribeSeen = defaults.integer(forKey: "transcribeSeen")
        hidden = defaults.data(forKey: "hidden").flatMap { try? JSONDecoder().decode([HiddenItem].self, from: $0) } ?? []
        sessionShowDisabled = defaults.object(forKey: "sessionShowDisabled") as? Bool ?? true
        sessionPlayDisabled = defaults.bool(forKey: "sessionPlayDisabled")
        sessionSoundMarks = defaults.bool(forKey: "sessionSoundMarks")
        sessionFormat = defaults.string(forKey: "sessionFormat").flatMap(SessionFormat.init(stored:)) ?? .mp3
    }

    private func save(_ key: String, _ value: Any?) { defaults.set(value, forKey: key) }
}

/// What Muskey remembers about one song: key shift, tempo and instrument volumes.
struct SongMemory: Codable, Equatable, Sendable {
    var semitones: Int = 0
    var speed: Double = 1
    var volumes: [Int: Float] = [:]
    var saved: Date = .now
    /// Half or double the detected BPM, as the tempo's menu set it (0.5, 2, 4…). Optional, so older files decode.
    var bpmScale: Double?

    var isDefault: Bool {
        semitones == 0 && abs(speed - 1) < 0.001 && volumes.values.allSatisfy { abs($0 - 1) < 0.001 } && (bpmScale ?? 1) == 1
    }
}

/// Per-song memory, kept in Application Support as JSON, keyed by `Song.memoryKey`.
@MainActor
final class SongMemoryStore {
    private(set) var entries: [String: SongMemory] = [:]
    private let url: URL

    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("song-memory.json")) {
        self.url = url
        if let data = try? Data(contentsOf: url), let e = try? JSONDecoder().decode([String: SongMemory].self, from: data) { entries = e }
    }

    subscript(_ song: Song) -> SongMemory? { entries[song.memoryKey] }

    func save(_ memory: SongMemory, for song: Song) {
        if memory.isDefault { entries[song.memoryKey] = nil } else { entries[song.memoryKey] = memory }
        write()
    }

    /// A song's file changed with an edit of its tags, and its memory follows it to its new key.
    func rekey(from old: String, to new: String) {
        guard old != new, let memory = entries.removeValue(forKey: old) else { return }
        if entries[new] == nil { entries[new] = memory }
        write()
    }

    private func write() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: url, options: .atomic)
    }
}

/// The songs on the iPhone and on the current Mac, grouped the way the songs face and CarPlay show them.
@MainActor @Observable
final class Library {
    var localSongs: [Song] = [] { didSet { songsChanged() } }
    var macSongs: [Song] = [] { didSet { songsChanged() } }
    /// What Settings > Hidden lists, which the albums, the artists, Recents, the folders and search leave out. The
    /// Queue and the song ids still find a hidden song.
    var hidden = HiddenSet() { didSet { if hidden != oldValue { songsChanged() } } }
    /// Albums grouped under artist names, artists sorted by name, albums by title. Folders of files without tags, often
    /// named by a date, come after the artists from tags. Built once when the songs change, not on every read: the
    /// songs face, CarPlay and the player read it many times a second while they draw.
    private(set) var artists: [(name: String, albums: [Album])] = []
    /// The albums hidden as albums, newest first, which the songs face, CarPlay and search leave out. A song of one can still
    /// play, and a pasted link still finds the album. Their songs that are hidden in another way too, by themselves, by
    /// their artist or by their folder, are left out.
    private(set) var hiddenAlbums: [Album] = []
    /// The albums made from a YouTube playlist, by title, which Add to Playlist offers (SongsPlaylistSongs.swift).
    private(set) var playlistAlbums: [Album] = []
    /// Every song by id, local songs first, rebuilt with `artists`.
    private var byID: [String: Song] = [:]
    /// The id of the Singles or Live that lists each song in one, by song id, rebuilt with `artists`.
    private var shelfIDs: [String: String] = [:]
    /// The Singles or Live shelf of each song on one, by the song's id.
    @ObservationIgnored private(set) var shelves: [String: AlbumShelf] = [:]
    /// Artists came from Noiseblend, maybe with pictures for the covers that were missing.
    @ObservationIgnored var picturesCame: (@MainActor () -> Void)?
    /// The songs that are the only one of their album, which the tag editor offers Single, Live and Album for,
    /// rebuilt with `artists`.
    private(set) var aloneIDs: Set<String> = []
    /// The track numbers of the songs of albums whose whole album was read, by album id and the song's match key, for
    /// the songs that were downloaded one at a time before it and have no number of their own.
    var trackHints: [String: [String: Int]] = [:] {
        didSet {
            if !transient { UserDefaults.standard.set(trackHints, forKey: "albumTrackHints") }
            songsChanged()
        }
    }
    /// What the last scan read from each file of the Muskey folder, by path.
    @ObservationIgnored private var index: [String: ScannedFile]?
    /// The number of scans of the folder so far, and the number of the one whose list the library holds.
    @ObservationIgnored private var scansStarted = 0
    @ObservationIgnored private var scanApplied = 0
    /// Ids of recently played songs, newest first.
    var recentIDs: [String] = [] { didSet { if !transient { UserDefaults.standard.set(recentIDs, forKey: "recents") } } }
    /// How many songs of each album started playing, by album id, counted on this iPhone.
    var albumPlays: [String: Int] = [:] { didSet { if !transient { UserDefaults.standard.set(albumPlays, forKey: "albumPlays") } } }
    /// When each album played last and its plays counted with less weight the older they are, as `[score, last]` with
    /// the score as it was at `last` (seconds since 1970), for the Smart order.
    @ObservationIgnored var albumPlayTimes: [String: [Double]] = [:] {
        didSet { if !transient { UserDefaults.standard.set(albumPlayTimes, forKey: "albumPlayTimes") } }
    }
    /// The albums put on the top or the bottom shelf or taken off it, and the albums hidden or shown again, by album id, with
    /// the time of each change, as the Mac shares them with its iPhones, iPads and Apple TVs (AppModel+Shelves.swift). A
    /// saved recording's album is on the shelf until it is taken off. The hidden albums of Settings > Hidden follow
    /// the hidden ones.
    var shelfMarks = ShelfMarks() {
        didSet {
            guard !transient, shelfMarks != oldValue else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(shelfMarks), forKey: Self.shelfMarksKey)
        }
    }
    /// An album was put on a shelf or taken off it here, which the Mac gets.
    @ObservationIgnored var shelfMarked: (@MainActor () -> Void)?
    /// Songs whose tags were written somewhere else, as a sync or a Mac's listing brings them (`retags`).
    @ObservationIgnored var retagged: (@MainActor ([(old: Song, new: Song)]) -> Void)?
    /// The Muskey folder was listed, for the measures in the files' tags.
    @ObservationIgnored var folderScanned: (@MainActor () -> Void)?
    /// The lists were made again.
    @ObservationIgnored var regrouped: (@MainActor () -> Void)?
    /// Albums whose covers are picked from another song now, by id.
    @ObservationIgnored var coversPicked: (@MainActor (Set<String>) -> Void)?
    /// The Synced folder in the listing of each Mac that this device syncs with, by the Mac's id.
    @ObservationIgnored var syncedRoots: (@MainActor () -> [String: String])?
    /// The recordings whose albums have songs here, by the id that the songs carry.
    private(set) var sessions: Set<String> = []
    nonisolated static let shelfMarksKey = "shelfMarks"
    /// Ids in the Queue, in play order.
    var queueIDs: [String] = [] { didSet { if !transient { UserDefaults.standard.set(queueIDs, forKey: "queue") } } }
    var scanning = false
    /// Bumped each time the songs change, for lists that keep what they found among them until they do.
    private(set) var generation = 0
    /// Jump to's words of the songs, albums and artists, made again after the songs or the plays change.
    @ObservationIgnored var jumpIndex: JumpIndex?
    @ObservationIgnored private var completion: (generation: Int, artists: LibraryCompletion)?

    /// The artists of the songs, most songs first, which the Artist fields of the tag editor complete from. Songs
    /// without an artist tag are left out, since their artist is their folder's name. Built the first time it's needed
    /// after the songs change.
    var artistCompletion: LibraryCompletion {
        if let completion, completion.generation == generation { return completion.artists }
        let songs = localSongs + Self.withoutCopies(macSongs, of: localSongs, synced: syncedRoots?() ?? [:])
        let artists = LibraryCompletion(counting: songs.lazy.filter { $0.untagged != true && !$0.isStream }.map(\.artist))
        completion = (generation, artists)
        return artists
    }

    /// A library of songs made up for the tour. It starts empty, keeps Recents, the Queue, the plays, the top shelf and
    /// the track hints in memory only, and looks up no genres for its made-up artists.
    let transient: Bool

    init(transient: Bool = false) {
        self.transient = transient
        guard !transient else { return }
        recentIDs = UserDefaults.standard.stringArray(forKey: "recents") ?? []
        albumPlays = UserDefaults.standard.dictionary(forKey: "albumPlays") as? [String: Int] ?? [:]
        albumPlayTimes = UserDefaults.standard.dictionary(forKey: "albumPlayTimes") as? [String: [Double]] ?? [:]
        shelfMarks = Self.storedShelfMarks()
        queueIDs = UserDefaults.standard.stringArray(forKey: "queue") ?? []
        trackHints = UserDefaults.standard.dictionary(forKey: "albumTrackHints") as? [String: [String: Int]] ?? [:]
    }

    var allSongs: [Song] { localSongs + macSongs }

    /// The songs that aren't hidden, and the iPhone's among them.
    var visibleSongs: [Song] { hidden.isEmpty ? allSongs : allSongs.filter { !hides($0) } }
    var visibleLocalSongs: [Song] { hidden.isEmpty ? localSongs : localSongs.filter { !hides($0) } }

    func song(id: String) -> Song? { byID[id] }

    var recents: [Song] { recentIDs.compactMap { song(id: $0) }.filter { !hides($0) } }
    var queue: [Song] { queueIDs.compactMap { song(id: $0) } }

    /// A hidden song, or one of a hidden album, artist or folder, Singles and Live included.
    func hides(_ song: Song) -> Bool { hidden.hides(song, shelf: shelfIDs[song.id]) }

    /// The album that lists the song: its Singles or Live, or the album of its tags.
    func albumID(of song: Song) -> String { shelfIDs[song.id] ?? song.albumID }

    func album(of song: Song) -> Album? { album(id: albumID(of: song)) }

    /// The songs are marked with whose cover they show, which changes them again.
    @ObservationIgnored private var markingCovers = false

    private func songsChanged() {
        guard !markingCovers else { return }
        let all = allSongs
        byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // The copies are matched against every iPhone song, hidden ones too, so hiding the iPhone's copy of a synced
        // song hides the Mac's copy with it.
        // The songs of the Recordings folder show in the Recordings box, so no album lists them too.
        var shown = (Self.withArrivals(localSongs, from: macSongs) + Self.withoutCopies(macSongs, of: localSongs, synced: syncedRoots?() ?? [:]))
            .filter { !Self.inRecordings($0) }
        sessions = Set(shown.compactMap(\.session))
        // Shelves are found among all the songs, hidden ones too, so hiding one song of an album doesn't move the
        // others of it to Singles.
        let shelves = AlbumShelves.shelves(of: shown)
        self.shelves = shelves
        let own = AlbumGrouping.ownCovers(all, shelves: shelves)
        if all.contains(where: { ($0.ownCover == true) != own.contains($0.id) }) {
            markingCovers = true
            localSongs = AlbumGrouping.marked(localSongs, own: own)
            macSongs = AlbumGrouping.marked(macSongs, own: own)
            markingCovers = false
            shown = AlbumGrouping.marked(shown, own: own)
            byID = Dictionary(allSongs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        shelfIDs = shelves.reduce(into: [:]) { ids, entry in
            if let song = byID[entry.key] { ids[entry.key] = AlbumShelves.id(artist: song.albumOwner, shelf: entry.value) }
        }
        aloneIDs = AlbumShelves.aloneIDs(of: shown)
        artists = Self.artists(of: hidden.isEmpty ? shown : shown.filter { !hides($0) }, shelves: shelves, hints: trackHints)
        hiddenAlbums = hidden.hasAlbums ? hiddenAlbums(of: shown, shelves: shelves) : []
        playlistAlbums = (artists.flatMap(\.albums) + hiddenAlbums).filter { PlaylistSongs.isPlaylist($0.sourceLink) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        generation += 1
        // Another cover was picked for an album, here, on the Mac or on another device.
        if !transient {
            let changed = CoverPicks.changed(in: artists.flatMap(\.albums) + hiddenAlbums)
            if !changed.isEmpty { coversPicked?(changed) }
        }
        // The genres of new artists, for the Smart order's albums like the music played lately.
        guard !transient else { return }
        regrouped?()
        let names = artists.flatMap(\.albums).filter { !$0.untagged }.map(\.artist)
        Task { @MainActor in
            // Artists that came with a picture give their Singles and Live songs without cover art a cover.
            guard await ArtistGenres.shared.fill(names) > 0 else { return }
            self.picturesCame?()
        }
    }

    /// The albums of the songs that are hidden only because their album is, in the order that they were hidden, newest
    /// first. They are grouped as the shown songs are, so a hidden Singles or Live keeps its id and its songs.
    private func hiddenAlbums(of shown: [Song], shelves: [String: AlbumShelf]) -> [Album] {
        let others = hidden.withoutAlbums
        let songs = shown.filter { song in
            let shelf = shelfIDs[song.id]
            return (hidden.hides(album: song.albumID) || shelf.map(hidden.hides(album:)) == true) && !others.hides(song, shelf: shelf)
        }
        guard !songs.isEmpty else { return [] }
        let byID = Dictionary(Self.artists(of: songs, shelves: shelves, hints: trackHints).flatMap(\.albums).map { ($0.id, $0) },
                              uniquingKeysWith: { first, _ in first })
        return hidden.albumOrder.compactMap { byID[$0] }
    }

    /// A file of the Recordings folder in the iPhone's Muskey folder: a saved recording, or one that a sync brought
    /// from the Mac.
    nonisolated static func inRecordings(_ song: Song) -> Bool {
        guard case let .local(path) = song.source else { return false }
        return path.hasPrefix("Recordings/")
    }

    /// The Mac songs that have no copy in the iPhone's Muskey folder. A sync copies the Mac's Synced folder to the
    /// iPhone while the Mac keeps listing the same files, so without this every synced song shows twice in its album.
    /// The iPhone's copy is the one kept, since it plays without the Mac. Recents and the Queue still find the Mac's
    /// entry by its id, and the Mac's folders still list it.
    ///
    /// `synced` are the Synced folders in the Macs' listings, where the same place means the same song: a file written
    /// again on the iPhone, as the album of a recording that is saved again, differs from the Mac's until the next sync.
    nonisolated static func withoutCopies(_ macSongs: [Song], of localSongs: [Song], synced: [String: String] = [:]) -> [Song] {
        guard !localSongs.isEmpty, !macSongs.isEmpty else { return macSongs }
        let hashes = Set(localSongs.compactMap(\.contentHash))
        let files = Set(localSongs.compactMap(fileKey))
        let downloads = Set(localSongs.compactMap(DownloadSender.key))
        let places = synced.isEmpty ? [] : Set(localSongs.compactMap(\.source.path))
        return macSongs.filter { song in
            if case let .mac(macID, path) = song.source, let root = synced[macID], path.hasPrefix(root + "/"),
               places.contains(String(path.dropFirst(root.count + 1))) { return false }
            if let hash = song.contentHash, hashes.contains(hash) { return false }
            if let key = fileKey(song), files.contains(key) { return false }
            // The same download in the same album, whose tags changed on one side since.
            if let key = DownloadSender.key(of: song), downloads.contains(key) { return false }
            return true
        }
    }

    /// The playlist albums that can take all of the songs. The iPhone's songs fit in every playlist, since their copies
    /// are written here. A Mac's songs are copied by that Mac, so they fit in the playlists that it has, also when the
    /// iPhone lists its synced copy of the playlist. Songs of several places, and a stream, fit in none.
    nonisolated static func playlists(_ playlists: [Album], taking songs: [Song], macSongs: [Song]) -> [Album] {
        guard let first = songs.first else { return [] }
        if songs.allSatisfy(\.isLocal) { return playlists }
        guard case let .mac(macID, _) = first.source, songs.allSatisfy({ $0.macID == macID && !$0.isStream && !$0.isLocal }) else { return [] }
        let links = Set(macSongs.filter { $0.macID == macID }.compactMap(\.albumSourceLink))
        return playlists.filter { $0.sourceLink.map(links.contains) ?? false }
    }

    /// The same song by its download's page, or by its names and its length, for a copy whose file isn't on the iPhone.
    nonisolated static func sameSong(_ a: Song, _ b: Song) -> Bool {
        if let link = a.sourceLink, link == b.sourceLink { return true }
        return abs(a.duration - b.duration) < 1 && AlbumNames.matchKey(a.title, artist: a.artist) == AlbumNames.matchKey(b.title, artist: b.artist)
    }

    /// The iPhone's copies of the Mac's songs with the date that the Mac's copy came to the Mac, when that is earlier. A
    /// sync writes every file that the Mac had on the day of the sync, and Recently added would otherwise list all of
    /// them as added that day.
    nonisolated static func withArrivals(_ localSongs: [Song], from macSongs: [Song]) -> [Song] {
        guard !localSongs.isEmpty, !macSongs.isEmpty else { return localSongs }
        var byHash: [String: Date] = [:], byFile: [String: Date] = [:]
        for song in macSongs {
            guard let added = song.added else { continue }
            if let hash = song.contentHash { byHash[hash] = min(byHash[hash] ?? added, added) }
            if let key = fileKey(song) { byFile[key] = min(byFile[key] ?? added, added) }
        }
        guard !byHash.isEmpty || !byFile.isEmpty else { return localSongs }
        return localSongs.map { song in
            guard let mac = song.contentHash.flatMap({ byHash[$0] }) ?? fileKey(song).flatMap({ byFile[$0] }),
                  mac < song.added ?? .distantFuture else { return song }
            var song = song
            song.added = mac
            return song
        }
    }

    /// The file name and size of a song, which match between a Mac song and its synced copy while the Mac hasn't
    /// hashed the file yet.
    private nonisolated static func fileKey(_ song: Song) -> String? {
        guard song.size > 0, let path = song.source.path else { return nil }
        return "\((path as NSString).lastPathComponent)\u{1F}\(song.size)"
    }

    /// The albums of the songs under their artists (AlbumGrouping).
    static func artists(of songs: [Song], shelves: [String: AlbumShelf] = [:],
                        hints: [String: [String: Int]] = [:]) -> [(name: String, albums: [Album])] {
        AlbumGrouping.artists(of: songs, shelves: shelves, hints: hints) { AlbumNames.matchKey($0.title, artist: $0.artist) }
    }

    /// The album was hidden as an album.
    func isHidden(_ album: Album) -> Bool { hidden.hides(album: album.id) }

    /// An album of the songs face, or a hidden one.
    func album(id: String) -> Album? {
        artists.lazy.flatMap(\.albums).first { $0.id == id } ?? hiddenAlbums.first { $0.id == id }
    }

    /// Songs of an artist, album by album, in track order.
    func songs(ofArtist name: String) -> [Song] { artists.first { $0.name == name }?.albums.flatMap(\.songs) ?? [] }

    func addRecent(_ song: Song) {
        recentIDs.removeAll { $0 == song.id }
        recentIDs.insert(song.id, at: 0)
        if recentIDs.count > 50 { recentIDs.removeLast(recentIDs.count - 50) }
        let id = albumID(of: song), now = Date()
        albumPlays[id, default: 0] += 1
        albumPlayTimes[id] = [recentPlays(albumPlayTimes[id], now: now) + 1, now.timeIntervalSince1970]
    }

    private func recentPlays(_ time: [Double]?, now: Date) -> Double {
        guard let time, time.count == 2 else { return 0 }
        return SmartOrder.decayed(time[0], since: Date(timeIntervalSince1970: time[1]), now: now)
    }

    /// What the Smart order knows about an album: its plays, its plays of lately, when it played last and when its
    /// newest song came to the library.
    func smartSignals(of album: Album, now: Date) -> SmartOrder.Signals {
        let time = albumPlayTimes[album.id]
        return SmartOrder.Signals(plays: plays(of: album), recentPlays: recentPlays(time, now: now),
                                  lastPlayed: time.flatMap { $0.count == 2 ? Date(timeIntervalSince1970: $0[1]) : nil },
                                  arrived: album.songs.compactMap(\.added).max(), artist: album.artist,
                                  genres: album.untagged ? [] : ArtistGenres.shared.genres(of: album.artist))
    }

    /// When the newest song of an album came to the library, for Recently added.
    nonisolated static func arrival(of album: Album) -> Date { album.arrival }

    /// When the album was put on the top shelf, or nil while it isn't there. A saved recording's album is there from the
    /// time it was saved, until it is taken off.
    func shelved(_ album: Album) -> Double? {
        if shelfMarks.top[album.id] != nil || lowered(album) != nil { return shelfMarks.topTime(of: album.id) }
        return album.session ? album.sessionDate.timeIntervalSince1970 : nil
    }

    /// When the album was put on the bottom shelf, or nil while it isn't there.
    func lowered(_ album: Album) -> Double? { shelfMarks.bottomTime(of: album.id) }

    /// Puts an album on the top shelf, newest next to the albums, or takes it off.
    func setShelved(_ album: Album, _ on: Bool) {
        guard (shelved(album) != nil) != on else { return }
        shelfMarks.setTop(album.id, on, title: album.title, artist: album.untagged ? nil : album.artist)
        shelfMarked?()
    }

    /// Puts an album on the bottom shelf, newest next to the albums, or takes it off.
    func setLowered(_ album: Album, _ on: Bool) {
        guard (lowered(album) != nil) != on else { return }
        let title = album.title, artist = album.untagged ? nil : album.artist
        var marks = shelfMarks
        // A saved recording's album is on the top shelf without a change of its own, and stays off it from here on.
        if on, album.session { marks.setTop(album.id, false, title: title, artist: artist) }
        marks.setBottom(album.id, on, title: title, artist: artist)
        shelfMarks = marks
        shelfMarked?()
    }

    /// The lists that the Mac gets: the albums put on a shelf or hidden here, and the albums of the recordings
    /// saved here, which stand on the top shelf from the time they were saved until they are taken off.
    func sharedShelfMarks() -> ShelfMarks {
        var marks = shelfMarks
        for album in artists.lazy.flatMap(\.albums) where album.session && marks.top[album.id] == nil {
            marks.setTop(album.id, true, at: album.sessionDate.timeIntervalSince1970, title: album.title, artist: album.artist)
        }
        return marks
    }

    /// The lists kept on this device, or for a first launch with shared lists, the top shelf and the hidden albums of
    /// Settings > Hidden that it kept before. The time of a change made before isn't known, so any change made on
    /// another device since wins over it.
    private static func storedShelfMarks(_ defaults: UserDefaults = .standard) -> ShelfMarks {
        if let data = defaults.data(forKey: shelfMarksKey), let marks = try? JSONDecoder().decode(ShelfMarks.self, from: data) { return marks }
        let top = defaults.dictionary(forKey: "topShelf") as? [String: Double] ?? [:]
        let items = defaults.data(forKey: "hidden").flatMap { try? JSONDecoder().decode([HiddenItem].self, from: $0) } ?? []
        let hidden = items.filter { $0.kind == .album }.map { (id: $0.key, title: Optional($0.name), artist: $0.detail) }
        let marks = ShelfMarks.migrated(top: top, hiddenInOrder: hidden)
        defaults.set(try? JSONEncoder().encode(marks), forKey: shelfMarksKey)
        return marks
    }

    /// The albums of the top shelf in the order that they were put there, the other albums in the library's order, and the
    /// albums of the bottom shelf, newest first, so the newest of each shelf stands next to the other albums.
    func onShelves(_ albums: [Album]) -> (shelf: [Album], albums: [Album], bottom: [Album]) {
        var shelf: [(album: Album, time: Double)] = [], bottom = shelf, rest: [Album] = []
        for album in albums {
            if let time = shelved(album) {
                shelf.append((album, time))
            } else if let time = lowered(album) {
                bottom.append((album, time))
            } else {
                rest.append(album)
            }
        }
        return (shelf.sorted { $0.time < $1.time }.map(\.album), rest, bottom.sorted { $0.time > $1.time }.map(\.album))
    }

    /// How often an album played: its counted plays, and at least one for an album with a song in Recents, which
    /// covers the plays from before the count.
    func plays(of album: Album) -> Int {
        let counted = albumPlays[album.id] ?? 0
        if counted > 0 { return counted }
        return recents.contains { albumID(of: $0) == album.id } ? 1 : 0
    }

    func enqueue(_ songs: [Song]) { queueIDs.append(contentsOf: songs.map(\.id)) }

    /// The iPhone's Muskey folder: On My iPhone › Muskey.
    static var folder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    nonisolated static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf", "alac", "mp4", "m4v", "mov", "ogg", "opus"]

    /// Lists the audio files of the Muskey folder with their tags. The songs of the last scan show at once from an index
    /// in Caches, and only the files that are new or changed since are read again, away from the main thread.
    func scanLocal() async {
        scanning = true
        let started = Date()
        scansStarted += 1
        let turn = scansStarted
        defer { scanning = false }
        let root = Self.folder
        let previous: [String: ScannedFile]
        if let index {
            previous = index
        } else {
            previous = await Task.detached(priority: .userInitiated) { Self.loadIndex() }.value
            if localSongs.isEmpty, !previous.isEmpty {
                localSongs = SongAnalysisStore.shared.apply(to: Self.songs(in: previous))
                libraryLog.info("Library: \(self.localSongs.count) songs from the index in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            }
        }
        let (scanned, read) = await Task.detached(priority: .userInitiated) { await Self.scan(root, previous: previous) }.value
        // A scan that started later has listed the folder already, and this list is older: songs that moved in between
        // would show at the places that they left.
        guard turn > scanApplied else { return }
        scanApplied = turn
        index = scanned
        let songs = SongAnalysisStore.shared.apply(to: Self.songs(in: scanned))
        let retags = Self.retags(from: previous.values.map(\.song), to: songs)
        if songs != localSongs.map(\.withAlbumCover) { localSongs = songs }
        if !retags.isEmpty { retagged?(retags) }
        // The artists of the songs tell the artist of a downloaded video apart from its channel.
        AlbumNames.rememberArtists(songs.map(\.artist))
        if scanned != previous { Task.detached(priority: .utility) { Self.saveIndex(scanned) } }
        libraryLog.info("Library: \(self.localSongs.count) songs in \(Int(Date().timeIntervalSince(started) * 1000)) ms, \(read) files read")
        DownloadSender.shared.sendSoon()
        folderScanned?()
    }

    /// The songs that are the same audio at the same place with another content hash: a Mac or another device wrote
    /// their tags. The key shifts, the stems and everything else that is kept by the hash go with them.
    nonisolated static func retags(from old: [Song], to new: [Song]) -> [(old: Song, new: Song)] {
        guard !old.isEmpty, !new.isEmpty else { return [] }
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return new.compactMap { song in
            guard let was = before[song.id], let hash = song.contentHash, let old = was.contentHash, hash != old,
                  was.duration > 0, abs(was.duration - song.duration) < 0.05 else { return nil }
            return (was, song)
        }
    }

    /// The Mac's songs as its last listing gives them. A song that the iPhone has its own copy of keeps what is kept by
    /// its old hash for that copy, which the next sync replaces.
    func listed(_ songs: [Song]) {
        guard macSongs.map(\.withAlbumCover) != songs else { return }
        let own = Set(localSongs.compactMap(\.contentHash))
        let retags = Self.retags(from: macSongs, to: songs).filter { !own.contains($0.old.contentHash ?? "") }
        macSongs = songs
        if !retags.isEmpty { retagged?(retags) }
    }

    /// What a scan read from one file. A file with the same size and modification date isn't read again.
    struct ScannedFile: Codable, Equatable, Sendable {
        var size: Int64
        var modified: Double
        var song: Song
        /// How the song sounds, as Analyze keeps it in the file's tags. It stays out of `song`, since it is long.
        var sound: String?
    }

    /// The measure in the tags of the iPhone's file at `path`, inside the Muskey folder.
    func fileSound(_ path: String) -> String? { index?[path]?.sound }

    /// The fifth index. The first one was written before the track and disc numbers of M4A files were read, so every
    /// song in it has track 0 and its albums are in the order of their titles. The second one was written before the
    /// links that songs were downloaded from were read, the third one before the album artist was read, and the fourth
    /// one before how the songs sound was read.
    private nonisolated static var indexURL: URL { cache("library-index-5.json") }
    /// The older ones, the newest first.
    private nonisolated static var olderIndexURLs: [URL] {
        ["library-index-4.json", "library-index-3.json", "library-index-2.json", "library-index.json"].map(cache)
    }

    private nonisolated static func cache(_ name: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
    }

    private nonisolated static func loadIndex() -> [String: ScannedFile] {
        let decode = { (url: URL) in (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: ScannedFile].self, from: $0) } }
        if let index = decode(indexURL) { return index }
        // The songs of an older index show at once, and with no date that matches, every file is read again.
        guard var index = olderIndexURLs.lazy.compactMap(decode).first else { return [:] }
        for rel in index.keys { index[rel]?.modified = -1 }
        return index
    }

    private nonisolated static func saveIndex(_ index: [String: ScannedFile]) {
        try? JSONEncoder().encode(index).write(to: indexURL, options: .atomic)
        for url in olderIndexURLs { try? FileManager.default.removeItem(at: url) }
    }

    /// The songs in the order of their paths, so the list doesn't change order between scans.
    private nonisolated static func songs(in index: [String: ScannedFile]) -> [Song] {
        index.sorted { $0.key < $1.key }.map(\.value.song)
    }

    /// Lists the folder and reads the tags of new and changed files, four at a time. Returns the new index and how many
    /// files were read.
    nonisolated static func scan(_ root: URL, previous: [String: ScannedFile]) async -> ([String: ScannedFile], Int) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .creationDateKey]
        let rootPath = root.standardizedFileURL.path
        var scanned: [String: ScannedFile] = [:]
        var changed: [(file: URL, rel: String, size: Int64, modified: Double)] = []
        // When each file came to the folder, for the Smart order. It changes without a new modification date.
        var created: [String: Date] = [:]
        // Hidden files are left out: the Trash, where the folder sync puts the songs it replaces or removes, and songs
        // that are still being written under a hidden name.
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? []
        for file in files where audioExtensions.contains(file.pathExtension.lowercased()) {
            let values = try? file.resourceValues(forKeys: keys)
            guard values?.isRegularFile != false else { continue }
            let rel = String(file.standardizedFileURL.path.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            // The backups of a Replace are copies of songs that the library lists already.
            if rel.hasPrefix(LocalFolder.backupsName + "/") { continue }
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            created[rel] = values?.creationDate
            if let known = previous[rel], known.size == size, known.modified == modified {
                scanned[rel] = known
            } else {
                changed.append((file, rel, size, modified))
            }
        }
        await withTaskGroup(of: (String, ScannedFile).self) { group in
            var next = changed.makeIterator()
            func add() {
                guard let item = next.next() else { return }
                group.addTask {
                    let (song, sound) = await readFile(item.file, id: "local:" + item.rel, source: .local(path: item.rel))
                    return (item.rel, ScannedFile(size: item.size, modified: item.modified, song: song, sound: sound))
                }
            }
            for _ in 0 ..< 4 { add() }
            while let (rel, file) = await group.next() {
                scanned[rel] = file
                add()
            }
        }
        for (rel, date) in created { scanned[rel]?.song.added = date }
        return (scanned, changed.count)
    }

    nonisolated static func readTags(_ file: URL, id: String, source: SongSource) async -> Song {
        await readFile(file, id: id, source: source).song
    }

    private nonisolated static func readFile(_ file: URL, id: String, source: SongSource) async -> (song: Song, sound: String?) {
        let asset = AVURLAsset(url: file)
        var title = file.deletingPathExtension().lastPathComponent
        var artist = "", album = ""
        var track = 0
        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey else { continue }
                let value = try? await item.load(.stringValue)
                switch key {
                case .commonKeyTitle: if let v = value, !v.isEmpty { title = v }
                case .commonKeyArtist: artist = value ?? ""
                case .commonKeyAlbumName: album = value ?? ""
                default: break
                }
            }
        }
        var disc = 1
        var fromMuskey = false
        let all = (try? await asset.load(.metadata)) ?? []
        // A FLAC's Vorbis comments are only among the items of `metadata`, since its common metadata is empty.
        for item in all where item.identifier?.rawValue.hasPrefix("vorb/") == true {
            guard let field = item.identifier?.rawValue.dropFirst(5).uppercased(), let value = try? await item.load(.stringValue),
                  !value.isEmpty else { continue }
            switch field {
            case "TITLE": if title == file.deletingPathExtension().lastPathComponent { title = value }
            case "ARTIST": if artist.isEmpty { artist = value }
            case "ALBUM": if album.isEmpty { album = value }
            default: break
            }
        }
        let links = await SourceLinks.read(all)
        let mark = await TagEdit.shelfMark(all)
        let covers = await TagEdit.coverMarks(all)
        let albumArtist = await TagEdit.albumArtist(all)
        let session = await TagEdit.session(all)
        let timing = await TagEdit.lyricsTiming(all)
        // What Analyze saved in the file, here or on a Mac, or what another app wrote.
        let analysis = await AnalysisTags.read(all)
        do {
            for item in all {
                guard let identifier = item.identifier else { continue }
                if identifier == .iTunesMetadataEncodingTool || identifier == .id3MetadataEncodedWith {
                    fromMuskey = (try? await item.load(.stringValue))?.hasPrefix(AlbumNames.encoder) == true
                    continue
                }
                let isTrack = identifier == .iTunesMetadataTrackNumber || identifier == .id3MetadataTrackNumber || identifier.rawValue.uppercased() == "VORB/TRACKNUMBER"
                let isDisc = identifier == .iTunesMetadataDiscNumber || identifier == .id3MetadataPartOfASet || identifier.rawValue.uppercased() == "VORB/DISCNUMBER"
                guard isTrack || isDisc else { continue }
                var number = 0
                if identifier.rawValue.hasPrefix("itsk"), let data = try? await item.load(.dataValue), data.count >= 4 {
                    // An M4A keeps the number and the count as big-endian 16-bit values after two bytes of padding, as
                    // raw data that AVFoundation gives neither as a number nor as text.
                    number = Int(data[data.startIndex + 2]) << 8 | Int(data[data.startIndex + 3])
                } else if let n = try? await item.load(.numberValue) {
                    number = n.intValue
                } else if let text = try? await item.load(.stringValue) {
                    number = Int(text.split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
                }
                if isTrack { track = number } else { disc = max(1, number) }
            }
        }
        let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0 ?? 0) } ?? 0
        let folderName = file.deletingLastPathComponent().lastPathComponent
        let song = Song(id: id, source: source, title: title,
                    artist: artist.isEmpty ? (folderName == "Documents" ? "iPhone" : folderName) : artist,
                    album: album.isEmpty ? (folderName == "Documents" ? "iPhone" : folderName) : album,
                    trackNumber: track, discNumber: disc, duration: duration.isFinite ? duration : 0, size: size,
                    contentHash: ContentHash.of(file), untagged: artist.isEmpty, albumFromFolder: !artist.isEmpty && album.isEmpty,
                    downloadedAlone: fromMuskey && track == 0, sourceLink: links.song, albumSourceLink: links.album, shelfMark: mark,
                    albumCover: covers.album ? true : nil, shelfCover: covers.shelf ? true : nil, albumPicture: covers.picture, session: session,
                    albumArtist: artist.isEmpty ? nil : albumArtist, lyricsTiming: timing)
            .with(analysis)
        return (song, analysis.sound?.text)
    }
}

/// The song that plays and every change made to it. The UI and CarPlay call only this.
@MainActor @Observable
final class Player {
    private(set) var song: Song?
    private(set) var context: PlaybackContext = .single
    /// The order of a shuffled album, artist or folder (`SmartShuffle`), by song id, or nil when it plays in order.
    private(set) var shuffleOrder: [String]?
    /// The songs of the preset that plays, by id, in the order that they play.
    private(set) var presetSongs: [String] = []
    /// When Dislike last went on to another song.
    @ObservationIgnored var excludedAt: Date?
    /// The queue that the next `begin` of a preset takes.
    private var pendingPreset: [String]?
    /// The order that the next `begin` takes, from `shuffle`.
    private var pendingShuffle: [String]?
    /// Save order writes the shuffled order into the album's songs, or the last write of it failed.
    private(set) var orderSave: OrderSave = .idle
    enum OrderSave { case idle, saving, failed }
    private(set) var isPlaying = false
    private(set) var time: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var semitones = 0
    private(set) var speed: Double = 1
    /// A long press on Vocals: once the stems are separated, the song fades out and starts from its beginning instead
    /// of from the moment that played when the vocals were turned off.
    private(set) var restartsFromBeginning = false
    /// The detected BPM halved or doubled in the tempo's menu, for a song whose tempo was read at the wrong octave. It
    /// changes only the number shown, never the tempo that plays.
    private(set) var bpmScale: Double = 1
    private(set) var volumes: [Stem: Float] = Dictionary(uniqueKeysWithValues: Stem.allCases.map { ($0, 1) })
    /// The instruments of the instruments row: the live stems, or the stems of the Mac's accurate separation that are
    /// heard in the song while it plays from them. The volumes of the others stay at 100%.
    private(set) var shownStems: [Stem] = Stem.displayOrder
    /// Lock Key: the key that every next song is moved to, from the key heard when it was turned on and from every
    /// change of the key after that. Nil while Lock Key is off.
    private(set) var keptKey: MusicKey?
    /// Lock Tempo: the speed that every next song plays at. Nil while Lock Tempo is off.
    private(set) var keptSpeed: Double?
    /// Lock Instruments: the volumes that every next song plays with. Nil while Lock Instruments is off.
    private(set) var keptVolumes: [Stem: Float]?
    /// The song that plays waits for its key, which moves it to the kept key once it is known.
    private(set) var keyPending = false
    /// What the song that plays got from Lock Key, Lock Tempo and Lock Instruments rather than from a person. Its memory
    /// keeps what it had for these, so a kept change is never saved as the song's own.
    @ObservationIgnored private var fromKeep: Set<KeptChange> = []
    enum KeptChange { case key, tempo, instruments }
    private(set) var stemsState: StemsState = .none
    /// This device separates the song's instruments (a Mac can at the same time, as a backup).
    private(set) var separatingHere = false
    /// How far a Mac got with separating the song's instruments for the iPhone, from 0 to 1, while the iPhone has no
    /// stems of its own. It shows as `stemsState`'s progress.
    private(set) var macStems: Double?
    /// How far the download of the Instruments model got, from 0 to 1, while it downloads for the first separation on
    /// this device. It shows as `stemsState`'s progress, as a Mac's does.
    private(set) var modelDownload: Double?
    /// The song's separation began with the download of the Instruments model, which fills the first part of its
    /// progress, so that the ring keeps going forward when the separation starts after it.
    private var startedWithDownload = false
    private static let downloadShare = 0.25
    /// How far the separation got toward the moment that the changed instruments are heard, from 0 to 1, while the
    /// instruments are separated: the stems that the restart waits for, or a Mac's progress when it gets there first.
    private(set) var separationProgress: Double?
    /// The stems state, with the progress toward the moment that the instruments are heard, as the buttons show it.
    var shownStemsState: StemsState {
        if case .separating = stemsState, let separationProgress { return .separating(progress: separationProgress) }
        return stemsState
    }
    private(set) var loop: ClosedRange<TimeInterval>?
    var repeatSong = false { didSet { if repeatSong != oldValue { updateUpcoming(now: true) } } }
    /// The song queued in the engine to follow this one with no gap, with the list that it plays from.
    @ObservationIgnored private var queuedNext: (song: Song, context: PlaybackContext, next: UpcomingSong)?
    @ObservationIgnored private var upcomingCheckedAt = Date.distantPast
    /// From the start is fading the song out or holding it silent at its start, before it plays again.
    private(set) var startingOver = false
    @ObservationIgnored private var startOverTask: Task<Void, Never>?
    /// The song is streaming from the Mac (not yet switched to a downloaded copy).
    private(set) var streaming = false
    /// Where the song that plays on the Mac is heard while it streams; with `.mac` the iPhone only sends changes.
    var streamOutput: MacOutput?
    /// What the app is doing before the song plays: "Copying", "Downloading" with progress, or a failure.
    private(set) var activity: Activity?

    struct Activity: Equatable {
        var title: String
        var progress: Double?
        var failed = false
    }

    var engine: AudioEngine
    let library: Library
    let memory: SongMemoryStore
    weak var model: AppModel?
    /// The file that the tour's player plays its song from. The tour's player leaves no trace: no Recents, no Queue, no
    /// memory of the song, no Voice range detection, no lyrics search and no separation of its own, and its song plays
    /// again from the start when it ends.
    var demoFile: URL?
    /// Files of the tour's other songs, by the song's id. A song without one plays `demoFile`.
    var demoFiles: [String: URL] = [:]
    /// The tour's song that plays when another one ends, by the id of the song that ended. A song without one plays
    /// again from the start.
    var demoNext: [String: Song] = [:]
    /// The tour's song loads without playing, for the first card, which shows it still.
    var demoHolds = false
    private var demo: Bool { demoFile != nil }
    private var saveTask: Task<Void, Never>?
    private var ticker: Task<Void, Never>?

    init(engine: AudioEngine, library: Library, memory: SongMemoryStore) {
        self.engine = engine
        self.library = library
        self.memory = memory
        // A stream from the Mac ends with the Mac's song, which `refresh` sees.
        self.engine.onEnd = { [weak self] in if self?.streaming == false { self?.songEnded() } }
        self.engine.onChange = { [weak self] in self?.refresh() }
        self.engine.onAdvance = { [weak self] in self?.advanced() }
    }

    /// The detected key moved by the shift, if the key is known.
    var shiftedKey: MusicKey? { song?.key.flatMap(MusicKey.init)?.transposed(semitones) }
    var originalKey: MusicKey? { song?.key.flatMap(MusicKey.init) }

    // MARK: Playing

    func play(_ song: Song, context: PlaybackContext) async {
        let remembered = begin(song, context: context)
        do {
            if let demoFile {
                duration = try await engine.load(demoFiles[song.id] ?? demoFile)
                streaming = false
            } else {
                try await model?.open(song, on: self)
            }
        } catch {
            // A Mac that doesn't answer is named as the reason, and so is a TV that wasn't found; another failure shows the
            // song, and Retry plays it again.
            let title = (error as? TVOutput.Failure)?.errorDescription ?? (Self.unreachable(error) ? "Not reachable" : song.title)
            activity = Activity(title: title, progress: nil, failed: true)
            return
        }
        await opened(song, remembered: remembered)
    }

    /// The song becomes the player's song, with its memory and the kept key, tempo and instruments, before it loads.
    private func begin(_ song: Song, context: PlaybackContext) -> SongMemory {
        endStartingOver()
        // A song queued for the song before would follow this one if its load failed.
        if queuedNext != nil {
            queuedNext = nil
            engine.queueNext(nil)
        }
        // A failure left by an earlier song would read as this one's, from the songs face, the car or Next alike.
        if activity?.failed == true { activity = nil }
        // Another album, artist or folder starts without the songs queued before it, which would otherwise take over as
        // soon as its first song ends. The next song of the same album keeps the Queue.
        if !demo, context.startsAfresh, context != self.context, !library.queueIDs.isEmpty { library.queueIDs = [] }
        // A song played from further down the Queue skips the songs before it, which leave the Queue.
        if !demo, context == .queue, let i = library.queueIDs.firstIndex(of: song.id), i > 0 { dropQueue(before: i) }
        // A shuffle lasts while its list plays, and another list starts in order.
        if let order = pendingShuffle {
            shuffleOrder = order
            pendingShuffle = nil
        } else if context != self.context || !context.startsAfresh {
            shuffleOrder = nil
        }
        if shuffleOrder == nil { orderSave = .idle }
        if case .preset = context, let songs = pendingPreset { presetSongs = songs }
        pendingPreset = nil
        self.song = song
        self.context = context
        if !demo {
            model?.voice.songChanged(song)
            model?.accurate.refresh(for: song)
            library.addRecent(song)
        }
        loop = nil
        restartsFromBeginning = false
        model?.stopMacStems()
        macStems = nil
        startedWithDownload = modelDownload != nil
        stemsState = .none
        let remembered = demo ? SongMemory() : memory[song] ?? SongMemory()
        semitones = remembered.semitones
        speed = remembered.speed
        bpmScale = remembered.bpmScale ?? 1
        volumes = Dictionary(uniqueKeysWithValues: Stem.allCases.map { ($0, remembered.volumes[$0.rawValue] ?? 1) })
        if !demo { applyKept(to: song) }
        return remembered
    }

    /// The song is loaded: its key, tempo and instruments go to the engine, which plays it. A song that followed the one
    /// before it with no gap plays already.
    private func opened(_ song: Song, remembered: SongMemory, followed: Bool = false) async {
        // The stems of the Mac's accurate separation, kept for the song, play in place of the live ones.
        if !demo, !streaming, model?.useAccurateStems(for: song, on: self) == true { stemsState = engine.stemsState }
        show(streaming ? Stem.displayOrder : engine.accurateStems ?? Stem.displayOrder, arriving: false)
        if streaming {
            await model?.startedOnMac(song, remembered: memory[song], on: self)
        } else {
            engine.setSemitones(Double(semitones))
            engine.setSpeed(speed)
            engine.setLevel(levelGain(for: song, context: context))
            // An album in order gets one level for all of its songs, once each of them is measured.
            if !demo {
                var album = false
                if case .album = context, shuffleOrder == nil { album = true }
                model?.measureLoudnessIfNeeded([song] + (album ? contextSongs : []))
            }
            if volumes.values.contains(where: { abs($0 - 1) > 0.001 }) {
                separateStems()
                engine.setStemVolumes(volumes)
            }
            if !(demo && demoHolds), !followed { engine.play() }
        }
        startTicker()
        refresh()
    }

    /// The Mac's key and tempo for a song that the iPhone has no changes for. A kept key or tempo wins over the Mac's.
    func adoptRemote(semitones: Int, speed: Double) {
        if keptKey == nil { self.semitones = max(-12, min(12, semitones)) }
        if keptSpeed == nil { self.speed = (max(0.5, min(1.5, speed)) * 100).rounded() / 100 }
    }

    /// The key, the tempo, the loop and the instruments that the Siri Remote changed on the Apple TV that plays the
    /// song, with the locks that it turned on or off. The TV plays them already, so nothing is sent back.
    func adoptTV(_ changes: TVHandoff.Changes, locks: TVHandoff.Locks?) {
        semitones = max(-12, min(12, changes.semitones))
        speed = (max(0.5, min(1.5, changes.speed)) * 100).rounded() / 100
        for stem in Stem.allCases {
            volumes[stem] = changes.volumes.indices.contains(stem.rawValue) ? max(0, min(1.5, changes.volumes[stem.rawValue])) : 1
        }
        loop = changes.loopRange
        keyPending = false
        fromKeep = []
        let locks = locks ?? TVHandoff.Locks(key: keepKey, tempo: keepTempo, instruments: keepInstruments)
        keptKey = locks.key ? shiftedKey ?? keptKey : nil
        keptSpeed = locks.tempo ? speed : nil
        keptVolumes = locks.instruments ? volumes : nil
        remember()
    }

    // MARK: Keep

    var keepKey: Bool { keptKey != nil }
    var keepTempo: Bool { keptSpeed != nil }
    var keepInstruments: Bool { keptVolumes != nil }
    /// Lock Key shows while the song plays in another key than its own, once that key is known, and while it is on,
    /// so it can be turned off, also on a song that waits for its key.
    var canKeepKey: Bool { keptKey != nil || (semitones != 0 && shiftedKey != nil) }

    /// Lock Key on the key row: the next songs are moved to the key that plays now.
    func toggleKeepKey() {
        if keptKey != nil {
            keptKey = nil
            keyPending = false
        } else {
            keptKey = shiftedKey
        }
    }

    /// Lock Tempo in the Tempo section: the next songs play at the tempo that plays now.
    func toggleKeepTempo() { keptSpeed = keptSpeed == nil ? speed : nil }

    /// Lock Instruments in the Instruments section: the next songs play with the instruments as they play now.
    func toggleKeepInstruments() { keptVolumes = keptVolumes == nil ? volumes : nil }

    /// The kept key, tempo and instruments for a song that starts: they win over the song's memory, which keeps what it
    /// had. A song whose key isn't known yet plays in its own key until its key is found.
    private func applyKept(to song: Song) {
        fromKeep = []
        keyPending = false
        if let keptSpeed {
            speed = keptSpeed
            fromKeep.insert(.tempo)
        }
        if let keptVolumes {
            volumes = keptVolumes
            fromKeep.insert(.instruments)
        }
        if let keptKey {
            fromKeep.insert(.key)
            if let key = song.key.flatMap(MusicKey.init) {
                semitones = key.shift(to: keptKey)
            } else {
                semitones = 0
                keyPending = true
            }
        }
    }

    /// The key of the song that plays was found, by the analysis or by the Mac that plays it: a song that waits for it
    /// moves to the kept key.
    func keyFound(_ key: MusicKey) {
        guard keyPending, let keptKey else { return }
        keyPending = false
        semitones = key.shift(to: keptKey)
        if streaming { model?.sendToMac(.semitones(semitones)) } else { engine.setSemitones(Double(semitones)) }
    }

    /// Retry on the activity pill. A song whose Mac doesn't answer asks the Mac first, which the play itself doesn't,
    /// and shows Connecting while it waits for the answer.
    func retry() async {
        guard let song else { return }
        setActivity(nil)
        if let model, !model.canPlay(song), let mac = model.mac, let info = mac.mac(id: song.macID) {
            setActivity(.init(title: "Connecting", progress: nil))
            _ = await mac.check(info)
            model.macsChanged()
            guard self.song?.id == song.id else { return }
            setActivity(nil)
        }
        await play(song, context: context)
    }

    /// The error says that a Mac doesn't answer: the probe found no address, or a request to it failed on the network.
    static func unreachable(_ error: Error) -> Bool {
        if case MacLink.Failure.unreachable = error { return true }
        return error is URLError
    }

    /// Called by `AppModel.open` while it prepares the song.
    func setActivity(_ activity: Activity?) { self.activity = activity }
    func setStreaming(_ streaming: Bool) { self.streaming = streaming }
    func setDuration(_ duration: TimeInterval) { self.duration = duration }
    /// The song that plays got new tags, and maybe a new file name: it plays on under its new id, and an album that
    /// plays follows it to the album's new id.
    func retagged(from old: Song, to new: Song) {
        guard song?.id == old.id else { return }
        song = new
        if case let .album(id) = context, id == old.albumID, old.albumID != new.albumID { context = .album(id: new.albumID) }
        model?.voice.songChanged(new)
    }

    /// The song that plays got a key or a tempo from the analyzer.
    func songChanged(_ song: Song) {
        guard self.song?.id == song.id else { return }
        let louder = self.song?.loudness != song.loudness
        self.song = song
        if let key = song.key.flatMap(MusicKey.init) { keyFound(key) }
        if louder { refreshLevel() }
    }

    func togglePlay() {
        guard song != nil else { return }
        // A tap while From the start fades the song out keeps it playing where it is.
        if startingOver {
            stopStartingOver()
            return
        }
        if streaming {
            model?.sendToMac(isPlaying ? .pause : .play)
            return
        }
        engine.isPlaying ? engine.pause() : engine.play()
        refresh()
    }

    /// Pauses the song, also while From the start fades it out, where `togglePlay` keeps it playing. The recording
    /// screen opens over a silent player, so the microphone doesn't hear the song.
    func pause() {
        guard song != nil else { return }
        endStartingOver()
        if streaming {
            if isPlaying { model?.sendToMac(.pause) }
            return
        }
        if engine.isPlaying { engine.pause() }
        refresh()
    }

    /// Plays the song on after a pause. A song of the Mac may not have reported its pause yet.
    func playOn() {
        guard song != nil else { return }
        if streaming { model?.sendToMac(.play) } else if !engine.isPlaying { engine.play() }
        refresh()
    }

    func seek(to time: TimeInterval) {
        if streaming {
            model?.sendToMac(.seek(max(0, duration > 0 ? min(time, duration) : time)))
            return
        }
        engine.seek(to: max(0, min(time, duration)))
        refresh()
    }

    func skip(_ seconds: TimeInterval) { seek(to: (streaming ? time : engine.currentTime) + seconds) }

    /// Starts the song over calmly (double tap on the middle of the record, VoiceOver's and CarPlay's From the start):
    /// the song fades out over 2 seconds, moves to its start while silent, and plays from there at the third second.
    /// A second call, or a tap on the record, stops it.
    func fromTheStart() {
        guard song != nil else { return }
        if startingOver {
            stopStartingOver()
            return
        }
        restart(at: 0)
    }

    /// Fades the song out and starts it again from `target`, as From the start does from 0. A paused song only moves
    /// there.
    private func restart(at target: TimeInterval) {
        startOverTask?.cancel()
        startingOver = true
        startOverTask = Task { [weak self] in
            await self?.startOver(at: target)
        }
    }

    private func startOver(at target: TimeInterval = 0) async {
        let fade = 2.0
        if streaming {
            // The Mac's player fades its own pause, so the iPhone only waits through the fade and the silent second.
            if isPlaying {
                model?.sendToMac(.pause)
                try? await Task.sleep(for: .seconds(fade))
                guard !Task.isCancelled else { return }
                model?.sendToMac(.seek(0))
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
            } else {
                model?.sendToMac(.seek(0))
            }
            model?.sendToMac(.play)
        } else if engine.isPlaying {
            let steps = 40
            for step in 1 ... steps {
                try? await Task.sleep(for: .seconds(fade / Double(steps)))
                guard !Task.isCancelled else { return }
                // Squared, so the fade sounds even to the ear instead of hanging loud and dropping at the end.
                let left = 1 - Float(step) / Float(steps)
                engine.setOutputVolume(left * left)
            }
            engine.pauseAtOnce()
            engine.seek(to: target)
            engine.setOutputVolume(1)
            refresh()
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            engine.play()
        } else if target == 0 {
            // Paused, there is nothing to fade: the song starts from its beginning at once.
            engine.seek(to: 0)
            engine.play()
        } else {
            // Stems that arrive while paused move the song back to where they were asked for, and it stays paused.
            engine.seek(to: target)
        }
        startingOver = false
        startOverTask = nil
        refresh()
    }

    /// Stops From the start halfway: the volume comes back, and a song that already waits silent at its start plays.
    func stopStartingOver() {
        guard startingOver else { return }
        endStartingOver()
        if streaming {
            model?.sendToMac(.play)
            return
        }
        // A restart for the stems that was stopped: they come in where the song plays instead.
        if engine.stemsArrivedAt != nil { engine.seek(to: engine.currentTime) }
        if !engine.isPlaying { engine.play() }
        refresh()
    }

    /// Ends From the start without playing, as a new song starts.
    private func endStartingOver() {
        guard startingOver else { return }
        startOverTask?.cancel()
        startOverTask = nil
        startingOver = false
        if !streaming { engine.setOutputVolume(1) }
    }

    // MARK: Changes

    /// An octave up (1) or down (−1) keeps the key within an octave of the song's key, as on the Mac.
    func canShiftOctave(_ direction: Int) -> Bool { song != nil && abs(semitones + 12 * direction) <= 12 }

    func shiftOctave(_ direction: Int) {
        guard canShiftOctave(direction) else { return }
        setSemitones(semitones + 12 * direction)
    }

    func setSemitones(_ value: Int) {
        semitones = max(-12, min(12, value))
        if streaming { model?.sendToMac(.semitones(semitones)) } else { engine.setSemitones(Double(semitones)) }
        // A change of the key while Lock Key is on is the key that the next songs get.
        keyPending = false
        fromKeep.remove(.key)
        if keptKey != nil, let heard = shiftedKey { keptKey = heard }
        remember()
    }

    /// The song's BPM as read, with the half or double that the tempo's menu chose.
    var bpm: Double? { song?.bpm.map { $0 * bpmScale } }

    /// The BPM shown after half time (`up` false) or double time, or nil for a song without a BPM or when it would
    /// leave 20 to 500 BPM.
    func scaledBPM(up: Bool) -> Double? {
        guard let bpm, bpm > 0 else { return nil }
        let next = bpm * (up ? 2 : 0.5)
        return (20 ... 500).contains(next) ? next : nil
    }

    /// Halves or doubles the BPM shown for the song, kept for the song. The tempo that plays doesn't change.
    func scaleBPM(up: Bool) {
        guard scaledBPM(up: up) != nil else { return }
        bpmScale *= up ? 2 : 0.5
        remember()
    }

    func setSpeed(_ value: Double) {
        speed = (max(0.5, min(1.5, value)) * 100).rounded() / 100
        if streaming { model?.sendToMac(.speed(speed)) } else { engine.setSpeed(speed) }
        fromKeep.remove(.tempo)
        if keptSpeed != nil { keptSpeed = speed }
        remember()
    }

    func setVolume(_ volume: Float, of stem: Stem) {
        if stemsState == .none, !streaming { separateStems() }
        volumes[stem] = max(0, min(1.5, volume))
        if streaming { model?.sendToMac(.volumes(volumes)) } else { engine.setStemVolumes(volumes) }
        instrumentsChanged()
        remember()
    }

    /// A change of the instruments while Lock Instruments is on is the one that the next songs get.
    private func instrumentsChanged() {
        fromKeep.remove(.instruments)
        if keptVolumes != nil { keptVolumes = volumes }
    }

    var vocalsOff: Bool { (volumes[.vocals] ?? 1) < 0.01 }

    /// The vocals are turned off and the singing has stopped, so the Vocals button can show it.
    var vocalsSilenced: Bool {
        guard vocalsOff else { return false }
        if case .separating = stemsState { return !streaming && engine.stemsHeard }
        return stemsState == .ready || streaming
    }

    /// Turns the vocals off or on (the dock's Vocals button, CarPlay's Vocals button).
    func toggleVocals() {
        if !vocalsOff { restartsFromBeginning = false }
        setVolume(vocalsOff ? 1 : 0, of: .vocals)
    }

    /// Turns the vocals off and starts the song from its beginning without them, with the fade of From the start: at
    /// once when the stems are there, or once they are all separated (a long press on Vocals).
    func vocalsOffFromBeginning() {
        guard song != nil else { return }
        if !vocalsOff { setVolume(0, of: .vocals) }
        if streaming {
            fromTheStart()
            return
        }
        if stemsState == .ready {
            restart(at: 0)
        } else {
            restartsFromBeginning = true
        }
    }

    /// Solo one instrument, or bring them all back if it already plays alone.
    /// The instruments go back to 100%, after the Instruments model that their change needed wasn't downloaded.
    func cancelInstruments() {
        restartsFromBeginning = false
        playAllInstruments()
    }

    /// Every instrument back at 100%.
    func playAllInstruments() {
        for s in Stem.allCases { volumes[s] = 1 }
        if streaming { model?.sendToMac(.volumes(volumes)) } else { engine.setStemVolumes(volumes) }
        instrumentsChanged()
        remember()
    }

    /// The instruments changed, and the song still plays as it was until their stems are separated.
    var instrumentsWaiting: Bool {
        guard separationProgress != nil, volumes.values.contains(where: { abs($0 - 1) > 0.001 }) else { return false }
        return streaming ? model?.macPlayback?.separating != nil : !engine.stemsHeard
    }

    func solo(_ stem: Stem) {
        let alone = shownStems.allSatisfy { $0 == stem ? (volumes[$0] ?? 1) > 0.01 : (volumes[$0] ?? 1) < 0.01 }
        if stemsState == .none, !streaming { separateStems() }
        for s in shownStems { volumes[s] = alone ? 1 : (s == stem ? max(volumes[s] ?? 1, 1) : 0) }
        if streaming { model?.sendToMac(.volumes(volumes)) } else { engine.setStemVolumes(volumes) }
        instrumentsChanged()
        remember()
    }

    /// The instruments row changes between the live stems and the accurate ones. A finer stem that comes in takes the
    /// volume of the live stem that it is part of, when that was changed and the finer stem wasn't, so a muted guitar
    /// stays muted in its acoustic and electric parts. While the accurate stems `arrive` during the song, Other's change
    /// goes to its finer stems too. A live stem takes the volume that its finer stems share in the same way. A stem that
    /// leaves the row goes back to 100%, so that none stays muted out of sight.
    private func show(_ shown: [Stem], arriving: Bool) {
        let old = shownStems
        if arriving, shown == old { return }
        func at(_ volume: Float?, _ value: Float) -> Bool { abs((volume ?? 1) - value) < 0.001 }
        for stem in shown {
            if stem.parent != stem {
                let parent = volumes[stem.parent] ?? 1
                let from = !shown.contains(stem.parent) || (arriving && old.contains(stem.parent) && !old.contains(stem))
                if from, !at(parent, 1), at(volumes[stem], 1) { volumes[stem] = parent }
            } else if stem.parts.count > 1 {
                let parts = Set(stem.parts.filter { $0 != stem && !shown.contains($0) }.map { volumes[$0] ?? 1 })
                if parts.count == 1, let volume = parts.first, !at(volume, 1), at(volumes[stem], 1) { volumes[stem] = volume }
            }
        }
        for stem in Stem.allCases where !shown.contains(stem) { volumes[stem] = 1 }
        shownStems = shown
    }

    /// Separates the song's instruments where the stems play soonest: on the iPhone, or on a paired Mac. After a
    /// failure, it tries again.
    func separateStems() {
        // The TV has its Mac separate the song again, after it failed.
        if streaming, streamOutput == .tv { return model?.retryTVStems() ?? () }
        // The tour's stems come with the app; nothing separates them.
        guard !streaming, !demo else { return }
        switch stemsState {
        case .none, .failed: break
        case .separating, .ready: return
        }
        if let model { model.separateStems(on: self) } else { engine.separateStems() }
    }

    /// While a Mac separates the instruments: its progress, or nil once its stems arrived or it gave up.
    func setMacStems(_ progress: Double?) {
        macStems = progress
        refresh()
    }

    /// While the Instruments model downloads: its progress, or nil once it is installed or the download failed.
    func setModelDownload(_ progress: Double?) {
        guard modelDownload != progress else { return }
        modelDownload = progress
        if progress != nil { startedWithDownload = true }
        refresh()
    }

    func resetKey() { setSemitones(0) }
    func resetSpeed() { setSpeed(1) }

    func setLoop(_ range: ClosedRange<TimeInterval>?) {
        loop = range
        if streaming { model?.sendToMac(.loop(range)) } else { engine.setLoop(range) }
    }

    private func remember() {
        guard let song, !demo else { return }
        // What the song only got from Keep stays out of its memory, which keeps what it had for it.
        let saved = memory[song] ?? SongMemory()
        let memo = SongMemory(semitones: fromKeep.contains(.key) ? saved.semitones : semitones,
                              speed: fromKeep.contains(.tempo) ? saved.speed : speed,
                              volumes: fromKeep.contains(.instruments) ? saved.volumes
                                  : Dictionary(uniqueKeysWithValues: volumes.map { ($0.key.rawValue, $0.value) }),
                              bpmScale: bpmScale == 1 ? nil : bpmScale)
        saveTask?.cancel()
        saveTask = Task { [memory, weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            memory.save(memo, for: song)
            self?.model?.voice.refresh()
        }
        refresh()
    }

    // MARK: Order

    /// The queue of a preset, right before its first song plays.
    func nextPreset(_ songs: [Song]) { pendingPreset = songs.map(\.id) }

    private func shuffleItem(_ song: Song) -> SmartShuffle.Item { model?.shuffleItem(song) ?? song.shuffleItem }

    /// Songs of the list that the current song was started from, in the shuffled order while it is shuffled. Songs that
    /// came to the list after the shuffle play after the shuffled ones.
    var contextSongs: [Song] {
        let songs = listSongs
        guard let order = shuffleOrder else { return songs }
        let byID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shuffled = Set(order)
        return order.compactMap { byID[$0] } + songs.filter { !shuffled.contains($0.id) }
    }

    /// Plays the songs of a list in a smart shuffle, from a random song. Songs played lately come later. The list that
    /// plays already is shuffled from the song that plays, which plays on.
    func shuffle(_ songs: [Song], context: PlaybackContext) async {
        if song != nil, context == shuffleTarget, reshuffle() { return }
        let playable = songs.filter(canPlay)
        let order = SmartShuffle.order(playable.map(shuffleItem), recent: library.recentIDs)
        guard let first = order.first.flatMap({ id in playable.first { $0.id == id } }) else { return }
        pendingShuffle = order
        await play(first, context: context)
    }

    /// The list that the song plays in a shuffled order. The order lasts while the list plays, and is never saved
    /// unless Save order writes it into the album.
    var isShuffled: Bool { shuffleOrder != nil }

    /// The list that Shuffle shuffles: the one that the song plays among, or its album for a song played alone or from
    /// a search. Nil for Recents, which change their order as songs play, and without a song.
    var shuffleTarget: PlaybackContext? {
        guard let song else { return nil }
        switch context {
        case .album, .artist, .folder, .queue, .preset: return context
        case .recents: return nil
        case .search, .single: return library.album(of: song).map { .album(id: $0.id) }
        }
    }

    /// The list has another song that a shuffle can put after the song that plays.
    var canShuffle: Bool {
        guard let song, let target = shuffleTarget else { return false }
        return songs(of: target).contains { $0.id != song.id && canPlay($0) }
    }

    /// Shuffles the list that the song plays among, from the song that plays: it plays on, and the other songs follow it
    /// in a new smart shuffle each time. A song played alone or from a search shuffles its album, which it then plays
    /// among. The Queue is shuffled in place, since Next follows the Queue itself. False when there is nothing to
    /// shuffle.
    @discardableResult
    func reshuffle() -> Bool {
        guard canShuffle, let song, let target = shuffleTarget else { return false }
        if target == .queue {
            let ids = library.queueIDs
            let rest = ids.filter { $0 != song.id }
            let items = [shuffleItem(song)] + rest.compactMap { library.song(id: $0) }.map(shuffleItem)
            let order = Array(SmartShuffle.order(items, first: song.id, recent: library.recentIDs).dropFirst())
            library.queueIDs = (ids.contains(song.id) ? [song.id] : []) + order + rest.filter { !order.contains($0) }
            updateUpcoming(now: true)
            return true
        }
        // A preset makes a new queue, which starts after the song that plays.
        if case let .preset(id) = target {
            guard let model, let preset = model.presets[id] else { return false }
            let queue = model.newQueue(of: preset, after: song).map(\.id)
            guard !queue.isEmpty else { return false }
            presetSongs = [song.id] + queue
            updateUpcoming(now: true)
            return true
        }
        var songs = songs(of: target).filter { $0.id == song.id || canPlay($0) }
        if !songs.contains(where: { $0.id == song.id }) { songs.insert(song, at: 0) }
        shuffleOrder = SmartShuffle.order(songs.map(shuffleItem), first: song.id, recent: library.recentIDs)
        // The song plays on as a song of the list, so Next and Previous follow the new order.
        context = target
        orderSave = .idle
        refreshLevel()
        return true
    }

    /// The song that plays was excluded from its preset, which changes what the preset picks: a new queue follows the song.
    /// The songs that played stay before it, so Previous goes back to it and Dislike can take the exclusion back there.
    func leaveExcluded() {
        guard case let .preset(id) = context, let song, let model, let preset = model.presets[id] else { return }
        let played = presetSongs.firstIndex(of: song.id).map { Array(presetSongs[...$0]) } ?? [song.id]
        var rest = model.newQueue(of: preset, after: song, without: Set(played)).map(\.id)
        // No other song matches, so what was left of the queue plays on, without a copy of the song in another album.
        if rest.isEmpty {
            rest = presetSongs.dropFirst(played.count).filter { id in
                library.song(id: id).flatMap(model.sounds.sound).map { preset.verdict(on: $0) != .excluded } ?? true
            }
        }
        presetSongs = played + rest
        updateUpcoming(now: true)
    }

    /// The list plays in its own order again, from the song that plays.
    func playInOrder() {
        guard shuffleOrder != nil else { return }
        shuffleOrder = nil
        orderSave = .idle
        refreshLevel()
    }

    /// The album plays in a shuffled order that differs from its own, which Save order can make its order. Not for
    /// Singles and Live, whose songs belong to different albums.
    var canSaveOrder: Bool {
        guard shuffleOrder != nil, case let .album(id) = context, let album = library.album(id: id), album.shelf == nil,
              !album.session, album.songs.count > 1 else { return false }
        return contextSongs.map(\.id) != album.songs.map(\.id)
    }

    /// Writes the shuffled order into the album's songs as track numbers 1…n, so the album plays in this order from now
    /// on, on every device that syncs it. Songs of several discs all go on one disc, or the discs would keep their
    /// order. The shuffle ends once the order is written, since the album has it now.
    func saveOrder() async {
        guard canSaveOrder, orderSave != .saving, let model else { return }
        let ordered = contextSongs
        let discs = Set(ordered.map(\.discNumber)).count > 1
        let edits = ordered.enumerated().map { index, song in
            var change = TagEdit.Change()
            change.track = index + 1
            change.trackCount = ordered.count
            if discs {
                change.disc = 1
                change.discCount = 1
            }
            return (song: song, change: change)
        }
        orderSave = .saving
        let saved = await model.tags.save(edits, order: ordered, album: true)
        guard saved.failed.isEmpty else {
            orderSave = .failed
            Haptics.warning()
            return
        }
        orderSave = .idle
        shuffleOrder = nil
        refreshLevel()
        Haptics.tap()
    }

    /// Songs of the list that the current song was started from, in its order.
    private var listSongs: [Song] { songs(of: context) }

    /// Songs of a list, in its order.
    private func songs(of context: PlaybackContext) -> [Song] {
        switch context {
        // A song that moved between Singles and its album since it started, or since a launch saved the album's id,
        // goes on with the album that lists it now.
        case let .album(id):
            if let album = library.album(id: id), song.map({ song in album.songs.contains { $0.id == song.id } }) ?? true { album.songs }
            else { song.flatMap(library.album(of:))?.songs ?? [] }
        case let .artist(name): library.songs(ofArtist: name)
        case .recents: library.recents
        // Sorted by file name, as the songs face lists a folder, so the next song is the next row.
        case let .folder(id): library.visibleSongs.filter { folderID(of: $0) == id }.sorted { Library.pathOrder($0, $1) }
        case .preset: presetSongs.compactMap { library.song(id: $0) }
        case .queue: library.queue
        case .search, .single: song.map { [$0] } ?? []
        }
    }

    func folderID(of song: Song) -> String {
        switch song.source {
        case let .local(path): "local:" + (path as NSString).deletingLastPathComponent
        case let .mac(macID, songID): "mac:\(macID):" + (songID as NSString).deletingLastPathComponent
        case let .macStream(macID): "stream:\(macID)"
        }
    }

    /// The song can play now. Songs of a Mac that doesn't answer, without a copy on the iPhone, are skipped.
    private func canPlay(_ song: Song) -> Bool { model?.canPlay(song) ?? true }

    /// The first song of the Queue that can play now, other than the one that plays.
    private var nextInQueue: Song? { library.queue.first { $0.id != song?.id && canPlay($0) } }

    /// The songs that play after this one, in their order: the Queue's, or else the rest of the list.
    var upNext: [Song] {
        guard let song else { return [] }
        let queued = library.queue.filter { $0.id != song.id && canPlay($0) }
        if context == .queue || !queued.isEmpty { return queued }
        let list = contextSongs
        guard let i = list.firstIndex(where: { $0.id == song.id }) else { return [] }
        return list[(i + 1)...].filter(canPlay)
    }

    /// The Apple TV moved on to `next`, a song of `upNext`, without the iPhone: the player takes it, and the songs that
    /// played leave the Queue.
    func followTV(_ next: Song) {
        let queued = library.queueIDs.contains(next.id) && (context == .queue || library.queue.contains { $0.id != song?.id })
        if context == .queue, let ended = song, let i = library.queueIDs.firstIndex(of: ended.id) { library.queueIDs.remove(at: i) }
        let remembered = begin(next, context: queued ? .queue : context)
        setDuration(next.duration)
        Task { await opened(next, remembered: remembered) }
    }

    /// Takes the songs before `index` out of the Queue, except the ones that wait for a Mac that doesn't answer, which
    /// play once it answers again.
    func dropQueue(before index: Int) {
        let ids = library.queueIDs
        guard index > 0, index <= ids.count else { return }
        let waiting = ids[..<index].filter { id in library.song(id: id).map { !canPlay($0) } ?? false }
        library.queueIDs = Array(waiting) + ids[index...]
    }

    /// A song that can play comes after this one in its list, so Next has somewhere to go.
    var hasNext: Bool {
        guard let song else { return false }
        if context == .queue { return nextInQueue != nil }
        let list = contextSongs
        guard let i = list.firstIndex(where: { $0.id == song.id }) else { return false }
        return list[(i + 1)...].contains(where: canPlay)
    }

    /// Plays the next song of the list that can play. Next on the last one does nothing; only the end of the last song
    /// stops it and goes back to its start.
    func next(ended: Bool = false) async {
        guard ended || hasNext else { return }
        if context == .queue {
            if let song, let i = library.queueIDs.firstIndex(of: song.id) { library.queueIDs.remove(at: i) }
            if let first = nextInQueue { await play(first, context: .queue) } else { stop() }
            return
        }
        let list = contextSongs
        guard let song, let i = list.firstIndex(where: { $0.id == song.id }) else { return }
        if let following = list[(i + 1)...].first(where: canPlay) { await play(following, context: context) } else { stop() }
    }

    /// Previous on the Lock Screen only goes back to the start of this song: a few seconds into it, or on the first song
    /// of the list that can play.
    var previousRestarts: Bool {
        if (streaming ? time : engine.currentTime) > 3 { return true }
        guard let song, let i = contextSongs.firstIndex(where: { $0.id == song.id }) else { return true }
        return !contextSongs[..<i].contains(where: canPlay)
    }

    /// The list has a song before this one for Previous to play.
    var hasPrevious: Bool {
        guard let song else { return false }
        let list = contextSongs
        guard let i = list.firstIndex(where: { $0.id == song.id }) else { return false }
        return list[..<i].contains(where: canPlay)
    }

    /// Plays the song before this one. With `restart`, a song that played for more than 3 seconds, or the first song,
    /// starts over instead, as the Previous button of the Lock Screen, Control Center and CarPlay does in every player.
    /// The record's swipe and the app's own buttons go to the previous song, and do nothing on the first one.
    func previous(restart: Bool = false) async {
        if restart, (streaming ? time : engine.currentTime) > 3 { seek(to: 0); return }
        let list = contextSongs
        guard let song, let i = list.firstIndex(where: { $0.id == song.id }), let earlier = list[..<i].last(where: canPlay) else {
            if restart { seek(to: 0) }
            return
        }
        await play(earlier, context: context)
    }

    func stop() {
        if streaming {
            model?.sendToMac(.pause)
            model?.sendToMac(.seek(0))
            return
        }
        engine.pause()
        engine.seek(to: 0)
        refresh()
    }

    // MARK: Gapless

    /// Queues the song that comes after this one in the engine during the last half minute of the song, so that it
    /// follows with no gap, as the songs of an album that run into each other do. Checked once a second, and at once
    /// when Repeat changes.
    func updateUpcoming(now: Bool = false) {
        guard now || Date().timeIntervalSince(upcomingCheckedAt) >= 1 else { return }
        upcomingCheckedAt = Date()
        let left = (duration - time) / max(speed, 0.5)
        guard queuedNext != nil || (duration > 0 && left < 30) else { return }
        let candidate = upcomingCandidate()
        if candidate?.song.id == queuedNext?.song.id, candidate?.context == queuedNext?.context, candidate?.next == queuedNext?.next { return }
        queuedNext = candidate
        engine.queueNext(candidate?.next)
    }

    /// The song that `songEnded` would play, when it can follow with no gap: one with a file on the iPhone, which plays
    /// at the key and speed that `play` would give it. Nil while the song repeats, loops or streams from the Mac.
    private func upcomingCandidate() -> (song: Song, context: PlaybackContext, next: UpcomingSong)? {
        guard !demo, !repeatSong, !streaming, !startingOver, loop == nil, let song else { return nil }
        var following: (Song, PlaybackContext)?
        if let first = nextInQueue {
            following = (first, .queue)
        } else if context != .queue {
            let list = contextSongs
            if let i = list.firstIndex(where: { $0.id == song.id }), let after = list[(i + 1)...].first(where: canPlay) { following = (after, context) }
        }
        guard let (next, nextContext) = following, let url = model?.gaplessFile(for: next) else { return nil }
        let start = startingShift(for: next)
        // Its loudness is measured before it is queued, when its file has none, so that it starts at its level.
        model?.measureLoudnessIfNeeded(next)
        return (next, nextContext, UpcomingSong(url: url, songID: next.id, semitones: Double(start.semitones), speed: start.speed,
                                                gain: levelGain(for: next, context: nextContext)))
    }

    // MARK: Loudness

    /// The linear gain of loudness normalization for `song` played from `context`: an album that plays in order can have
    /// one gain for all of its songs (`ReplayGain.level`), and a shuffle or the Queue gets the song's own. 1 with
    /// Loudness normalization off, or for a song whose loudness isn't known yet.
    func levelGain(for song: Song, context: PlaybackContext) -> Float {
        guard !demo, model?.settings.loudnessNormalization == true else { return 1 }
        return knownLevel(of: song, context: context) ?? 1
    }

    private func knownLevel(of song: Song, context: PlaybackContext) -> Float? {
        var album: Album?
        if case let .album(id) = context, shuffleOrder == nil { album = library.album(id: id) }
        return ReplayGain.level(of: song, playedIn: album)
    }

    /// Loudness normalization for the TV that plays `song`. The TV measures a song whose loudness isn't known here.
    func tvLevel(of song: Song) -> TVHandoff.Level {
        TVHandoff.Level(on: model?.settings.loudnessNormalization ?? true, gain: knownLevel(of: song, context: context))
    }

    /// What the iPhone remembers of a song that the TV may play later, and its loudness.
    func tvStart(of song: Song) -> (changes: TVHandoff.Changes, gain: Float?) {
        let remembered = memory[song] ?? SongMemory()
        return (TVHandoff.Changes(semitones: remembered.semitones, speed: remembered.speed,
                                  volumes: Stem.allCases.map { remembered.volumes[$0.rawValue] ?? 1 }),
                knownLevel(of: song, context: context))
    }

    /// Sets the level of the song that plays again, after its loudness was measured or the setting changed.
    func refreshLevel() {
        if let song, streaming, streamOutput == .tv { model?.tvOutput.sendLevel(tvLevel(of: song)) }
        guard let song, !streaming else { return }
        engine.setLevel(levelGain(for: song, context: context))
        updateUpcoming(now: true)
    }

    /// The key shift and the speed that `play` gives a song: its memory's, or the kept ones of Lock Key and Lock Tempo.
    private func startingShift(for song: Song) -> (semitones: Int, speed: Double) {
        let remembered = memory[song] ?? SongMemory()
        var semitones = remembered.semitones, speed = remembered.speed
        if let keptSpeed { speed = keptSpeed }
        if let keptKey { semitones = song.key.flatMap(MusicKey.init).map { $0.shift(to: keptKey) } ?? 0 }
        return (semitones, speed)
    }

    /// The engine went on into the queued song with no gap: the player takes it as `play` would, without loading it.
    private func advanced() {
        guard let (next, nextContext, upcoming) = queuedNext else { return }
        // The song that ended leaves the Queue, as it does when the next song is opened after it.
        if context == .queue, let ended = song, let i = library.queueIDs.firstIndex(of: ended.id) { library.queueIDs.remove(at: i) }
        let remembered = begin(next, context: nextContext)
        model?.followed(next, file: upcoming.url, on: self)
        Task { await opened(next, remembered: remembered, followed: true) }
    }

    private func songEnded() {
        if demo {
            if let ended = song, let after = demoNext[ended.id] {
                Task { await play(after, context: context) }
                return
            }
            engine.seek(to: 0)
            engine.play()
            return
        }
        if repeatSong, streaming {
            model?.sendToMac(.seek(0))
            model?.sendToMac(.play)
            return
        }
        if repeatSong { engine.seek(to: 0); engine.play(); return }
        if context != .queue, let first = nextInQueue {
            Task { await play(first, context: .queue) }
            return
        }
        Task { await next(ended: true) }
    }

    // MARK: State

    func refresh() {
        let separated = stemsState != .ready && engine.stemsState == .ready
        if streaming {
            // The Mac plays the song: its last answer, moved on by the time since.
            if let playback = model?.macPlayback {
                isPlaying = playback.playing
                time = playback.heard(output: streamOutput)
                if let total = playback.duration, total > 0 { duration = total }
            }
            if model?.macSongEnded() == true {
                model?.playerChanged()
                songEnded()
                return
            }
        } else {
            isPlaying = engine.isPlaying
            time = engine.currentTime
            duration = engine.duration
        }
        stemsState = engine.stemsState
        // The accurate stems arrived while the song plays, or left with another song's stems.
        let shown = streaming ? Stem.displayOrder : engine.accurateStems ?? Stem.displayOrder
        if shown != shownStems {
            let before = volumes
            show(shown, arriving: true)
            if volumes != before {
                if !streaming { engine.setStemVolumes(volumes) }
                // Kept in the song's memory in the new row's terms, so that its next play finds them the same.
                remember()
            }
        }
        let whole: Double? = if !streaming, case let .separating(progress) = stemsState { progress } else { nil }
        if (whole != nil) != separatingHere { separatingHere = whole != nil }
        model?.stemsWork(progress: whole)
        // The stems of the moment that played when the instruments changed are there: instead of a backspin, the song
        // fades out and starts again from that moment, or from its beginning after a long press on Vocals once every
        // stem is separated.
        // The long press waits for every stem, also when the first ones crossed in at once and nothing arrived late.
        if !streaming, !startingOver {
            if restartsFromBeginning, stemsState == .ready {
                restartsFromBeginning = false
                restart(at: 0)
            } else if !restartsFromBeginning, let arrived = engine.stemsArrivedAt, let target = engine.stemsRestart(from: arrived) {
                // A separation slower than the song waits until its stems last to the end of the song, or for a Mac's.
                restart(at: max(0, target))
            }
        }
        // The Mac separates the song that it plays, after a tap on Vocals, or the song that an Apple TV plays.
        if streaming, let separating = model?.macPlayback?.separating { stemsState = .separating(progress: separating) }
        if streaming, let failure = model?.macPlayback?.stemsFailure { stemsState = .failed(failure) }
        // The Mac found the key of the song that waits for the kept key.
        if streaming, keyPending, let key = model?.macPlayback?.key.flatMap(MusicKey.init) { keyFound(key) }
        // A Mac that separates, also after the iPhone failed and the retry went to the Mac, or the Instruments model
        // that downloads before the iPhone separates.
        if let waiting = macStems ?? modelDownload.map({ $0 * Self.downloadShare }) {
            switch stemsState {
            case .none, .failed: stemsState = .separating(progress: waiting)
            case .separating, .ready: break
            }
        }
        var progress: Double?
        if case let .separating(whole) = stemsState {
            progress = streaming ? whole : max(engine.stemsWaitProgress ?? whole, macStems ?? 0)
            if !streaming, startedWithDownload, let separated = progress {
                progress = modelDownload.map { $0 * Self.downloadShare } ?? Self.downloadShare + (1 - Self.downloadShare) * separated
            }
        }
        if progress != separationProgress { separationProgress = progress }
        if separated, !demo, let song { model?.voice.stemsReady(for: song) }
        model?.playerChanged()
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                // Ten times a second while the song moves and the screen shows it; less often when nothing moves or
                // only the lock screen, CarPlay and the Live Activity read the time, so the iPhone wakes less.
                let moving = self.map { $0.isPlaying || $0.streaming } ?? false
                let shown = UIApplication.shared.applicationState != .background
                try? await Task.sleep(for: .milliseconds(moving ? (shown ? 100 : 250) : 500), tolerance: .milliseconds(moving ? 20 : 100))
                guard let self else { return }
                let t = self.engine.currentTime
                if self.streaming || abs(t - self.time) > 0.05 || self.isPlaying != self.engine.isPlaying { self.refresh() }
                self.updateUpcoming()
            }
        }
    }
}

/// The whole app's state. One instance, shared by the iPhone screens and CarPlay.
@MainActor @Observable
final class AppModel {
    static var shared: AppModel!

    let settings: AppSettings
    let library: Library
    let player: Player
    let mac: MacService?
    /// yt-dlp inside the app, which reads and downloads links while no Mac answers.
    let links: PhoneLinkService?
    let lyricsService: LyricsService?
    let analyzer: SongAnalyzer?
    let models: ModelStore?
    let recorder: MicRecorder?
    /// The recording screen's engine (RecordingStudio.swift).
    let studio: RecordingStudio?
    let notes: NotesTranscriber?
    let artwork = ArtworkStore()
    /// The Apple TVs of the Output menu, and the one that plays the songs while it is picked (TVOutput.swift).
    let tvOutput = TVOutput()
    /// The moment that the song continues from after the output moved to the TV or away from it.
    @ObservationIgnored var tvResume: TVResume?
    /// The pill that shows while the iPhone connects to the TV, which the TV's first report takes away.
    @ObservationIgnored var tvPill: String?
    /// The output before the last change, so a change away from the TV takes the song back from it.
    @ObservationIgnored var lastOutput = MacOutput.iPhone
    /// The shelves and the hidden albums go to the Mac now, and go again after it because they changed meanwhile
    /// (AppModel+Shelves.swift).
    @ObservationIgnored var shelvesSending = false
    @ObservationIgnored var shelvesAgain = false
    /// Analyze in the lists of songs (KeyQueue.swift).
    let keys = KeyQueue()
    /// How the songs sound, and the presets that pick songs by it (AppModel+Presets.swift).
    let sounds: SongSounds
    let presets: PresetStore
    /// Thirty seconds of a song in the preset editor, with the player paused meanwhile (AppModel+Presets.swift).
    let preview = SongPreview()
    @ObservationIgnored var playedBefore = false
    /// The preset in front in the vinyl cabinet, which a scratch on the songs face plays.
    @ObservationIgnored var frontPreset: String?
    /// How far the Mac got with measuring its library, while Settings shows it.
    var macAnalysis: MacWire.Analyze?
    @ObservationIgnored var macAnalysisTask: Task<Void, Never>?
    /// Analyze library waits for the song analysis model.
    var analysisModelComing = false
    @ObservationIgnored var autoAnalysis: Task<Void, Never>?
    /// Songs whose key the listen that runs when they play reads now.
    @ObservationIgnored var analysing: Set<String> = []
    /// Songs whose loudness is measured now, or was measured this launch.
    @ObservationIgnored var measuringLoudness: Set<String> = []

    var face: Face = .player
    /// A link from the Share sheet of another app, which the songs face takes into its search bar as if it was pasted.
    var sharedLink: URL?
    /// The recording screen is up (Record on the songs face). The Live Activity of a recording lasts as long.
    var recordingScreen = false
    #if APPSTORE
        /// CarPlay's screen is connected.
        var carPlayConnected = false
    #endif
    var discFace: DiscFace = .record { didSet { if discFace != oldValue { tvLyricsChanged() } } }
    /// The last random album that a scratch picked (ScratchZone.swift).
    var randomPick: RandomPick?
    var dockOpen = false
    /// The lyrics of the song that plays, with their lines moved by the shift that was set for them.
    var lyrics: LyricsState {
        get { shownLyrics }
        set {
            foundLyrics = newValue
            refreshLyricsShift()
            if lyricsMark != nil, let song = player.song { shareLyricsTiming(of: song) }
        }
    }

    private var shownLyrics: LyricsState = .none { didSet { if shownLyrics != oldValue { tvLyricsChanged() } } }
    /// The lyrics at the times that they came with.
    @ObservationIgnored private var foundLyrics: LyricsState = .none
    /// The timing of the lyrics that show, nil when none was ever set.
    private(set) var lyricsTiming: LyricsTiming?
    /// Names the times of the lyrics that show (`LyricsTiming.mark`), nil while there are none to move.
    private(set) var lyricsMark: String?
    /// The timings on their way into the files of songs, by song id.
    @ObservationIgnored var lyricsTimingShares: [String: Task<Void, Never>] = [:]
    /// The chords over the lyrics of the song that plays, the Chords pill and the capo under them.
    let lyricsChords = LyricsChords()
    /// The key shift that Voice range detection suggests for the song that plays, if any.
    var suggestedShift: Int?
    /// The singer's range, learned from saved shifts, and the suggestion above.
    let voice: MyVoice
    /// Called after every change of the player, for CarPlay and the Live Activity.
    var observers: [(AppModel) -> Void] = []
    /// A Mac that separates the song's instruments for the iPhone (AppModel+Stems.swift).
    @ObservationIgnored var macStemsTask: Task<Void, Never>?
    /// The download of the Instruments model that a first separation on this device started.
    @ObservationIgnored var modelDownloadTask: Task<Void, Never>?
    /// A model that a feature needs and that isn't downloaded: an alert asks before anything is downloaded.
    var modelRequest: ModelRequest? {
        // CarPlay shows the same question, and takes it away once it is answered on the iPhone.
        didSet {
            guard modelRequest?.id != oldValue?.id else { return }
            playerChanged()
            ModelRequestWindow.shared.show(modelRequest, model: self)
        }
    }
    /// Songs whose lyrics a Mac times now, so that another play of the song doesn't time them at the same time.
    @ObservationIgnored var macLyricsTiming: Set<String> = []
    /// The lyrics written by ear for the song that plays (AppModel+Work.swift), and how far along they are.
    @ObservationIgnored var lyricsWrite: (song: String, id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored var lyricsWriteProgress: Double?
    /// The task that keeps the iPhone's work on a song going in the background, and whether it covers each job.
    let background = BackgroundWork()
    /// Run More Accurate Stem Separation on a paired Mac (AccurateStems.swift).
    let accurate = AccurateStems()
    /// The Mac that separates the song's instruments for the iPhone, while one does (AppModel+Stems.swift).
    var stemsMac: MacInfo?
    /// The separation that runs on this device, as a job of `background`.
    var stemsJob: BackgroundWork.Job?
    /// How each paired Mac answers, by id, copied from the Mac link whenever it changes, since the link itself isn't
    /// observable. The songs face and CarPlay dim the songs that need a Mac that doesn't answer.
    private(set) var macStatuses: [String: MacStatus] = [:]

    init(engine: AudioEngine, mac: MacService?, lyrics: LyricsService?, analyzer: SongAnalyzer?,
         models: ModelStore? = nil, recorder: MicRecorder? = nil, studio: RecordingStudio? = nil, notes: NotesTranscriber? = nil,
         settings: AppSettings? = nil, memory: SongMemoryStore? = nil, voice: MyVoice? = nil, links: PhoneLinkService? = nil,
         library given: Library? = nil, sounds: SongSounds? = nil, presets: PresetStore? = nil) {
        self.settings = settings ?? AppSettings()
        self.sounds = sounds ?? SongSounds()
        self.presets = presets ?? PresetStore()
        self.voice = voice ?? MyVoice()
        library = given ?? Library()
        library.hidden = HiddenSet(self.settings.hidden)
        player = Player(engine: engine, library: library, memory: memory ?? SongMemoryStore())
        self.mac = mac
        self.links = links
        lyricsService = lyrics
        self.analyzer = analyzer
        self.models = models
        self.recorder = recorder
        self.studio = studio
        studio?.macs = mac
        self.notes = notes
        preparePreviews()
        artwork.sources = PhoneCoverSources(mac: mac, library: library)
        library.syncedRoots = { [weak self] in
            guard let mac = self?.mac, let picked = mac.syncMac else { return [:] }
            return mac.macs.reduce(into: [:]) { roots, info in
                guard info.id == picked.id || mac.sharesLibrary(info, with: picked), let root = mac.syncedRoot(of: info.id), !root.isEmpty else { return }
                roots[info.id] = root
            }
        }
        library.shelfMarked = { [weak self] in self?.shareShelves() }
        library.retagged = { [weak self] songs in
            guard let self else { return }
            TagRekey.carry(songs.map { TagRekey.Pair(old: $0.old, new: $0.new) }, stores: .of(self))
            coverEdits += 1
        }
        library.coversPicked = { [weak self] ids in
            for id in ids { self?.artwork.forget(id) }
            self?.coverEdits += 1
        }
        library.picturesCame = { [weak self] in
            self?.artwork.retryMissing()
            self?.coverEdits += 1
        }
        player.model = self
        tvOutput.model = self
        self.voice.model = self
        keys.model = self
        keys.readFile = { [weak self] song, url in
            // How the song sounds is measured with its key, once the model is here.
            let listens = SongListener.installed && self?.wantsSound(self?.library.song(id: song.id) ?? song) == true
            var facts = song.key == nil || !listens ? await analyzer?.facts(url) ?? SongFacts() : SongFacts()
            if listens, !Task.isCancelled { await self?.listen(to: song, file: url, facts: &facts) }
            guard !Task.isCancelled else { return (nil, nil) }
            await self?.analysed(song, file: url, facts: facts)
            return (facts.key, facts.bpm)
        }
        keys.askMac = { [weak self, weak mac] song in
            guard let mac else { throw MacLink.Failure.noMac }
            let facts = try await mac.key(of: song)
            if let sound = facts.sound { self?.sounds.keep(sound, for: song) }
            return (facts.key, facts.bpm)
        }
        keys.wantsSound = { [weak self] song in self?.wantsSound(song) == true }
        keys.measuresOnMac = { [weak self] song in self?.measuresOnMac(song) == true }
        self.sounds.model = self
        self.presets.changedHere = { [weak self] in
            self?.sharePresets()
            #if !APPSTORE
                self?.askNames()
            #endif
        }
        library.regrouped = { [weak self] in self?.sounds.refreshSoon() }
        library.folderScanned = { [weak self] in
            self?.sounds.refreshSoon()
            self?.warmCovers()
            self?.analyzeNewSongs()
        }
        // Chained, so the songs face, which listens to the same Mac, still hears about changes.
        if let mac {
            let previous = mac.onChange
            mac.onChange = { [weak self] in
                previous?()
                MainActor.assumeIsolated { self?.macsChanged() }
            }
        }
        macsChanged()
        if mac is MacLink { accurate.start(self) }
    }

    /// The covers of the albums on this iPhone, for the vinyl cabinet. The disk keeps about a thousand (`ArtworkStore`).
    private func warmCovers() {
        guard !MockLaunch.enabled else { return }
        artwork.warm(library.artists.flatMap(\.albums).prefix(500).compactMap(\.coverSong).filter(\.isLocal))
    }

    /// Copies how each Mac answers from the Mac link.
    func macsChanged() {
        guard let mac else { return }
        let now = Dictionary(mac.macs.map { ($0.id, mac.status(of: $0)) }, uniquingKeysWith: { first, _ in first })
        if now != macStatuses { macStatuses = now }
    }

    // MARK: Hidden

    /// Leaves a song, an album, an artist or a folder out of the songs face and CarPlay. Nothing is deleted.
    func hide(_ item: HiddenItem) {
        guard !settings.hidden.contains(where: { $0.id == item.id }) else { return }
        settings.hidden.append(item)
        library.hidden = HiddenSet(settings.hidden)
        if item.kind == .album { markHidden(item, true) }
    }

    /// Shows a hidden item again, from Settings > Hidden or the Undo of the Hidden pill.
    func unhide(_ item: HiddenItem) {
        settings.hidden.removeAll { $0.id == item.id }
        library.hidden = HiddenSet(settings.hidden)
        if item.kind == .album { markHidden(item, false) }
    }

    // MARK: Synced folder

    /// The folder of a Mac's listing that is also its Synced folder, whose songs are the iPhone's own: the one the Mac
    /// names, or for a Mac too old to name it, the folder named like the Synced folder whose songs all have copies on
    /// the iPhone.
    func syncedRoot(macID: String) -> String? {
        if let named = mac?.syncedRoot(of: macID) { return named.isEmpty ? nil : named }
        guard let name = settings.syncedFolder, !name.isEmpty else { return nil }
        return Library.syncedRoot(named: name, macSongs: library.macSongs.filter { $0.macID == macID }, localSongs: library.localSongs)
    }

    /// The Mac answers, or nobody knows yet: its first probe runs. A Mac that isn't paired anymore doesn't.
    func macAnswers(_ id: String?) -> Bool {
        guard let id, let status = macStatuses[id] else { return false }
        return status == .connected || status == .connecting
    }

    /// What a cover view asks the artwork for: the song's album, and whether its Mac answers, so that a cover that
    /// couldn't be asked from a Mac that didn't answer is asked again once it does.
    func coverRequest(_ song: Song?) -> String {
        guard let song else { return "" }
        let edits = coverEdits == 0 ? "" : "|\(coverEdits)"
        guard let id = song.macID else { return song.coverID + edits }
        return song.coverID + (macStatuses[id] == .connected ? "|answers" : "|away") + edits
    }

    var coverRound: String { "\(coverEdits)|" + macStatuses.filter { $0.value == .connected }.keys.sorted().joined(separator: ",") }

    /// Goes up after each tag edit, which may have changed a cover, so the views ask for their covers again.
    var coverEdits = 0
    /// The Edit sheet or the iPad's tag table is open, which takes the keys of the Controls menu.
    var tagEditorOpen = false {
        // The menu bar is built again without the Controls keys, which would take the arrows of the tag table.
        didSet { if tagEditorOpen != oldValue { UIMenuSystem.main.setNeedsRebuild() } }
    }
    /// Reads and writes tags, for the Edit sheet and the iPad's table (TagEditor.swift).
    var tags: TagBackend {
        if let tagBackend { return tagBackend }
        let made = TagBackends.make(self)
        tagBackend = made
        return made
    }

    @ObservationIgnored private var tagBackend: TagBackend?

    /// The song can play now: a song of the iPhone, a Mac song with a copy on the iPhone, or a song of a Mac that
    /// answers. The others are dimmed, and skipped by Next and at the end of a song, until their Mac answers again.
    func canPlay(_ song: Song) -> Bool {
        switch song.source {
        case .local: true
        case .mac: macAnswers(song.macID) || mac?.cachedFile(for: song) != nil
        case .macStream: macAnswers(song.macID)
        }
    }

    /// The file that a song plays from when it follows another one with no gap: a song of the Muskey folder, or the copy
    /// of a Mac's song that `openMac` would play. Other songs of a Mac start once the song before them ended.
    func gaplessFile(for song: Song) -> URL? {
        switch song.source {
        case let .local(path):
            let url = Library.folder.appendingPathComponent(path)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        case .mac:
            guard let mac, mac.output == .iPhone || !macAnswers(song.macID) else { return nil }
            return macLink?.cache.file(for: song, touch: false) ?? mac.cachedFile(for: song)
        case .macStream: return nil
        }
    }

    /// The engine plays `song` from `file` right after the song before it: what `open` does once a song is loaded.
    func followed(_ song: Song, file: URL, on player: Player) {
        lyrics = .loading
        player.setDuration(player.engine.duration)
        player.setStreaming(false)
        if case .mac = song.source {
            // Marks the copy as used, as the open of a song does, so the cache keeps it longer.
            _ = macLink?.cache.file(for: song, touch: true)
            if accurateStems(of: song) == nil, let stems = macLink?.cache.stems(for: song) { player.engine.useStems(at: stems) }
        }
        fetchLyrics(song, audio: file)
        if case .local = song.source { analyzeIfNeeded(song, file: file) }
    }

    /// Prepares a song: copies or streams Mac songs by the size rule, then loads it in the engine.
    func open(_ song: Song, on player: Player) async throws {
        lyrics = .loading
        // With the TV picked in the Output menu, every song that a Mac has plays there (AppModel+TV.swift).
        if mac?.output == .tv {
            try await openOnTV(song, on: player)
            return
        }
        switch song.source {
        case let .local(path):
            endMacStream()
            let url = Library.folder.appendingPathComponent(path)
            player.setDuration(try await player.engine.load(url))
            player.setStreaming(false)
            fetchLyrics(song, audio: url)
            analyzeIfNeeded(song, file: url)
        case .mac, .macStream:
            // A copy when there is one or it arrives fast, else the Mac plays it (AppModel+Mac.swift).
            try await openMac(song, on: player)
        }
    }

    func fetchLyrics(_ song: Song, audio: URL?) {
        // A track of a session album has no lyrics to find or write: the lyrics face shows its waveform instead.
        guard song.session == nil else { lyrics = .none; return }
        guard let lyricsService else { lyrics = .unavailable; return }
        // Lyrics written by ear for a song that stopped playing aren't needed now.
        if let write = lyricsWrite, write.song != song.id {
            write.task.cancel()
            lyricsWrite = nil
        }
        Task {
            let result = await lyricsService.lyrics(for: song, audio: audio)
            if player.song?.id == song.id { lyrics = result }
            if result == .unavailable {
                // No source has them: they are written by ear. A failed lookup waits for Retry instead.
                startWritingLyrics(song, audio: audio ?? fileOnPhone(of: song))
                return
            }
            guard case .ready(_, _, true) = result else { return }
            // The copy of a Mac's song can arrive while the lyrics are found.
            await timeLyrics(song, audio: audio ?? fileOnPhone(of: song))
        }
    }

    /// Retry under Lyrics unavailable: the sources are asked again, and lyrics that no source has are written by ear.
    func retryLyrics() {
        guard let song = player.song, let lyricsService else { return }
        lyricsService.forget(song)
        lyrics = .loading
        fetchLyrics(song, audio: fileOnPhone(of: song))
    }

    /// Writes the lyrics of the song that plays by ear when no source has them and nothing writes them already: the
    /// lyrics face shows their progress meanwhile.
    func startWritingLyrics(_ song: Song, audio: URL?) {
        guard player.song?.id == song.id, lyricsService?.unwritten(for: song) == true else { return }
        if let write = lyricsWrite {
            if write.song == song.id {
                lyrics = .writing(lyricsWriteProgress)
                return
            }
            write.task.cancel()
        }
        let id = UUID()
        lyricsWriteProgress = nil
        let task = Task { @MainActor [weak self] in
            await self?.writeLyrics(song, audio: audio)
            if self?.lyricsWrite?.id == id { self?.lyricsWrite = nil }
        }
        lyricsWrite = (song.id, id, task)
    }

    /// Lyrics without times show estimated while they are timed by ear, on a Mac when one times them sooner or better,
    /// and on the iPhone otherwise. A song of a Mac's folders without a file on the iPhone is timed by a Mac that has
    /// it.
    func timeLyrics(_ song: Song, audio: URL?) async {
        guard let lyricsService else { return }
        if let timed = await timeLyricsOnMac(song, audio: audio) {
            if player.song?.id == song.id { lyrics = timed }
            return
        }
        // While a Mac times them for another play of the song, the iPhone doesn't. When the Mac failed, the iPhone
        // times them with the copy of a Mac's song that arrived in the meantime.
        guard !macLyricsTiming.contains(song.id), let audio = audio ?? fileOnPhone(of: song) else { return }
        // The timing is a job that a continued processing task keeps going in the background, with a progress from the
        // iPhone's usual speed, since the fit reports none and iOS ends a task whose progress stops.
        var job: BackgroundWork.Job?
        var ticker: Task<Void, Never>?
        // Only the lyrics timing model takes long enough for a task: a fit that this song's audio hasn't had yet.
        let heard = StemsLookup.file(for: audio) == nil ? "fit-song" : "fit-vocals"
        if AlignerModel.installed, let untimed = lyricsService.untimed(for: song), !untimed.tried.contains(heard) {
            let started = background.begin(.lyrics, key: song.id, song: song.title, step: "Lyrics")
            job = started
            let expected = max(10, (song.duration > 0 ? song.duration : player.duration) / max(0.5, PhoneWorkSpeed.load().fitSpeed))
            let began = Date()
            ticker = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    self?.background.update(started, progress: min(0.95, Date().timeIntervalSince(began) / expected))
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
        let timed = await lyricsService.timed(for: song, audio: audio)
        ticker?.cancel()
        background.end(job)
        guard let timed else { return }
        if player.song?.id == song.id { lyrics = timed }
    }

    func refreshLyricsShift() {
        guard case let .ready(lines, credit, estimated) = foundLyrics, let song = player.song else {
            lyricsTiming = nil
            lyricsMark = nil
            shownLyrics = foundLyrics
            return
        }
        let mark = LyricsShift.mark(of: lines)
        lyricsMark = mark
        lyricsTiming = timing(of: song, mark: mark)
        shownLyrics = .ready(lines: LyricsShift.moved(lines, by: lyricsTiming?.shift ?? 0), credit: credit, estimated: estimated)
    }

    /// The lyrics line at the current time, and the next one.
    var currentLyric: (current: LyricLine?, next: LyricLine?, index: Int?) {
        guard case let .ready(lines, _, _) = lyrics, !lines.isEmpty else { return (nil, nil, nil) }
        let t = player.time
        guard let i = lines.lastIndex(where: { $0.time <= t }) else { return (nil, lines.first, nil) }
        return (lines[i], i + 1 < lines.count ? lines[i + 1] : nil, i)
    }

    func playerChanged() { observers.forEach { $0(self) } }

    /// Files opened in Muskey from another app (Open in, Files) are copied into the Muskey folder and play.
    /// `muskey://link?url=…` from Muskey in the Share sheet shows the link on the songs face. A pairing link isn't
    /// taken here, since any web page can open the app's scheme: a Mac pairs only in Pair a Mac.
    func handle(_ url: URL) {
        if url.isFileURL {
            Task {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                var dest = Library.folder.appendingPathComponent(url.lastPathComponent)
                if url.standardizedFileURL.path != dest.standardizedFileURL.path {
                    dest = Self.copyIn(url, to: dest)
                }
                await library.scanLocal()
                if let song = library.localSongs.first(where: { $0.source.path == dest.lastPathComponent }) {
                    face = .player
                    await player.play(song, context: .single)
                }
            }
        } else if url.scheme == "muskey", url.host == "mic-selftest" {
            #if !APPSTORE
                Task { await MicSelfTest.run() }
            #endif
        } else if let link = ShareInbox.link(from: url) {
            ShareInbox.clear()
            showShared(link)
        }
    }

    /// Copies a file opened from another app into the Muskey folder, and gives where it went. A file of the same name
    /// with other content stays, and the copy takes the next free name, since the folder syncs with the Mac and a song
    /// written over here would be written over there too. The copy is made under a hidden name and then renamed, so
    /// a sync never sees half of it.
    nonisolated static func copyIn(_ url: URL, to dest: URL) -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path), let hash = ContentHash.of(dest), hash == ContentHash.of(url) { return dest }
        let hidden = dest.deletingLastPathComponent().appendingPathComponent(".muskey-\(UUID().uuidString).\(dest.pathExtension)")
        defer { try? fm.removeItem(at: hidden) }
        guard (try? fm.copyItem(at: url, to: hidden)) != nil else { return dest }
        // A name that is taken in between fails the move rather than replacing that file, and the next name is tried.
        for _ in 0 ..< 5 {
            let target = MacLink.unique(dest)
            if (try? fm.moveItem(at: hidden, to: target)) != nil { return target }
        }
        return dest
    }

    /// The link that Muskey in the Share sheet left in the App Group when iOS didn't open the app with it.
    func takeSharedLink() {
        if let link = ShareInbox.take() { showShared(link) }
    }

    /// Turns to the songs face, which takes the link into its search bar. The recording screen stays up over it,
    /// since closing it would stop a recording.
    func showShared(_ link: URL) {
        face = .songs
        sharedLink = link
    }
}

// MARK: Analyze and loudness

extension AppModel {
    /// Keeps what Analyze measured: the loudness in the store, and everything in the file's tags when Save analysis
    /// in tags is on and the file is the iPhone's own. The edit of the tags reads the song again.
    func analysed(_ song: Song, file: URL, facts: SongFacts) async {
        if let loudness = facts.loudness, let peak = facts.peak {
            SongAnalysisStore.shared.storeLoudness(loudness, peak: peak, for: library.song(id: song.id) ?? song)
            fillLoudness(song.id, loudness: loudness, peak: peak)
        }
        // One device writes how the songs of a synced library sound, the Mac, or a sync would find two versions of the file.
        let writes = settings.saveAnalysisTags && song.isLocal, writesSound = writes && mac?.syncMac == nil
        if let sound = facts.sound, !writesSound { sounds.keep(sound, for: library.song(id: song.id) ?? song) }
        guard writes, facts.key != nil || facts.bpm != nil || facts.loudness != nil || facts.sound != nil else { return }
        let values = AnalysisTags.Values(key: facts.key.flatMap(MusicKey.init).map { AnalysisTags.keyText(($0.tonic, $0.minor)) },
                                         bpm: facts.bpm, loudness: facts.loudness, peak: facts.peak, sound: writesSound ? facts.sound.flatMap(SongSound.init(text:)) : nil)
        // After the key is kept by the song's current id, which the edit carries to the song read again.
        Task { @MainActor in
            let written = await AnalysisTags.write(values, to: file)
            // A file that takes no tags, such as a WAV: the measure stays here.
            if !written, writesSound, let sound = facts.sound { sounds.keep(sound, for: library.song(id: song.id) ?? song) }
        }
    }

    /// Measures how the song in `file` sounds, for Analyze.
    private func listen(to song: Song, file: URL, facts: inout SongFacts) async {
        let task = Task.detached(priority: .utility) { try SongListener.listen(to: file) }
        do {
            let found = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            facts.sound = found.sound.text
            if facts.loudness == nil {
                facts.loudness = found.sound.loudness
                facts.peak = found.peak
            }
        } catch SongListener.Failure.tooShort, SongListener.Failure.silent, SongListener.Failure.unreadable {
            sounds.keep("", for: library.song(id: song.id) ?? song)
        } catch {
            // iOS gives an app in the background neither the classifier nor the GPU. The next Analyze measures the song.
            libraryLog.info("Analyze: a song wasn't measured (\(String(describing: error), privacy: .public))")
        }
    }

    /// Measures the loudness of songs on the iPhone whose files have none, once, one after the other in the
    /// background, for Loudness normalization. The store keeps it, and each song plays at its level from then on.
    func measureLoudnessIfNeeded(_ songs: Song...) { measureLoudnessIfNeeded(songs) }

    func measureLoudnessIfNeeded(_ songs: [Song]) {
        guard settings.loudnessNormalization else { return }
        let files = songs.compactMap { song -> (Song, URL)? in
            guard song.loudness == nil, !measuringLoudness.contains(song.id), let file = fileOnPhone(of: song) else { return nil }
            return (song, file)
        }
        guard !files.isEmpty else { return }
        measuringLoudness.formUnion(files.map(\.0.id))
        Task { @MainActor in
            for (song, file) in files {
                let measured = await Task.detached(priority: .utility) { LoudnessMeter.measure(file) }.value
                guard let measured else { continue }
                SongAnalysisStore.shared.storeLoudness(measured.loudness, peak: measured.peak, for: library.song(id: song.id) ?? song)
                fillLoudness(song.id, loudness: measured.loudness, peak: measured.peak)
            }
        }
    }

    /// Fills a song's loudness in the library, and in the player when it plays.
    func fillLoudness(_ id: String, loudness: Double, peak: Double) {
        func fill(_ songs: inout [Song]) -> Song? {
            guard let index = songs.firstIndex(where: { $0.id == id }) else { return nil }
            songs[index].loudness = loudness
            songs[index].peak = peak
            return songs[index]
        }
        let updated = fill(&library.localSongs) ?? fill(&library.macSongs)
        if let updated, player.song?.id == id { player.songChanged(updated) }
    }
}

/// The app's covers, for the views that show them (CoverSupply).
extension AppModel: CoverSupply {}
