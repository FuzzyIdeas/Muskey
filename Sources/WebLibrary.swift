import Accelerate
import AppKit
import AVFoundation
import CryptoKit
import dnssd
import Foundation
import os
import SystemConfiguration

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "WebLibrary")

// What the iPhone app reads from the Mac besides the web remote: the songs of the music folders in Settings > Library with
// their tags, covers by album, the files themselves with a content hash, the stems that the Mac separated, and the
// melody range that it read from their vocals. The app finds the Mac through Bonjour and pairs with the same key as the
// web remote, which it sends in a header.

/// What the Mac remembers about a song from listening to it, by title, artist and album.
struct KnownSong: Sendable {
    var key: String?
    var bpm: Double?
    /// The tempo is Noiseblend's, which no listen confirmed. Spotify counts many slow songs at twice their tempo.
    var bpmOnline = false
    var melodyLow: Double?
    var melodyHigh: Double?

    /// The tempo to list for a song of the music folders: a listen's, or else Noiseblend's at the level of the tempo
    /// that Analyze found in the file, or else Analyze's.
    static func tempo(_ known: KnownSong?, analysed: Double?) -> Double? {
        guard let known, let bpm = known.bpm else { return analysed }
        guard known.bpmOnline, let analysed else { return bpm }
        return TempoDetector.reconcile(heard: analysed, online: bpm)
    }
}

/// The songs of the music folders in Settings > Library with their tags, for the iPhone app. Tags are read once per file with
/// AVFoundation and kept in the cache by path, size and date, so a library of thousands of songs is listed at once after
/// the first walk. Files that weren't read yet are listed by their name until they are, and the answer counts them.
actor WebLibrary {
    static let shared = WebLibrary()

    /// One song as the iPhone app reads it.
    struct Song: Encodable, Sendable {
        let id: String
        /// The music folder of Settings > Library by its name, then the path inside it.
        let path: String
        let title: String
        let artist: String?
        let album: String?
        let track: Int
        let disc: Int
        let duration: Double
        let size: Int64
        let modified: Double
        let hash: String?
        let cover: Bool
        /// The Mac separated the song's instruments, and sends them with `/api/stems`.
        let stems: Bool
        let key: String?
        let bpm: Double?
        /// The loudness and peak from the file's ReplayGain tags, for loudness normalization on the iPhone.
        var loudness: Double? = nil
        var peak: Double? = nil
        let melodyLow: Double?
        let melodyHigh: Double?
        /// The page that the song was downloaded from, and the link of its album, which Muskey keeps in the files that
        /// it downloads.
        var source: String? = nil
        var albumSource: String? = nil
        /// When the file came to the music folder, in seconds since 1970, for the Smart order. A move of the folders
        /// doesn't count.
        var added: Double? = nil
        /// Single, Live or Album for the only song of an album (`AlbumShelfMark`), which the iPhone groups by.
        var shelf: String? = nil
        /// The album shows this song's cover (`TagEdit.Tags.albumCover`).
        var albumCover: Bool? = nil
        /// The same for the artist's Singles or Live, and the name of the picture that either shows in its place.
        var shelfCover: Bool? = nil
        var albumPicture: String? = nil
        /// The artist that the album is listed under, which the iPhone groups by when the file names one.
        var albumArtist: String? = nil
        /// How far the lines of the lyrics are moved (`LyricsTiming.text`), from the file's tags.
        var lyricsTiming: String? = nil
    }

    struct Listing: Encodable, Sendable {
        let mac: String
        let id: String
        let folders: [String]
        let songs: [Song]
        /// Files whose tags aren't read yet, which are listed by their names until they are.
        let pending: Int
        /// The folders hold more songs than the index takes.
        let full: Bool
        /// The name of the music folder with Two-way sync in Settings > Library, whose songs the iPhone has as its own, or
        /// empty when none of the folders has it.
        let synced: String
        /// Noiseblend integration is on, so the iPhone may ask Noiseblend for the Spotify pages of its links too.
        var online = false
    }

    /// What is read from a file once, and kept until its size or date changes.
    private struct Tags: Codable {
        var size: Int64
        var modified: Double
        var title: String?
        var artist: String?
        var album: String?
        /// The artist that the album is listed under, when the file names one.
        var albumArtist: String?
        var track = 0
        var disc = 0
        var duration = 0.0
        var hash: String?
        var cover = false
        /// The key and tempo of a short listen, for songs that Muskey never heard whole.
        var key: String?
        var bpm: Double?
        var analysed = false
        /// The octave choice that last judged `bpm` over the whole song (`tempoCheck`). A tempo found before it, or
        /// read from the file's tags, is judged again once, in the background.
        var tempoChecked: Int?
        var melodyLow: Double?
        var melodyHigh: Double?
        /// The stems file that the melody range was read from, so new stems are read again.
        var melodyFrom: String?
        var links: SourceLinks.Pair?
        var shelf: AlbumShelfMark?
        /// The album shows this song's cover. Read again with every change of the file, so older entries have none.
        var albumCover: Bool?
        /// The same for the artist's Singles or Live, and the name of the picture that either shows in its place.
        var shelfCover: Bool?
        var albumPicture: String?
        /// The loudness and peak from the file's ReplayGain tags.
        var loudness: Double?
        var peak: Double?
        /// How far the lines of the lyrics are moved (`LyricsTiming.text`).
        var lyricsTiming: String?
        /// How the song sounds (`SongSound.text`), from the file's tags, or from a listen whose findings the file can't
        /// keep.
        var sound: String?
        /// The content whose listen measured nothing, such as a jingle or silence, so it isn't tried again.
        var soundFailed: String?
        /// The same for a file whose instruments the separation model couldn't hear.
        var stemsFailed: String?
        /// What the tags were read for, which `current` raises when a new tag is read: a file read before is read
        /// again in the background, and its old tags serve until then.
        var version: Int?

        /// 2 reads the source links, 3 the album artist, 4 the key, tempo and ReplayGain that Analyze saves,
        /// 5 the timing of the lyrics.
        static let current = 5
        var stale: Bool { (version ?? 1) < Self.current }

        /// 1 picks the octave that people tap along to from the whole song (`PerceivedTempo`), where Analyze before it
        /// kept Essentia's octave, or chose it from 30 seconds. 2 keeps the tempo at 58 BPM or faster, since 1 halved many
        /// songs to 45 BPM.
        static let tempoCheck = 2
        var tempoUnchecked: Bool { bpm != nil && (tempoChecked ?? 0) < Self.tempoCheck }
    }

    private var tags: [String: Tags] = [:]
    /// Songs whose key Muskey doesn't remember, which get a short listen once their tags are read.
    private var unknownKeys: Set<String> = []
    private var loaded = false
    private var dirty = false
    private var waiting: [URL] = []
    private var worker: Task<Void, Never>?
    private var covers: [String: Data] = [:]

    private static var file: URL {
        // `--analyze-folder` keeps what it reads out of the app's list.
        if let test = TestFlags.value("--library-tags") { return URL(fileURLWithPath: test) }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey/Library/tags.json")
    }

    /// The file of the music folders whose tags name a song that another app plays: the same title, the same artist
    /// when both are known, and a length within 2 seconds, or the same album and artist when a length is missing.
    func file(title: String, artist: String?, album: String?, duration: Double?) -> String? {
        load()
        func plain(_ text: String?) -> String? {
            guard let text else { return nil }
            let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespaces)
            return folded.isEmpty ? nil : folded
        }
        guard let title = plain(title) else { return nil }
        let artist = plain(artist), album = plain(album)
        let length = duration.flatMap { $0 > 0 ? $0 : nil }
        for (path, tag) in tags where plain(tag.title) == title {
            // Now Playing can name every artist of a song where its tags name the first one.
            let sameArtist = artist.flatMap { artist in plain(tag.artist).map { artist == $0 || artist.contains($0) || $0.contains(artist) } }
            if sameArtist == false { continue }
            if let length, tag.duration > 0 {
                guard abs(tag.duration - length) <= 2 else { continue }
            } else {
                guard sameArtist == true, let album, plain(tag.album) == album else { continue }
            }
            guard FileManager.default.isReadableFile(atPath: path) else { continue }
            return path
        }
        return nil
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: Self.file), let decoded = try? JSONDecoder().decode([String: Tags].self, from: data) { tags = decoded }
    }

    private var saving = false
    /// The files that `measure` wrote, until `retagged` is told about them.
    private var justMeasured: Set<String> = []

    /// Writes the list after a while, since Analyze changes it with every song.
    private func saveSoon() {
        guard !saving else { return }
        saving = true
        Task {
            try? await Task.sleep(for: .seconds(15))
            saving = false
            save()
        }
    }

    private func save() {
        guard dirty else { return }
        dirty = false
        let data = try? JSONEncoder().encode(tags)
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data?.write(to: Self.file, options: .atomic)
    }

    /// The songs of `index`. Waits up to two seconds for files that weren't read yet, which a small library needs once.
    func listing(_ index: FolderIndex, known: @Sendable ([[String?]]) async -> [KnownSong?]) async -> Listing {
        load()
        let roots = Self.rootNames(index)
        var fresh: [URL] = []
        var stats: [(size: Int64, modified: Double)?] = []
        for song in index.songs {
            let values = try? song.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let stat = values.map { (Int64($0.fileSize ?? 0), $0.contentModificationDate?.timeIntervalSince1970 ?? 0) }
            stats.append(stat)
            if let stat, tags[song.url.path].map({ $0.size != stat.0 || $0.modified != stat.1 || $0.stale }) ?? true { fresh.append(song.url) }
        }
        if !fresh.isEmpty {
            let current = Set(waiting.map(\.path))
            waiting.append(contentsOf: fresh.filter { !current.contains($0.path) })
            analyseAfterReads = true
            startWorker()
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline, worker != nil, fresh.contains(where: { tags[$0.path] == nil }) {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let read = index.songs.map { tags[$0.url.path] }
        let names: [[String?]] = index.songs.indices.map { i in
            [read[i]?.title ?? SongName.title(index.songs[i].url.deletingPathExtension().lastPathComponent), read[i]?.artist, read[i]?.album]
        }
        let knowns = await known(names)
        var pending = 0
        var songs: [Song] = []
        songs.reserveCapacity(index.songs.count)
        for (i, song) in index.songs.enumerated() {
            let tag = read[i]
            let current = tag.map { t in stats[i].map { t.size == $0.size && t.modified == $0.modified } ?? false } ?? false
            if !current { pending += 1 }
            let known = i < knowns.count ? knowns[i] : nil
            if known?.key == nil, tag?.analysed != true { unknownKeys.insert(song.url.path) }
            let stems = StemsCache.url(for: song.url.path).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            songs.append(Song(
                id: song.id, path: Self.path(of: song, in: index, roots: roots),
                title: tag?.title ?? song.name, artist: tag?.artist, album: tag?.album, track: tag?.track ?? 0, disc: tag?.disc ?? 0,
                duration: tag?.duration ?? 0, size: stats[i]?.size ?? 0, modified: stats[i]?.modified ?? 0, hash: tag?.hash,
                cover: tag?.cover ?? false, stems: stems, key: known?.key ?? tag?.key, bpm: KnownSong.tempo(known, analysed: tag?.bpm),
                loudness: tag?.loudness, peak: tag?.peak, melodyLow: known?.melodyLow ?? tag?.melodyLow, melodyHigh: known?.melodyHigh ?? tag?.melodyHigh,
                source: tag?.links?.song, albumSource: tag?.links?.album,
                added: song.added == .distantPast ? nil : song.added.timeIntervalSince1970.rounded(), shelf: tag?.shelf?.rawValue,
                albumCover: tag?.albumCover, shelfCover: tag?.shelfCover, albumPicture: tag?.albumPicture,
                albumArtist: tag?.albumArtist, lyricsTiming: tag?.lyricsTiming
            ))
        }
        // The tags that the Mac's albums asked for may still be read, and the listens wait for them.
        if fresh.isEmpty { if worker == nil { Task { await analyse() } } else { analyseAfterReads = true } }
        let syncedPath = WebSync.folder.map { realPath($0.path) }
        let synced = index.roots.first { index.folders[$0].path == syncedPath }.map { roots[$0] ?? index.folders[$0].name } ?? ""
        return Listing(mac: WebRemote.computerName, id: WebRemote.macID, folders: index.roots.map { roots[$0] ?? index.folders[$0].name },
                       songs: songs, pending: pending, full: index.full, synced: synced, online: OnlineLinks.allowed)
    }

    /// The music folders of Settings > Library by their names in the listing, which the iPhone's paths start with.
    static func roots(of index: FolderIndex) -> [WebTrash.Root] {
        let names = rootNames(index)
        return index.roots.map { WebTrash.Root(name: names[$0] ?? index.folders[$0].name, path: index.folders[$0].path) }
    }

    /// The names of the music folders of Settings > Library, numbered when two share a name.
    private static func rootNames(_ index: FolderIndex) -> [Int: String] {
        var names: [Int: String] = [:]
        var used: [String: Int] = [:]
        for root in index.roots {
            let name = index.folders[root].name
            used[name, default: 0] += 1
            names[root] = used[name]! > 1 ? "\(name) \(used[name]!)" : name
        }
        return names
    }

    private static func path(of song: FolderIndex.Song, in index: FolderIndex, roots: [Int: String]) -> String {
        var folder = song.folder
        while let parent = index.folders[folder].parent { folder = parent }
        let root = index.folders[folder].path
        let inside = String(song.url.path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return "\(roots[folder] ?? index.folders[folder].name)/\(inside)"
    }

    /// Reads the files that wait, one at a time: tags first, then the short listens for keys and the melody ranges,
    /// which take longer.
    private func startWorker() {
        guard worker == nil else { return }
        worker = Task(priority: .utility) { [weak self] in
            while let self, let url = await self.next() {
                let tags = await Self.read(url)
                await self.keep(tags, for: url)
            }
            await self?.workerEnded()
        }
    }

    private func next() -> URL? {
        guard !waiting.isEmpty else { return nil }
        return waiting.removeFirst()
    }

    private func keep(_ tags: Tags?, for url: URL) {
        guard let tags else { return }
        var kept = tags
        // An edit that a sync brought from an iPhone, unlike one of the tag editor here, comes as a changed file.
        if let old = self.tags[url.path], old.albumCover != tags.albumCover || old.shelfCover != tags.shelfCover
            || old.albumPicture != tags.albumPicture || old.cover != tags.cover {
            covers.removeAll()
            coversEdited = true
        }
        // A song that changed keeps what was learned about it only while its content is the same.
        if let old = self.tags[url.path], old.hash == tags.hash {
            kept.key = old.key
            kept.bpm = old.bpm
            kept.tempoChecked = old.tempoChecked
            kept.analysed = old.analysed
            kept.melodyLow = old.melodyLow
            kept.melodyHigh = old.melodyHigh
            kept.melodyFrom = old.melodyFrom
            kept.sound = SongSound.fuller(tags.sound, old.sound)
            kept.soundFailed = old.soundFailed
            kept.stemsFailed = old.stemsFailed
        } else if let old = self.tags[url.path], old.duration > 0, abs(old.duration - tags.duration) < 0.02 {
            // The same audio with tags that another Mac or the iPhone wrote, which a sync brought. What the listens found
            // stays, and what the new tags say about the key and the tempo counts first.
            if kept.key == nil { kept.key = old.key }
            if kept.bpm == nil { kept.bpm = old.bpm }
            if let new = kept.bpm, let was = old.bpm, abs(new - was) < 0.6 {
                kept.bpm = was
                kept.tempoChecked = old.tempoChecked
            }
            kept.analysed = kept.analysed || old.analysed
            kept.melodyLow = old.melodyLow
            kept.melodyHigh = old.melodyHigh
            kept.melodyFrom = old.melodyFrom
            kept.sound = SongSound.fuller(tags.sound, old.sound)
        }
        self.tags[url.path] = kept
        dirty = true
        if self.tags.count % 200 == 0 { save() }
    }

    private func workerEnded() async {
        worker = nil
        save()
        if coversEdited {
            coversEdited = false
            await MainActor.run { NotificationCenter.default.post(name: Self.coversChanged, object: nil) }
        }
        // Only a listing for the iPhone or the web remote starts the listens. The Mac's albums read the tags alone.
        guard analyseAfterReads else { return }
        analyseAfterReads = false
        await analyse()
    }

    /// A listing asked for the songs while their tags were read, so the short listens follow the reads.
    private var analyseAfterReads = false

    /// What the Mac's albums take from the tags of a song.
    struct AlbumTags: Sendable {
        let title: String?
        let artist: String?
        let album: String?
        let track: Int
        let disc: Int
        let duration: Double
        var links: SourceLinks.Pair? = nil
        var shelf: AlbumShelfMark? = nil
        var albumArtist: String? = nil
        /// The album shows this song's cover.
        var albumCover = false
        /// The tempo that Analyze saved in the file's tags, or that a short listen found.
        var bpm: Double? = nil

        /// The artist that the song's album is listed under: the album artist when the file names one, else the
        /// song's artist.
        var albumOwner: String? { albumArtist ?? artist }
    }

    /// The tags of the songs of `index` for the Mac's albums: the ones read before, without the checks of `listing`. No
    /// file is looked at and nothing is listened to. Files whose tags weren't read yet are read in the background, and
    /// `pending` counts them, so the albums can be grouped again once they are.
    func albumTags(_ index: FolderIndex) -> (tags: [AlbumTags?], pending: Int) {
        load()
        var unread: [URL] = []
        // Tags read before a new tag was read are read again, and count as read until then.
        var stale: [URL] = []
        let read: [AlbumTags?] = index.songs.map { song in
            guard let tag = tags[song.url.path] else {
                unread.append(song.url)
                return nil
            }
            if tag.stale { stale.append(song.url) }
            return AlbumTags(title: tag.title, artist: tag.artist, album: tag.album, track: tag.track, disc: tag.disc, duration: tag.duration,
                             links: tag.links, shelf: tag.shelf, albumArtist: tag.albumArtist, albumCover: tag.albumCover == true, bpm: tag.bpm)
        }
        if !unread.isEmpty || !stale.isEmpty {
            let current = Set(waiting.map(\.path))
            waiting.append(contentsOf: (unread + stale).filter { !current.contains($0.path) })
            startWorker()
        } else if worker == nil, !analysing, tags.values.contains(where: \.tempoUnchecked) {
            // The albums show the tempos too, so their octaves are checked without a listing from the iPhone.
            Task { await recheckTempos() }
        }
        return (read, unread.count)
    }

    private var analysing = false

    /// Short listens for the keys of songs that Muskey never heard, and the melody ranges of songs whose stems the Mac
    /// keeps, after the tags of every song were read.
    private func analyse() async {
        guard !analysing else { return }
        analysing = true
        defer { analysing = false }
        let paths = tags.keys.sorted()
        var analysed = 0
        for path in paths {
            // New files to read stop the listens, which go on once they are read.
            if !waiting.isEmpty { analyseAfterReads = true }
            guard waiting.isEmpty, !Task.isCancelled else { break }
            guard var tag = tags[path], FileManager.default.fileExists(atPath: path) else { continue }
            let url = URL(fileURLWithPath: path)
            let stems = StemsCache.url(for: path).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            guard unknownKeys.contains(path) && !tag.analysed || stems != nil && stems?.lastPathComponent != tag.melodyFrom else { continue }
            // A melody range is kept next to a key, so a song with new stems gets its key too.
            if unknownKeys.contains(path) || stems != nil, !tag.analysed {
                let found = await QueueItem.analyse(url, duration: tag.duration > 0 ? tag.duration : nil)
                tag.key = found.key?.code
                tag.bpm = found.bpm
                tag.tempoChecked = Tags.tempoCheck
                tag.analysed = true
            }
            if let stems, stems.lastPathComponent != tag.melodyFrom {
                let range = await Task.detached(priority: .utility) { MelodyRange.read(stems) }.value
                tag.melodyFrom = stems.lastPathComponent
                tag.melodyLow = range?.low
                tag.melodyHigh = range?.high
                if let range {
                    let song: [String?] = [tag.title ?? SongName.title(url.deletingPathExtension().lastPathComponent), tag.artist, tag.album]
                    let key = tag.key.flatMap { DetectedKey(name: $0) }
                    await MainActor.run { WebRemote.shared.storeMelody(song, range.low, range.high, key) }
                    log.info("library: melody range \(range.low, format: .fixed(precision: 1)) to \(range.high, format: .fixed(precision: 1)) for a song with stems")
                }
            }
            // The file may have been read again while the listen ran.
            guard tags[path]?.hash == tag.hash else { continue }
            tags[path] = tag
            dirty = true
            // A large library takes hours of listens, which a quit would otherwise lose.
            analysed += 1
            if analysed % 50 == 0 { save() }
        }
        save()
        await checkTempos()
    }

    /// Judges again, once, the octave of the tempos that were found before the octave choice read the whole song, or
    /// that the files' tags carry, while no listen runs.
    private func recheckTempos() async {
        guard !analysing else { return }
        analysing = true
        defer { analysing = false }
        await checkTempos()
    }

    /// The octave of each tempo that `tempoCheck` didn't judge yet, from the whole song, without running the beat
    /// tracker again: the stored tempo's half, itself or its double. One song at a time at background priority, and
    /// new files to read stop it until they are read.
    private func checkTempos() async {
        let paths = tags.keys.sorted().filter { tags[$0]?.tempoUnchecked == true }
        guard !paths.isEmpty else { return }
        var checked = 0, changed = 0
        let started = Date()
        for path in paths {
            guard waiting.isEmpty, !Task.isCancelled else { break }
            guard let tag = tags[path], let bpm = tag.bpm, tag.tempoUnchecked else { continue }
            let url = URL(fileURLWithPath: path)
            let found = FileManager.default.fileExists(atPath: path)
                ? await Task.detached(priority: .background) { await PerceivedTempo.estimate(file: url, detected: bpm) }.value
                : nil
            // The file may have been read again while its tempo was checked.
            guard var current = tags[path], current.hash == tag.hash, current.bpm == bpm else { continue }
            if let found, abs(found.bpm / bpm - 1) > 0.01 {
                log.info("library: tempo \(bpm, format: .fixed(precision: 1)) is \(found.bpm, format: .fixed(precision: 1)) BPM, confidence \(found.confidence, format: .fixed(precision: 2))")
                current.bpm = found.bpm
                changed += 1
            }
            current.tempoChecked = Tags.tempoCheck
            tags[path] = current
            dirty = true
            checked += 1
            if checked % 50 == 0 { save() }
        }
        save()
        log.info("library: checked the octave of \(checked) tempos in \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) s, \(changed) changed")
    }

    /// Keys that Analyze found for songs outside the folders, such as Recents songs that played too briefly for a key,
    /// until Muskey quits.
    private var listened: [String: (key: String?, bpm: Double?)] = [:]

    /// The keys that Analyze found for these files, so Recents lists them.
    func analysedKeys(_ paths: [String]) -> [String: (key: String?, bpm: Double?)] {
        var keys: [String: (key: String?, bpm: Double?)] = [:]
        for path in paths {
            if let found = listened[path] {
                keys[path] = found
            } else if let tag = tags[path], tag.analysed, tag.key != nil {
                keys[path] = (tag.key, tag.bpm)
            }
        }
        return keys
    }

    /// The key and tempo of one song, for Analyze on the iPhone and the web remote: the ones that Muskey heard or a
    /// short listen found before, or else a short listen now, ahead of the listens that run in the background.
    func key(of path: String, known: @Sendable ([[String?]]) async -> [KnownSong?]) async -> (key: String?, bpm: Double?) {
        let found = await finding(of: path, known: known)
        save(key: found.key, bpm: found.bpm, of: path)
        return found
    }

    /// The same without writing it into the file's tags.
    private func finding(of path: String, known: @Sendable ([[String?]]) async -> [KnownSong?]) async -> (key: String?, bpm: Double?) {
        load()
        let url = URL(fileURLWithPath: path)
        let tag = tags[path]
        let names: [String?] = [tag?.title ?? SongName.title(url.deletingPathExtension().lastPathComponent), tag?.artist, tag?.album]
        if let heard = await known([names]).first ?? nil, let key = heard.key { return (key, KnownSong.tempo(heard, analysed: tag?.bpm)) }
        if let tag, tag.analysed { return (tag.key, tag.bpm) }
        if let found = listened[path] { return found }
        let found = await QueueItem.analyse(url, duration: (tag?.duration ?? 0) > 0 ? tag?.duration : nil)
        listened[path] = (found.key?.code, found.bpm)
        // The tags may have been read again while the listen ran, or not at all yet: the background listen keeps it then.
        if var current = tags[path], current.hash == tag?.hash {
            current.key = found.key?.code
            current.bpm = found.bpm
            current.tempoChecked = Tags.tempoCheck
            current.analysed = true
            tags[path] = current
            dirty = true
            save()
        }
        log.info("library: key \(found.key?.code ?? "none", privacy: .public) for a song without one")
        return (found.key?.code, found.bpm)
    }

    // MARK: How songs sound

    /// The songs of the folders that no listen measured yet, in the order of the folders, the measured ones whose instruments
    /// the separation model hasn't heard while it is installed (`partial`), and how many there are to measure in all. A song
    /// shorter than a jingle, or whose listen measured nothing, counts in none of them.
    func unmeasured(_ index: FolderIndex) async -> (left: [URL], partial: [URL], total: Int) {
        load()
        var left: [URL] = [], partial: [URL] = [], total = 0
        let hears = StemSampler.installed
        for song in index.songs {
            let path = song.url.path
            if tags[path] == nil, let read = await Self.read(song.url) { keep(read, for: song.url) }
            guard let tag = tags[path], tag.duration >= SongListener.shortest, tag.soundFailed == nil || tag.soundFailed != tag.hash else { continue }
            total += 1
            if tag.sound == nil {
                left.append(song.url)
            } else if hears, tag.stemsFailed == nil || tag.stemsFailed != tag.hash, !SongSound.hasStems(tag.sound ?? "") {
                partial.append(song.url)
            }
        }
        return (left, partial, total)
    }

    /// Listens to a song and keeps how it sounds, with its key, tempo and loudness when they aren't known either: in the
    /// file's tags in one write, or here when the tags aren't written. False when the listen measured nothing, and nil
    /// when it should be tried again later. Without `writes`, the measures stay here, for a song whose file another Mac
    /// writes. With `instruments`, the separation model hears how much of the song each instrument has, also for a song that
    /// has every other measure.
    func measure(_ url: URL, writes: Bool = true, instruments: InstrumentEar? = nil, known: @Sendable ([[String?]]) async -> [KnownSong?]) async -> Bool? {
        let path = url.path
        guard let read = await Self.read(url) else { return nil }
        // Another device may have measured the song since the list was made.
        let before = SongSound(text: read.sound)
        if let before, before.stems != nil || instruments == nil {
            keep(read, for: url)
            return true
        }
        var heard: (sound: SongSound, peak: Double?), deaf = false
        do {
            if let before { heard = (before, nil) } else {
                let new = try await Task.detached(priority: .utility) { try SongListener.listen(to: url) }.value
                heard = (new.sound, new.peak)
            }
            if let instruments {
                do {
                    heard.sound.keep(stems: try await instruments.amounts(of: url))
                } catch let failure as StemSampler.Failure {
                    log.notice("library: the instruments of a song weren't heard (\(String(describing: failure), privacy: .public))")
                    deaf = true
                }
            }
        } catch {
            log.notice("library: a song wasn't measured (\(String(describing: error), privacy: .public))")
            switch error {
            case SongListener.Failure.tooShort, SongListener.Failure.silent, SongListener.Failure.unreadable:
                keep(read, for: url)
                tags[path]?.soundFailed = read.hash
                dirty = true
                return false
            default: return nil
            }
        }
        let found = await finding(of: path, known: known)
        guard !Task.isCancelled else { return nil }
        // A file that changed while the listen ran is a new download or another edit: it waits for the next round.
        guard ContentHash.of(url) == read.hash else { return nil }
        if before != nil, deaf {
            if tags[path]?.hash != read.hash { keep(read, for: url) }
            tags[path]?.stemsFailed = read.hash
            dirty = true
            return true
        }
        if writes, Self.savesAnalysis {
            let values = AnalysisTags.Values(key: found.key.flatMap(AnalysisTags.parseKey).map(AnalysisTags.keyText), bpm: found.bpm,
                                             loudness: heard.sound.loudness, peak: heard.peak, sound: heard.sound)
            // The tag editor tells `retagged`, which reads the new tags. They are read here as well, so a song never
            // counts as unmeasured right after it was measured.
            justMeasured.insert(path)
            if await AnalysisTags.write(values, to: url), let new = await Self.read(url), new.sound != nil {
                if tags[path]?.hash != new.hash || tags[path]?.sound != new.sound { keep(new, for: url) }
                if deaf { tags[path]?.stemsFailed = new.hash }
                return true
            }
        }
        if tags[path]?.hash != read.hash { keep(read, for: url) }
        if deaf { tags[path]?.stemsFailed = read.hash }
        tags[path]?.sound = heard.sound.text
        if read.loudness == nil {
            tags[path]?.loudness = heard.sound.loudness
            tags[path]?.peak = heard.peak
        }
        dirty = true
        saveSoon()
        return true
    }

    /// What is known of how the songs sound, for the presets and the smart shuffle.
    struct Measured: Sendable {
        let path: String
        let hash: String?
        let title: String
        let artist: String
        let album: String
        let duration: Double
        let sound: String
        let bpm: Double?
        /// The key as the tags write it, such as `F#m`.
        var key: String? = nil
    }

    func measured() -> [Measured] {
        load()
        return tags.compactMap { path, tag in
            guard let sound = tag.sound else { return nil }
            let url = URL(fileURLWithPath: path), folder = url.deletingLastPathComponent().lastPathComponent
            return Measured(path: path, hash: tag.hash, title: tag.title ?? SongName.title(url.deletingPathExtension().lastPathComponent),
                            artist: tag.artist ?? folder, album: tag.album ?? folder, duration: tag.duration, sound: sound, bpm: tag.bpm, key: tag.key)
        }
    }

    func saveNow() { save() }

    func sound(of path: String) -> String? { tags[path]?.sound }

    /// `GET /api/sounds`.
    struct Sounds: Encodable, Sendable {
        /// Changes whenever a song was measured, came or went. A device that has this version gets no songs.
        let version: String
        /// The measures by the song's id in the listing. An empty one says that the song can't be measured, such as a silent
        /// one, so a device doesn't count it as a song to analyze.
        var songs: [String: String]?
    }

    func sounds(_ index: FolderIndex, since version: String?) -> Sounds {
        load()
        var hasher = SHA256(), songs: [String: String] = [:]
        for song in index.songs {
            guard let tag = tags[song.url.path], let sound = tag.sound ?? (tag.soundFailed != nil && tag.soundFailed == tag.hash ? "" : nil) else { continue }
            songs[song.id] = sound
            // With the measure itself, which changes without the file while the tags aren't written.
            hasher.update(data: Data("\(song.id)\(tag.hash ?? "")\(sound)\n".utf8))
        }
        let current = hasher.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
        return Sounds(version: current, songs: current == version ? nil : songs)
    }

    /// Settings > Library > Save analysis in tags: what Analyze found goes into the tags of a song of the music folders
    /// that lacks them, with its loudness measured over the whole file, after the answer went out.
    static var savesAnalysis: Bool { UserDefaults.standard.object(forKey: "saveAnalysisTags") as? Bool ?? true }

    private func save(key: String?, bpm: Double?, of path: String) {
        guard Self.savesAnalysis, let tag = tags[path], key != nil || bpm != nil || tag.loudness == nil else { return }
        let url = URL(fileURLWithPath: path)
        Task.detached(priority: .utility) {
            let measured = tag.loudness == nil ? LoudnessMeter.measure(url) : nil
            let values = AnalysisTags.Values(key: key.flatMap(AnalysisTags.parseKey).map(AnalysisTags.keyText), bpm: bpm,
                                             loudness: measured?.loudness, peak: measured?.peak)
            if await AnalysisTags.write(values, to: url) {
                log.info("library: Analyze saved its findings in the tags of a song")
            }
        }
    }

    /// The tags of a file as the iPhone gets them, for `--add-link`.
    static func describe(_ url: URL) async -> String? {
        guard let tags = await read(url) else { return nil }
        return "title \(tags.title ?? "none"), artist \(tags.artist ?? "none"), album \(tags.album ?? "none"), track \(tags.track), "
            + String(format: "%.1f s, ", tags.duration) + (tags.cover ? "cover" : "no cover")
            + (tags.links.map { ", source \($0.song ?? "none"), album source \($0.album ?? "none")" } ?? "")
    }

    /// Tags kept before the links were read count as stale and are read again, and tags read since don't.
    static func staleSelfTest() -> Bool {
        let old = try? JSONDecoder().decode(Tags.self, from: Data(#"{"size":10,"modified":1,"title":"Lantern Song","track":0,"disc":0,"duration":0,"cover":false,"analysed":true}"#.utf8))
        let new = try? JSONDecoder().decode(Tags.self, from: Data(#"{"size":10,"modified":1,"track":0,"disc":0,"duration":0,"cover":false,"analysed":false,"version":\#(Tags.current)}"#.utf8))
        return old?.stale == true && new?.stale == false
    }

    /// The tags of one file, the hash of its content, and whether it carries a cover. The title, artist and album are
    /// read as Recents reads them, so the keys that Muskey remembers by them match.
    private static func read(_ url: URL) async -> Tags? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
        var tags = Tags(size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0)
        tags.hash = ContentHash.of(url)
        let asset = AVURLAsset(url: url)
        let common = (try? await asset.load(.commonMetadata)) ?? []
        func string(_ key: AVMetadataKey) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: common, withKey: key, keySpace: .common).first,
                  let value = try? await item.load(.stringValue), !value.isEmpty
            else { return nil }
            return value
        }
        tags.title = await string(.commonKeyTitle).map(SongName.title)
        tags.artist = await string(.commonKeyArtist)
        tags.album = await string(.commonKeyAlbumName)
        tags.cover = !AVMetadataItem.metadataItems(from: common, withKey: AVMetadataKey.commonKeyArtwork, keySpace: .common).isEmpty
        if tags.title == nil {
            let named = SongName.split(url.deletingPathExtension().lastPathComponent)
            if tags.artist == nil, let artist = named.artist {
                tags.artist = artist
                tags.title = named.title
            }
        }
        let metadata = (try? await asset.load(.metadata)) ?? []
        let links = await SourceLinks.read(metadata)
        tags.links = links.isEmpty ? nil : links
        tags.shelf = await TagEdit.shelfMark(metadata)
        tags.albumArtist = await TagEdit.albumArtist(metadata)
        let marks = await TagEdit.coverMarks(metadata)
        tags.albumCover = marks.album ? true : nil
        tags.shelfCover = marks.shelf ? true : nil
        tags.albumPicture = marks.picture
        tags.lyricsTiming = await TagEdit.lyricsTiming(metadata)
        // A key that Analyze saved, or that another app wrote, needs no listen.
        let analysis = await AnalysisTags.read(metadata)
        if let key = analysis.key {
            tags.key = key
            tags.bpm = analysis.bpm
            tags.analysed = true
        }
        tags.loudness = analysis.loudness
        tags.peak = analysis.peak
        tags.sound = analysis.sound?.text
        tags.version = Tags.current
        for item in metadata {
            guard let identifier = item.identifier else { continue }
            let track = [AVMetadataIdentifier.iTunesMetadataTrackNumber, .id3MetadataTrackNumber].contains(identifier)
            let disc = [AVMetadataIdentifier.iTunesMetadataDiscNumber, .id3MetadataPartOfASet].contains(identifier)
            guard track || disc else { continue }
            var number = 0
            if let data = try? await item.load(.dataValue), data.count >= 4, identifier.rawValue.hasPrefix("itsk") {
                // iTunes keeps the number and the count as big-endian 16-bit values after two bytes of padding.
                number = Int(data[data.startIndex + 2]) << 8 | Int(data[data.startIndex + 3])
            } else if let n = try? await item.load(.numberValue) {
                number = n.intValue
            } else if let text = try? await item.load(.stringValue) {
                number = Int(text.split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
            }
            if track { tags.track = number } else { tags.disc = number }
        }
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 { tags.duration = seconds }
        return tags
    }

    /// A song file whose tags Muskey edited: where it was and where it is now.
    struct Retag: Sendable {
        let from: String
        let to: URL
    }

    /// Reads the tags of songs that Muskey edited again, at once, and keeps what was learned about each one (its key,
    /// tempo and melody range), since its audio is the same. `stems` gives the new name of each stems file that was
    /// renamed with its song. The covers of every album are read again.
    func retagged(_ changes: [Retag], stems: [String: String]) async {
        load()
        var coversChange = false
        for change in changes {
            let old = tags.removeValue(forKey: change.from) ?? tags.removeValue(forKey: change.to.path)
            guard var new = await Self.read(change.to) else { continue }
            if let old {
                new.key = old.key
                new.bpm = old.bpm
                new.tempoChecked = old.tempoChecked
                new.analysed = old.analysed
                new.melodyLow = old.melodyLow
                new.melodyHigh = old.melodyHigh
                new.melodyFrom = old.melodyFrom.map { stems[$0] ?? $0 }
                new.sound = SongSound.fuller(new.sound, old.sound)
            }
            // Analyze writes only measures, one song after the other, and the covers in memory stay.
            coversChange = coversChange || change.from != change.to.path || old == nil || old?.artist != new.artist || old?.album != new.album
                || old?.albumArtist != new.albumArtist || old?.cover != new.cover || old?.albumPicture != new.albumPicture
                || old?.albumCover != new.albumCover || old?.shelfCover != new.shelfCover
            tags[change.to.path] = new
            unknownKeys.remove(change.from)
        }
        guard !changes.isEmpty else { return }
        if coversChange { covers.removeAll() }
        dirty = true
        // Analyze writes one song after the other. An edit in the tag editor is saved at once, as a quit right after it would
        // lose the key and the tempo that it carried to the new tags.
        if changes.filter({ justMeasured.remove($0.to.path) != nil }).count == changes.count { saveSoon() } else { save() }
    }

    /// The cover of an album, from the song picked for it or the first of its songs that carries one, as a JPEG of at most 1000 pixels.
    func cover(artist: String, album: String, index: FolderIndex) async -> Data? {
        load()
        let key = "\(artist.lowercased())\u{1F}\(album.lowercased())"
        if let data = covers[key] { return data }
        let candidates = index.songs.filter { song in
            guard let tag = tags[song.url.path], tag.cover || tag.albumPicture != nil else { return false }
            // Songs without tags are grouped under their folder's name on the iPhone, and the songs of an album with an
            // album artist under that artist. Older iPhone builds ask with the song's artist, so either name matches.
            let songArtist = tag.artist ?? song.url.deletingLastPathComponent().lastPathComponent
            let songAlbum = tag.album ?? song.url.deletingLastPathComponent().lastPathComponent
            guard songAlbum.lowercased() == album.lowercased() else { return false }
            return songArtist.lowercased() == artist.lowercased() || tag.albumArtist?.lowercased() == artist.lowercased()
        }
        return await cover(key: key, from: picked(candidates.map(\.url), shelf: false), shelf: false)
    }

    /// The cover of an album of the Mac's albums, from its own files, which saves the search through every song. Its
    /// `id` is the key that the covers are kept under.
    func cover(of album: MacAlbum) async -> Data? {
        load()
        if let data = covers[album.id] { return data }
        if let data = await cover(key: album.id, from: files(of: album), shelf: album.shelf != nil) { return data }
        // A Singles or Live shelf without cover art shows the artist's picture, which isn't kept with the covers read
        // from the files, so the next cover asked for after Noiseblend integration is turned off has none.
        guard let shelf = album.shelf else { return nil }
        return await ArtistPicture.data(artist: album.artist, shelf: shelf)
    }

    /// The songs of an album that carry a cover, with the song picked for the album's cover first.
    private func files(of album: MacAlbum) -> [URL] {
        let files = album.songs.map(\.url).filter { tags[$0.path].map { $0.cover || $0.albumPicture != nil } == true }
        return picked(files, shelf: album.shelf != nil)
    }

    /// The song was picked for the cover of its album, or for its artist's Singles or Live, which hold songs that may
    /// be picked for other albums.
    private func isPicked(_ file: URL, shelf: Bool) -> Bool {
        (shelf ? tags[file.path]?.shelfCover : tags[file.path]?.albumCover) == true
    }

    private func picked(_ files: [URL], shelf: Bool) -> [URL] {
        guard let i = files.firstIndex(where: { isPicked($0, shelf: shelf) }), i > 0 else { return files }
        var files = files
        files.insert(files.remove(at: i), at: 0)
        return files
    }

    /// A changed file gave an album another cover, which the albums on screen hear about once the reads are done.
    private var coversEdited = false

    /// Posted on the main thread after `coversEdited`.
    static let coversChanged = Notification.Name("com.lowtechguys.Muskey.libraryCoversChanged")

    private func cover(key: String, from files: [URL], shelf: Bool) async -> Data? {
        if let file = files.first, isPicked(file, shelf: shelf), tags[file.path]?.albumPicture != nil,
           let picture = await TagEdit.albumPicture(of: file) {
            if covers.count >= 300 { covers.removeAll() }
            covers[key] = picture
            return picture
        }
        for url in files.prefix(4) {
            guard let image = await QueueItem.cover(of: url), let jpeg = SongTags.jpeg(image) else { continue }
            if covers.count >= 300 { covers.removeAll() }
            covers[key] = jpeg
            return jpeg
        }
        return nil
    }
}

/// The lowest and highest notes sung in a song, read from the vocals of its stems: the pitch of each voiced moment
/// with YIN, then the 5th and 95th percentiles, so a few slides and breaths don't stretch the range.
enum MelodyRange {
    static func read(_ stems: URL) -> (low: Double, high: Double)? {
        guard let cache = try? StemsCache(url: stems), cache.frames > 0 else { return nil }
        let vocals = Stem.vocals.rawValue * 2
        // A quarter of the model's rate still holds every sung fundamental, and makes the search four times shorter.
        let step = 4
        let rate = StemsCache.rate / Double(step)
        let count = cache.frames / step
        guard count > 4096 else { return nil }
        var mono = [Float](repeating: 0, count: count)
        let chunk = 65536
        var buffer = [Float](repeating: 0, count: chunk * 2)
        var start = 0
        while start < cache.frames {
            let length = min(chunk, cache.frames - start)
            buffer.withUnsafeMutableBufferPointer { cache.copy([vocals, vocals + 1], from: start, count: length, into: $0.baseAddress!) }
            for j in stride(from: 0, to: length - step + 1, by: step) where (start + j) / step < count {
                var sum: Float = 0
                for k in 0 ..< step { sum += buffer[j + k] + buffer[length + j + k] }
                mono[(start + j) / step] = sum / Float(step * 2)
            }
            start += length
        }
        return notes(mono, rate: rate)
    }

    /// The MIDI notes of the voiced frames, between C2 and C6, and their 5th and 95th percentiles.
    static func notes(_ samples: [Float], rate: Double) -> (low: Double, high: Double)? {
        let window = 512, hop = 256
        let lowest = 65.4, highest = 1046.5
        let minLag = max(2, Int(rate / highest)), maxLag = min(window - 1, Int(rate / lowest) + 1)
        guard samples.count > window * 2 else { return nil }
        // Frames quieter than a tenth of the loud ones hold no voice: the vocals stem is near silence between lines.
        var levels: [Float] = []
        for start in stride(from: 0, to: samples.count - window * 2, by: hop) {
            var rms: Float = 0
            samples.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress! + start, 1, &rms, vDSP_Length(window)) }
            levels.append(rms)
        }
        let loud = levels.sorted()[Int(Double(levels.count - 1) * 0.9)]
        guard loud > 1e-4 else { return nil }
        var midi: [Double] = []
        var correlation = [Float](repeating: 0, count: maxLag + 1)
        var difference = [Double](repeating: 0, count: maxLag + 1)
        samples.withUnsafeBufferPointer { s in
            for (f, start) in stride(from: 0, to: samples.count - window * 2, by: hop).enumerated() where levels[f] > loud * 0.1 {
                let x = s.baseAddress! + start
                vDSP_conv(x, 1, x, 1, &correlation, 1, vDSP_Length(maxLag + 1), vDSP_Length(window))
                var energy0: Float = 0
                vDSP_svesq(x, 1, &energy0, vDSP_Length(window))
                var energy = energy0
                difference[0] = 0
                var running = 0.0
                var found: Int?
                for lag in 1 ... maxLag {
                    energy += x[lag + window - 1] * x[lag + window - 1] - x[lag - 1] * x[lag - 1]
                    let d = Double(energy0 + energy - 2 * correlation[lag])
                    running += d
                    difference[lag] = running > 0 ? d * Double(lag) / running : 1
                    if found == nil, lag >= minLag, difference[lag] < 0.15 { found = lag }
                }
                guard var lag = found else { continue }
                while lag + 1 <= maxLag, difference[lag + 1] < difference[lag] { lag += 1 }
                var exact = Double(lag)
                if lag > 1, lag < maxLag {
                    let a = difference[lag - 1], b = difference[lag], c = difference[lag + 1]
                    let curve = a - 2 * b + c
                    if curve > 0 { exact += max(-0.5, min(0.5, 0.5 * (a - c) / curve)) }
                }
                let frequency = rate / exact
                guard frequency >= lowest, frequency <= highest else { continue }
                midi.append(69 + 12 * log2(frequency / 440))
            }
        }
        guard midi.count >= 40 else { return nil }
        midi.sort()
        let low = midi[Int(Double(midi.count - 1) * 0.05)], high = midi[Int(Double(midi.count - 1) * 0.95)]
        return ((low * 10).rounded() / 10, (high * 10).rounded() / 10)
    }
}

/// Tells devices on the local network that this Mac's remote listens, as `_muskey._tcp` with the Mac's name, so the
/// iPhone app finds a paired Mac without the address in its pairing code. The TXT record carries the Mac's id, which
/// the app matches, since the name can change.
@MainActor final class WebBonjour {
    static let shared = WebBonjour()
    private var service: DNSServiceRef?
    private var advertised: (name: String, id: String)?

    func update(on: Bool) {
        let name = WebRemote.computerName
        let id = WebRemote.macID
        if on, advertised?.name == name, advertised?.id == id, service != nil { return }
        stop()
        guard on else { return }
        var txt = Data()
        for entry in ["id=\(id)", "v=1"] {
            let bytes = Array(entry.utf8.prefix(255))
            txt.append(UInt8(bytes.count))
            txt.append(contentsOf: bytes)
        }
        var ref: DNSServiceRef?
        let error = txt.withUnsafeBytes { raw in
            DNSServiceRegister(&ref, 0, 0, name, "_muskey._tcp", nil, nil, WebLinks.port.bigEndian, UInt16(raw.count), raw.baseAddress, { _, _, error, name, _, _, _ in
                if error != kDNSServiceErr_NoError { log.error("bonjour: registration failed with \(error)") }
                else if let name { log.info("bonjour: advertised as \(String(cString: name), privacy: .public)") }
            }, nil)
        }
        guard error == kDNSServiceErr_NoError, let ref else {
            log.error("bonjour: no registration (\(error))")
            return
        }
        DNSServiceSetDispatchQueue(ref, .main)
        service = ref
        advertised = (name, id)
    }

    private func stop() {
        if let service { DNSServiceRefDeallocate(service) }
        service = nil
        advertised = nil
    }
}

extension WebRemote {
    /// The Mac's name as Settings > General > Sharing shows it.
    nonisolated static var computerName: String { SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac" }

    /// A random id that names this Mac to the iPhone app, made once, which a new pairing key keeps.
    nonisolated static var macID: String {
        if let id = UserDefaults.standard.string(forKey: "remoteMacID") { return id }
        let id = String(randomHex().prefix(16))
        UserDefaults.standard.set(id, forKey: "remoteMacID")
        return id
    }

    /// What the pairing link carries for the iPhone app, after the key: the Mac's id and name, its addresses on the
    /// local network, and the Tailscale name that serves HTTPS. The page that the link opens in a browser ignores them.
    nonisolated static var pairingQuery: String {
        var items = [URLQueryItem(name: "id", value: macID), URLQueryItem(name: "name", value: computerName)]
        let secure = WebAddresses.secureHost
        // Tailscale's addresses serve only HTTPS for the name while the certificate is used, so they go as that name.
        let addresses = WebAddresses.current().filter { !$0.interface.hasPrefix("lo") && !$0.address.contains(":") && !($0.tailscale && secure != nil) }
        if !addresses.isEmpty { items.append(URLQueryItem(name: "addr", value: addresses.map(\.address).joined(separator: ","))) }
        if let secure, WebAddresses.current().contains(where: \.tailscale) {
            items.append(URLQueryItem(name: "ts", value: secure))
            items.append(URLQueryItem(name: "https", value: "1"))
        }
        var components = URLComponents()
        components.queryItems = items
        return components.percentEncodedQuery.map { "?" + $0 } ?? ""
    }

    /// The Mac as the iPhone app checks it: its id, name and version, and where it can be reached.
    struct Hello: Encodable {
        let id: String
        let name: String
        let version: String?
        let addresses: [String]
        let tailscale: String?
        let https: Bool
        let syncFolder: String?
        /// The library that the Synced folder holds, the same on every Mac that keeps it in step (`WebSync.library`).
        let syncLibrary: String?
        let compute: Compute
        /// What kind of Mac this is (`MacKind`), for the symbol that the iPhone shows for it.
        let kind: String
    }

    /// How fast the Mac separates a song and whether it separates one now, which the iPhone app weighs against its own
    /// speed and the network before it asks the Mac to separate a song.
    struct Compute: Encodable {
        /// Seconds of song separated in each second once the models run, learned from this Mac's last whole songs. Nil
        /// before the first.
        let stems: Double?
        /// How many separations that speed comes from.
        let runs: Int
        let busy: Bool
        /// The models are loaded, so a separation starts at once.
        let warm: Bool
        /// Seconds that loading the models took before a separation, when they weren't loaded. Nil before the first.
        let startup: Double?
        /// Seconds of audio heard in each second of work for the iPhone's notes, lyrics timing and lyrics written by
        /// Whisper, learned from the last jobs. Nil before the first.
        let notes: Double?
        let lyrics: Double?
        let writing: Double?
        /// The models are on the Mac: the separation, the notes and the lyrics timing.
        let stemsModel: Bool
        let notesModel: Bool
        let soundModel: Bool
        let lyricsModel: Bool
        /// Whisper and the separation model are on the Mac, so it writes the lyrics of a song that no source has.
        let whisper: Bool
        /// The Mac transcribes notes, fits lyrics or writes lyrics for an iPhone now.
        let working: Bool
        /// The Mac encodes the stems that it sends as AAC when they are asked for with `packed=aac` (`StemsPack`).
        let packedStems: Bool
        /// The Mac gives the level of each instrument in each window of a file of windows (`api/instruments`), and
        /// has the models for it.
        let instruments: Bool
    }

    nonisolated static func hello() -> Hello {
        let secure = WebAddresses.secureHost
        let addresses = WebAddresses.current().filter { !$0.interface.hasPrefix("lo") && !$0.address.contains(":") && !($0.tailscale && secure != nil) }
        let tailscale = WebAddresses.current().contains(where: \.tailscale) ? secure : nil
        let learned = StemsSpeed.learned
        return Hello(id: macID, name: computerName, version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                     addresses: addresses.map(\.address), tailscale: tailscale, https: tailscale != nil, syncFolder: WebSync.folder?.lastPathComponent,
                     syncLibrary: WebSync.library,
                     compute: Compute(stems: learned?.speed, runs: learned?.runs ?? 0, busy: StemsSpeed.busy, warm: StemsSpeed.warm,
                                      startup: StemsSpeed.coldStartup, notes: WorkSpeed.learned(.notes), lyrics: WorkSpeed.learned(.lyrics),
                                      writing: WorkSpeed.learned(.write), stemsModel: StemModel.installed, notesModel: Dettato.installed, soundModel: SongListener.installed,
                                      lyricsModel: AlignerModel.installed, whisper: PhoneWork.write.installed, working: WorkSpeed.working,
                                      packedStems: true, instruments: PhoneWork.instruments(window: 0).installed),
                     kind: MacKind.current.rawValue)
    }
}
