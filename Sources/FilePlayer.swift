import AppKit
import AVFoundation
import CoreTransferable
import CryptoKit
import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "FilePlayer")

/// A file or a link dropped on the HUD: a file from Finder, a link from a browser, or a link dragged as text.
struct DroppedSong: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (url: URL) in DroppedSong(url: url) })
        ProxyRepresentation(importing: { (text: String) in
            guard let url = FilePlayer.url(from: text) else { throw CocoaError(.fileReadUnknown) }
            return DroppedSong(url: url)
        })
    }
}

/// For the small requests around a download, so that a stalled one never holds the song for long.
let quickSession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 10
    configuration.timeoutIntervalForResource = 20
    return URLSession(configuration: configuration)
}()

/// The step that runs while Muskey opens a song.
enum OpenStep: Equatable {
    /// yt-dlp reads a page until it names the song, or Muskey Player reads a file on a network volume.
    case reading
    case downloading
    /// The audio is written into a file that plays: by yt-dlp with ffmpeg, then by Muskey.
    case converting
    /// The copy of yt-dlp that Muskey installed updates itself after a download failed.
    case updating
}

/// What the HUD shows while Muskey opens a song, and the activity pill while the HUD is closed: the step that runs,
/// or a failure with what recovers from it.
enum OpenActivity: Equatable {
    /// A link or a file on a network volume opens, with the title and the artist as the record shows them later,
    /// once yt-dlp names the song. Before that, the name is the site, or the name of the file.
    case opening(step: OpenStep, name: String, artist: String? = nil, progress: Double?)
    /// yt-dlp downloads into Muskey's folder, after Install yt-dlp.
    case installing(progress: Double?)
    /// The download failed, and Retry tries it again.
    case failed(name: String)
    /// The link needs yt-dlp, which isn't on the Mac.
    case needsDownloader(name: String)
    /// yt-dlp couldn't be downloaded, and Retry tries it again.
    case installFailed
    /// AVFoundation can't play the file.
    case unplayable(name: String)
    /// A song is saved with its changes: rendered, or recorded as it plays from another player, with the time left.
    case saving(name: String, progress: Double?)
    /// The accurate separation of a song in Muskey Player, which takes many minutes, and the instruments that it found.
    /// Retry starts a separation that failed again.
    case separating(name: String, progress: Double?, left: TimeInterval?)
    case separated(name: String, instruments: Int)
    case separationFailed(name: String)
    /// The separation's process ended before the song was done, and Resume goes on from where it was.
    case separationPaused(name: String, progress: Double)
    case recording(name: String, left: String, progress: Double? = nil)
    /// The song was saved, and Show in Finder shows the file.
    case saved(name: String)
    /// Saving failed, and Retry saves it again.
    case saveFailed(name: String)
    /// A recording from the microphone that a crash cut short was written as a song file, and Play plays it.
    case recovered(name: String)
    /// A recording from the microphone couldn't be written as a song file, and Retry tries again.
    case recordingFailed(name: String)
    /// Add Album downloads the songs of an album, with the songs done out of all of them (`3 of 12`) and the songs
    /// that finished, which the Stop menu offers to keep. Not `stoppable` while a Keep or a Delete ends it.
    case addingAlbum(name: String, detail: String?, progress: Double?, stoppable: Bool = true, finished: Int = 0)
    /// The album was added, and Show in Library opens the vinyl cabinet on it. Without a synced folder it went into
    /// Downloads, and Show in Finder shows its folder there. `inLibrary` counts the songs that were left out because
    /// the library has them.
    case albumAdded(name: String, inDownloads: Bool, inLibrary: Int = 0)
    /// A sync of an album made from a playlist downloads the songs added to the playlist: how many, and the songs done
    /// out of them (`1 of 2`), with the Stop menu of Add Album once `finished` songs are done. With no songs yet, Sync
    /// Now reads the playlist.
    case syncingPlaylist(name: String, songs: Int, detail: String?, progress: Double?, finished: Int = 0)
    /// Sync Now of an album made from a playlist ended, with the songs that it added. Show in Library opens the vinyl
    /// cabinet on the album.
    case playlistSynced(name: String, songs: Int)
    /// Some songs of the album couldn't be downloaded, and Retry adds the ones that are missing.
    case albumFailed(name: String)
    /// The link hotkey downloads a song into the library, named `song` until the page names it, with the number of
    /// links that wait for it.
    case addingSong(name: String, progress: Double?, queued: Int = 0)
    /// The song is in the library, and Show in Library opens the vinyl cabinet on it.
    case songAdded(name: String)
    /// The library has the song already, as the same file or the same recording, so nothing was written, and Show in
    /// Library opens the vinyl cabinet on the library's copy.
    case songInLibrary(name: String)
    /// The song downloaded and waits in the library's Downloads tab for Keep, and Show in Downloads opens it there.
    case songWaiting(name: String)
    /// The album downloaded and waits in Downloads for Keep.
    case albumWaiting(name: String)
    /// The song couldn't be downloaded, and Retry tries again. A link to a list that isn't an album offers nothing.
    case songFailed(name: String, retry: Bool)
    /// The link hotkey found no link on the clipboard, and Retry reads it again.
    case noLink
    /// The Mac has neither a synced folder nor a music folder in Settings > Library, and Open Settings shows them.
    case noLibrary
    /// Keep wrote the songs of an album that had finished, and Show in Library opens the vinyl cabinet on them.
    case albumKept(name: String, songs: Int, inDownloads: Bool)
    /// Take Out of Playlist asks Noiseblend for the album of each song: `Taking 3 songs out of “Backing tracks”`.
    case songsMoving(String)
    /// Songs were taken out of a playlist or added to one, and Show in Library opens the vinyl cabinet on the first
    /// one (with `show`).
    case songsMoved(String, show: Bool)
    case songsFailed(String)
}

/// Plays the songs that Muskey opens: files, links to audio and video files, and pages that yt-dlp downloads from.
/// Muskey Player (Contents/Helpers) plays them as an app of its own, so that Now Playing, the play key and Muskey's
/// taps treat it like any music app. Files dropped together play one after the other, and previous and next step
/// through them. Main thread only.
final class FilePlayer {
    static let bundleID = "com.lowtechguys.Muskey.Player"

    var onActivity: (OpenActivity?) -> Void = { _ in }
    /// The song plays.
    var onPlaying: () -> Void = {}
    /// Muskey Player started a song: the file or the link that was opened, and the download of a link.
    var onStarted: (URL, Song?) -> Void = { _, _ in }
    /// Pauses the song of another app before Muskey Player starts one, and calls its argument once that is done.
    var pauseOthers: (@escaping () -> Void) -> Void = { $0() }
    /// Muskey Player starts or stops having a song, for Stop Playing in the menu.
    var onChange: () -> Void = {}
    /// Muskey Player moved its song to a place, in seconds, for any move. Now Playing reports some of them seconds later.
    var onMove: (Double) -> Void = { _ in }
    /// The song fades out over these seconds, for the next one, which then fades in as slowly.
    var onFade: (Double) -> Void = { _ in }
    /// Where Muskey Player's song was at a Unix time, and the rate it moves at, with every report it makes.
    var onClock: (_ elapsed: Double, _ at: Double, _ rate: Double) -> Void = { _, _, _ in }
    /// Another file, or the same one again, took the place of the song that played: it starts over, without the region
    /// loop, which Muskey Player drops when it opens a file.
    var onReplace: () -> Void = {}

    /// Muskey Player has a song, playing or paused. Without one, the songs that it plays next start at their tempo.
    private(set) var hasSong = false {
        didSet {
            if !hasSong {
                speed = 1
                current = nil
                stems = nil
                openedPath = nil
            }
            if hasSong != oldValue { onChange() }
        }
    }

    /// The song that Muskey Player plays, once it said that it plays it, for saving it with its changes.
    private(set) var current: Song? {
        didSet { if current?.path != oldValue?.path { onCurrent() } }
    }
    /// Another file plays, also when one song takes the place of another without a moment with no song.
    var onCurrent: () -> Void = {}
    /// The song sent to Muskey Player, until it plays it.
    private var starting: Song?
    /// The song of the queue that Muskey Player plays, while `currentID` may already name one that still opens.
    private var playingID: UUID?

    /// The rate that Muskey Player plays its songs at, from 0.5 to 1.5, faster or slower with the pitch.
    private(set) var speed = 1.0

    func setSpeed(_ rate: Double) {
        speed = rate
        send(String(format: "speed %.3f", rate))
    }

    /// The cents that Muskey Player shifts its songs by itself, while Muskey can't record the system's audio and its
    /// pitch change can't hear the player. 0 everywhere else.
    private(set) var pitchCents = 0

    func setPitch(_ cents: Int) {
        guard cents != pitchCents else { return }
        pitchCents = cents
        log.info("Muskey Player shifts its songs by \(cents) cents itself")
        send("pitch \(cents)")
    }

    /// The stems that Muskey Player plays in place of its song itself, on the same Mac.
    private(set) var stems: StemsRequest?
    /// Muskey Player can't read a file of stems, at this path.
    var onStemsFailed: (String) -> Void = { _ in }

    func setStems(_ request: StemsRequest?) {
        guard request != stems else { return }
        if request?.gains != stems?.gains {
            log.info("Muskey Player plays \(request.map { "the stems itself, at \($0.gains.map { String(format: "%.2f", $0) }.joined(separator: " "))" } ?? "the song without its stems", privacy: .public)")
        }
        stems = request
        sendStems()
    }

    private func sendStems() {
        guard let stems, let data = try? JSONEncoder().encode(stems), let json = String(data: data, encoding: .utf8) else { return send("stems off") }
        send("stems \(json)")
    }

    /// The next songs keep the stems that play, from Lock Instruments.
    var keepsStems: () -> Bool = { false }

    /// While Muskey can't record the system's audio, a song opens ready for the stems that Muskey Player may play itself.
    /// Sent before each song, since the permission can come at any time.
    private func sendPrepare() { send("prepare \(AudioCapturePermission.granted ? "off" : keepsStems() ? "stems" : "places")") }

    /// While a phone listens in place of the Mac and Muskey can't record the player, Muskey Player falls silent and sends the
    /// phone the sound of its songs itself, through this pipe.
    private(set) var phone: PhonePipe?

    func setPhone(_ on: Bool) {
        guard on != (phone != nil) else { return }
        phone = on ? PhonePipe { WebStream.shared.feed($0) } : nil
        log.info("Muskey Player \(self.phone == nil ? "plays on the Mac" : "sends its sound to the phone", privacy: .public)")
        sendPhone()
    }

    private func sendPhone() { send(phone.map { String(format: "phone %.0f ", WebStream.shared.rate) + $0.path } ?? "phone off") }

    /// The path that Muskey Player knows its song by, also after the file moved.
    private(set) var openedPath: String?

    private var process: Process?
    private var input: Pipe?
    private var buffer = Data()
    /// Muskey Player's process, while it runs.
    var pid: pid_t? { process.flatMap { $0.isRunning ? $0.processIdentifier : nil } }
    /// The queue: the songs opened or added together, in the order they play.
    private(set) var queue: [QueueItem] = [] {
        didSet {
            onQueue()
            sendNext()
        }
    }
    /// The song of the queue that plays, or nil after it was removed while it played. `resume` is then the place of
    /// the song that plays next.
    private(set) var currentID: UUID? {
        didSet {
            if currentID != oldValue { onQueue() }
            sendNext()
        }
    }
    /// The song of the queue given to Muskey Player with `next`, which it plays right after the one that plays, with no
    /// gap, as the songs of an album that run into each other need.
    private var nextSent: (id: UUID, song: Song)?
    /// Every song given with `next` since the last one opened, by its path: Muskey Player can go on into one just
    /// before it hears that another one replaced it.
    private var sentNext: [String: (id: UUID, song: Song)] = [:]
    private var resume = 0
    /// The queue changed: songs added, removed or moved, details read, or another song started.
    var onQueue: () -> Void = {}
    private var index: Int { currentID.flatMap { id in queue.firstIndex { $0.id == id } } ?? resume }
    /// The queue has a song for Next to play, as `skip(_:)` picks it. Next on the last song does nothing.
    var hasNext: Bool { queue.indices.contains(currentID == nil ? resume : index + 1) }
    /// The queue has a song for Previous to play. On the first song, Previous starts it over.
    var hasPrevious: Bool { queue.indices.contains(index - 1) }
    /// The link or file being opened, for Retry.
    private var opening: URL?
    private var download: LinkDownload?
    private var install: DownloaderInstall?
    private let cache = LinkCache()

    private static var playerURL: URL {
        // `--player-app PATH` plays the songs in another build of it, such as a silent one.
        if let path = TestFlags.value("--player-app") { return URL(fileURLWithPath: path) }
        return Bundle.main.bundleURL.appending(path: "Contents/Helpers/Muskey Player.app/Contents/MacOS/Muskey Player")
    }

    private static func playable(_ urls: [URL]) -> [URL] {
        urls.filter { $0.isFileURL || ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    /// Files and links of the web, the first one played now and the rest after it. They replace the queue. `folders`
    /// names the folder that a song was opened from, which Recents keeps in place of the song. With `start`, the song
    /// at that place plays first, and the songs before it stay in the queue for Previous.
    func open(_ urls: [URL], folders: [URL: URL] = [:], start: Int = 0) {
        let urls = Self.playable(urls)
        guard !urls.isEmpty else { return }
        // Only a link has a download to look up, which reads the index of links: a folder of files would read it once per file.
        queue = urls.map { QueueItem(url: $0, cached: $0.isFileURL ? nil : cache.song(for: $0), folder: folders[$0]) }
        play(queue[min(max(start, 0), queue.count - 1)].id)
        readDetails()
    }

    /// Adds songs to the end of the queue, or after the song that plays with `next`. A queue with nothing playing
    /// starts with them.
    func add(_ urls: [URL], next: Bool, folders: [URL: URL] = [:]) {
        let items = Self.playable(urls).map { QueueItem(url: $0, cached: cache.song(for: $0), folder: folders[$0]) }
        guard !items.isEmpty else { return }
        log.info("adding \(items.count) song\(items.count == 1 ? "" : "s", privacy: .public) to the queue\(next ? " after the song that plays" : "", privacy: .public)")
        let at = next ? min(queue.count, (currentID == nil ? resume : index + 1)) : queue.count
        queue.insert(contentsOf: items, at: at)
        if !hasSong, download == nil { play(items[0].id) }
        readDetails()
    }

    /// Plays a song of the queue.
    func play(_ id: UUID) {
        guard let item = queue.first(where: { $0.id == id }) else { return }
        currentID = id
        start(item.url)
    }

    /// Takes songs out of the queue. The song that plays goes on to its end, and then the song after it plays.
    func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let place = index
        let before = queue.prefix(place).filter { ids.contains($0.id) }.count
        if let currentID, ids.contains(currentID) {
            resume = place - before
            self.currentID = nil
            // A removed song that still downloads would start playing when it is here.
            if download != nil {
                download?.cancel()
                download = nil
                show(nil)
            }
        } else if currentID == nil {
            resume = max(0, resume - before)
        }
        queue.removeAll { ids.contains($0.id) }
    }

    /// Moves songs to `offset` in the queue, keeping their order, as a drag in the list does.
    func move(_ ids: Set<UUID>, to offset: Int) {
        let moving = queue.filter { ids.contains($0.id) }
        guard !moving.isEmpty else { return }
        let target = offset - queue.prefix(offset).filter { ids.contains($0.id) }.count
        var rest = queue.filter { !ids.contains($0.id) }
        rest.insert(contentsOf: moving, at: max(0, min(rest.count, target)))
        queue = rest
    }

    /// Puts the songs of the queue in a new order, such as a shuffle or the album's order again. `ids` holds every song
    /// of the queue once. The song that plays goes on without a break, and the song after it in the new order plays
    /// next, with no gap when the songs run into each other: `sendNext` gives Muskey Player that song in place of the
    /// one it had.
    func reorder(_ ids: [UUID]) {
        guard ids.count == queue.count, ids != queue.map(\.id) else { return }
        let byID = Dictionary(queue.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let items = ids.compactMap { byID[$0] }
        guard items.count == queue.count, Set(ids).count == ids.count else { return }
        log.info("the queue of \(items.count, privacy: .public) songs plays in a new order")
        queue = items
    }

    /// Puts other songs after the one that plays, in place of the ones that waited there. The songs before it stay for
    /// Previous. `keep` picks the songs of the rest that stay, right after the one that plays.
    func follow(with urls: [URL], keep: (QueueItem) -> Bool = { _ in false }) {
        let items = Self.playable(urls).map { QueueItem(url: $0, cached: $0.isFileURL ? nil : cache.song(for: $0)) }
        let place = currentID == nil ? min(resume, queue.count) : index + 1
        log.info("\(items.count, privacy: .public) other songs follow the one that plays")
        queue = queue.prefix(place) + queue.dropFirst(place).filter(keep) + items
        readDetails()
    }

    /// Moves a song right after the one that plays.
    func playNext(_ id: UUID) {
        guard let item = queue.first(where: { $0.id == id }), id != currentID else { return }
        var rest = queue.filter { $0.id != id }
        let place = currentID.flatMap { current in rest.firstIndex { $0.id == current } }.map { $0 + 1 } ?? min(resume, rest.count)
        rest.insert(item, at: place)
        if currentID == nil { resume = place }
        queue = rest
    }

    /// Previous or next, for the songs in the queue. Previous on the first song starts it over.
    func skip(_ direction: Int) {
        let target = currentID == nil && direction > 0 ? resume : index + (direction > 0 ? 1 : -1)
        if queue.indices.contains(target) {
            play(queue[target].id)
        } else if direction < 0 {
            send("seek 0")
        }
    }

    /// Reads the title, artist, album, length and cover of each song in the queue that doesn't have them yet.
    private func readDetails() {
        // A link has its details once it is downloaded, and is read then.
        // One reader goes down the queue and changes it once for every 16 songs. A task for each song, each changing
        // the queue, made the HUD compare and draw a folder of 2000 songs 2000 times.
        guard detailsTask == nil else { return }
        // The queue and the HUD that shows it change on the main thread only.
        detailsTask = Task { @MainActor [weak self] in
            while let self {
                let batch = queue.filter { !$0.read && $0.file != nil }.prefix(16)
                guard !batch.isEmpty else { break }
                var read: [(UUID, QueueItem.Details?)] = []
                for item in batch {
                    guard let file = item.file else { continue }
                    read.append((item.id, await QueueItem.details(file, name: SongName.link(item.url))))
                }
                var updated = queue
                for (id, details) in read {
                    if let at = updated.firstIndex(where: { $0.id == id }) { updated[at].apply(details) }
                }
                queue = updated
            }
            self?.detailsTask = nil
        }
    }

    private var detailsTask: Task<Void, Never>?

    /// Sets the key and the tempo of a song in the queue, once they are known.
    func setAnalysis(_ id: UUID, key: DetectedKey?, bpm: Double?) {
        guard let at = queue.firstIndex(where: { $0.id == id }) else { return }
        // One change of the queue, since each change looks for the next song to analyse.
        var item = queue[at]
        item.key = key ?? item.key
        item.bpm = bpm ?? item.bpm
        item.analysed = true
        queue[at] = item
    }

    /// Moves the song to `seconds` from its start.
    func seek(_ seconds: Double) { send(String(format: "seek %.3f", seconds)) }
    /// Plays or pauses the song in Muskey Player directly, without the round trip through macOS's media commands,
    /// which reaches the player up to a second later.
    func toggle() { send("toggle") }
    func pause() { send("pause") }
    /// How long a pause takes to fade out, and the play after it to fade in.
    static let pauseFade = 0.25
    /// Settings > Library > Fade on pause, which Muskey Player needs for the play key and Control Center too.
    func sendPauseFade() { send(String(format: "pausefade %.3f", Preferences.shared.pauseFade ? Self.pauseFade : 0)) }

    /// Repeats the song from `region.start` to `region.end` seconds, or plays on with nil. Muskey Player moves the song
    /// back at the exact end of the region, without waiting for Muskey.
    func loop(_ region: (start: Double, end: Double)?) {
        send(region.map { String(format: "loop %.3f %.3f", $0.start, $0.end) } ?? "loop off")
    }

    /// Stop Playing: Muskey Player quits, with the songs opened together.
    func close() {
        log.info("stop playing")
        download?.cancel()
        download = nil
        install?.cancel()
        install = nil
        handing += 1
        reading = false
        queue = []
        currentID = nil
        resume = 0
        opening = nil
        show(nil)
        stop()
    }

    private func send(_ line: String) {
        try? input?.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    /// Gives Muskey Player the song that comes after the one that plays: a file, or a link that was downloaded before.
    /// Nothing is given while another song opens or downloads, since the song that plays isn't the queue's then.
    private func sendNext() {
        var following: (id: UUID, song: Song)?
        if hasSong, !reading, download == nil, playingID == currentID {
            let target = currentID == nil ? resume : index + 1
            if queue.indices.contains(target) {
                let item = queue[target]
                if item.url.isFileURL {
                    following = (item.id, Song(path: item.url.path))
                } else if var song = cache.song(for: item.url) {
                    song.name = SongName.link(item.url)
                    following = (item.id, song)
                }
            }
        }
        if let path = following?.song.path {
            following?.song.level = level(of: path) { [weak self] in
                // Given again with its level, which Muskey Player reads in place of the one it had.
                guard let self, nextSent?.song.path == path else { return }
                nextSent = nil
                sendNext()
            }
        }
        guard following?.id != nextSent?.id || following?.song.path != nextSent?.song.path || following?.song.level != nextSent?.song.level else { return }
        nextSent = following
        if let following { sentNext[following.song.path] = following }
        guard process?.isRunning == true else { return }
        if let following, let data = try? JSONEncoder().encode(following.song), let json = String(data: data, encoding: .utf8) {
            sendPrepare()
            send("next \(json)")
        } else {
            send("next off")
        }
    }

    /// A song file moved, and its tags arrive later or not at all: the queue and the song that plays follow it by its
    /// path only, and Now Playing keeps the song's name.
    func moved(from: URL, to: URL) {
        let old = realPath(from.path)
        var items = queue
        for i in items.indices where items[i].url.isFileURL && (realPath(items[i].url.path) == old || items[i].url.path == from.path) {
            items[i].url = to
        }
        if items != queue { queue = items }
        guard var playing = current, realPath(playing.path) == old || playing.path == from.path else { return }
        playing.path = to.path
        current = playing
    }

    /// The tags of a song file were edited, and the file may have moved: the queue and the song that plays follow it,
    /// and Muskey Player names the song that plays by its new title, artist and album in Now Playing.
    func retagged(from: URL, to: URL, song: [String?]) {
        let old = realPath(from.path)
        var items = queue
        for i in items.indices where items[i].file.map({ realPath($0.path) == old || $0.path == from.path }) == true {
            if items[i].url.isFileURL {
                items[i].url = to
                if let title = song[0] { items[i].title = title }
                items[i].artist = song[1]
                items[i].album = song[2]
            }
            // The details are read again from the file, with its new cover.
            items[i].read = false
        }
        if items != queue { queue = items }
        guard var playing = current, realPath(playing.path) == old || playing.path == from.path else { return }
        playing.path = to.path
        playing.title = song[0]
        playing.artist = song[1]
        playing.album = song[2]
        playing.name = nil
        current = playing
        let request = Song(path: to.path, title: song[0], artist: song[1], album: song[2], artwork: nil, name: nil)
        guard let data = try? JSONEncoder().encode(request), let json = String(data: data, encoding: .utf8) else { return }
        send("tags " + json)
    }

    /// A link or a path that was pasted or typed, with or without `https://`.
    /// A folder that was opened holds no song that Muskey Player plays.
    func noSongs(in folder: URL) {
        log.notice("no songs in the folder \(folder.lastPathComponent, privacy: .public)")
        show(.unplayable(name: folder.lastPathComponent))
    }

    /// The most songs that a folder opens, so a drop of a whole music library doesn't read for minutes.
    static let folderLimit = 2000

    /// The audio and video files in a folder and its subfolders, in the order that Finder lists them. Reads the disk,
    /// so it runs off the main thread.
    static func songs(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentTypeKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        var songs: [URL] = []
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let type = values.contentType, type.conforms(to: .audio) || type.conforms(to: .movie)
            else { continue }
            songs.append(url)
            if songs.count >= folderLimit { break }
        }
        return songs.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    static func isFolder(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        var folder: ObjCBool = false
        // A package, like a Logic project, opens as a file.
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) && folder.boolValue
            && !NSWorkspace.shared.isFilePackage(atPath: url.path)
    }

    static func url(from text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\n") else { return nil }
        if text.hasPrefix("/") || text.hasPrefix("~") {
            let path = (text as NSString).expandingTildeInPath
            return FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased() {
            if scheme == "file" { return url }
            return ["http", "https"].contains(scheme) && url.host?.contains(".") == true ? url : nil
        }
        guard !text.contains(" "), let url = URL(string: "https://" + text), url.host?.contains(".") == true else { return nil }
        return url
    }

    func retry() {
        if install != nil { return }
        if case .installFailed? = lastActivity { return installDownloader() }
        if let opening { start(opening) }
    }

    /// Install yt-dlp, from the pill of a link that needs it. The link opens once it is installed.
    func installDownloader() {
        guard install == nil else { return }
        show(.installing(progress: nil))
        let install = DownloaderInstall()
        self.install = install
        install.onProgress = { [weak self, weak install] progress in
            guard let self, self.install === install else { return }
            show(.installing(progress: progress))
        }
        install.start { [weak self, weak install] ok in
            guard let self, self.install === install else { return }
            self.install = nil
            guard ok else { return show(.installFailed) }
            show(nil)
            if let opening, !opening.isFileURL { start(opening) }
        }
    }

    /// Cancel, or the ✕ of a failure: whatever step runs stops, and the song that plays goes on.
    func dismiss() {
        if lastActivity != nil { log.info("opening cancelled") }
        // The queue marks the song that plays again, not the one whose opening was cancelled.
        if download != nil || reading, let playingID, queue.contains(where: { $0.id == playingID }) { currentID = playingID }
        download?.cancel()
        download = nil
        install?.cancel()
        install = nil
        // A song that waits for the other players to pause is never sent, and one that Muskey Player reads is dropped.
        handing += 1
        if reading {
            reading = false
            send("cancel")
        }
        show(nil)
    }

    /// Muskey quits: the player quits with it, once its stdin closes.
    func stop() {
        download?.cancel()
        try? input?.fileHandleForWriting.close()
        input = nil
        process = nil
        hasSong = false
    }

    private var lastActivity: OpenActivity?

    private func show(_ activity: OpenActivity?) {
        lastActivity = activity
        onActivity(activity)
    }

    private func start(_ url: URL) {
        download?.cancel()
        download = nil
        opening = url
        if url.isFileURL {
            // Muskey Player reads the start of a file before it plays it, which takes a while over a network. A file
            // on the Mac plays before a step could be read.
            if Volumes.remote(url.path) {
                show(.opening(step: .reading, name: url.deletingPathExtension().lastPathComponent, progress: nil))
            }
            return play(Song(path: url.path))
        }
        if var song = cache.song(for: url) {
            log.info("opening a link that was downloaded before")
            song.name = SongName.link(url)
            return play(song)
        }
        let direct = LinkDownload.directExtensions.contains(url.pathExtension.lowercased())
        let site = url.host().map { $0.replacingOccurrences(of: "www.", with: "") } ?? url.absoluteString
        // A link to a file is named by the file, as its song is unless the file carries a title.
        let name = direct ? SongName.link(url) ?? site : site
        guard direct || Downloader.find() != nil else {
            log.notice("a link needs yt-dlp, which isn't installed")
            return show(.needsDownloader(name: name))
        }
        show(.opening(step: direct ? .downloading : .reading, name: name, progress: nil))
        let download = LinkDownload(url: url, folder: cache.folder, direct: direct)
        self.download = download
        // A failure keeps the title that the download found.
        var known = name
        var artist: String?
        download.onProgress = { [weak self, weak download] step, named, progress in
            guard let self, self.download === download else { return }
            if let title = named?.title {
                known = title
                artist = named?.artist
            }
            show(.opening(step: step, name: known, artist: artist, progress: progress))
        }
        download.start { [weak self, weak download] song in
            guard let self, self.download === download else { return }
            self.download = nil
            guard var song else { return show(.failed(name: known)) }
            song.name = SongName.link(url)
            cache.keep(song, for: url)
            if let at = queue.firstIndex(where: { $0.url == url }) { queue[at].apply(cached: song) }
            readDetails()
            play(song)
        }
    }

    /// A song for Muskey Player, with the title, artist, album and cover that a download knows. A file fills in the rest.
    struct Song: Codable {
        var path: String
        var title: String?
        var artist: String?
        var album: String?
        var artwork: String?
        /// The name of the file that a link points to, which names a song whose file carries no title. Without it, such
        /// a song is named by its file, which for a link is a file of Muskey's cache.
        var name: String?
        /// The release and upload dates of a link's page, for the year that the song is tagged with.
        var dates: PageDates?
        /// The volume that the song plays at for Loudness normalization, from 0 to 1. Nil plays it as it is.
        var level: Float?
        /// The seconds that the song before takes to fade out, and this one to fade in. Nil changes them at once.
        var fade: Double?
    }

    /// The file that Muskey Player plays, for a level found after it started.
    private var levelPath: String?

    /// The level of the song, when its loudness is known. A song whose loudness isn't known yet is measured, and
    /// `found` runs once it is.
    private func level(of path: String, found: @escaping @MainActor () -> Void) -> Float? {
        MainActor.assumeIsolated {
            let cache = LoudnessCache.shared
            if let level = cache.level(for: path) { return level }
            cache.find(path, done: found)
            return nil
        }
    }

    /// Counts the songs handed to Muskey Player and the cancels, so a song that was cancelled while the other players
    /// paused is never sent.
    private var handing = 0
    /// Muskey Player reads a song that it hasn't played yet.
    private var reading = false

    private func play(_ song: Song) {
        var song = song
        let path = song.path
        levelPath = path
        // An iPhone that listens to the stream fades the songs itself.
        song.fade = Preferences.shared.songFade && WebStream.shared.listeners == 0 ? 0.5 : nil
        song.level = level(of: path) { [weak self] in
            guard let self, levelPath == path, let level = LoudnessCache.shared.level(for: path) else { return }
            send(String(format: "level %.4f", level))
        }
        let shown = song.title ?? song.name ?? (song.path as NSString).lastPathComponent
        // A file on a network volume is left to Muskey Player to find, which reads it off the main thread.
        guard Volumes.remote(song.path) || FileManager.default.fileExists(atPath: song.path) else { return show(.unplayable(name: shown)) }
        guard let data = try? JSONEncoder().encode(song), let json = String(data: data, encoding: .utf8) else { return }
        handing += 1
        let current = handing
        pauseOthers { [weak self] in
            guard let self, handing == current else { return }
            guard launch(), let input else { return show(.unplayable(name: shown)) }
            log.info("opening \(song.title == nil ? "a file" : "a downloaded song", privacy: .public) in Muskey Player")
            starting = song
            reading = true
            sendPrepare()
            try? input.fileHandleForWriting.write(contentsOf: Data("open \(json)\n".utf8))
        }
    }

    /// Starts Muskey Player if it isn't running.
    private func launch() -> Bool {
        if process?.isRunning == true { return true }
        let process = Process()
        process.executableURL = Self.playerURL
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            // At its end, a pipe stays readable and would call the handler again at once, without end.
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async { self?.received(data) }
        }
        process.terminationHandler = { [weak self] ended in
            DispatchQueue.main.async {
                guard let self, self.process === ended else { return }
                log.notice("Muskey Player exited (\(ended.terminationStatus))")
                self.process = nil
                self.input = nil
                self.hasSong = false
                // A song that it was reading never plays.
                if self.reading {
                    self.reading = false
                    self.show(nil)
                }
            }
        }
        do {
            try process.run()
        } catch {
            log.error("starting Muskey Player failed: \(String(describing: error), privacy: .public)")
            return false
        }
        self.process = process
        self.input = input
        buffer.removeAll()
        nextSent = nil
        sentNext = [:]
        if pitchCents != 0 { send("pitch \(pitchCents)") }
        if phone != nil { sendPhone() }
        sendPauseFade()
        return true
    }

    /// Muskey Player plays `starting`, opened or after the song before it.
    private func started(replaced: Bool) {
        openedPath = starting?.path
        current = starting
        hasSong = true
        playingID = currentID
        onPlaying()
        // A song of a folder that was opened is kept in Recents as its folder.
        if let opening { onStarted(queue.first { $0.id == currentID }?.folder ?? opening, starting) }
        // A copy of the song at another path is the same song to Muskey, and keeps its loop unless it goes here.
        if replaced {
            onMove(0)
            onReplace()
        }
        sendNext()
    }

    private func received(_ data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex ..< end], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex ... end)
            event(line)
        }
    }

    private func event(_ line: String) {
        if line.hasPrefix("advanced "), let next = line.split(separator: " ", maxSplits: 2).dropFirst(2).first.flatMap({ sentNext[String($0)] }) {
            // The song given with `next` plays: it is the queue's song from now on, as if it was opened.
            log.info("Muskey Player went on to the next song with no gap")
            nextSent = nil
            sentNext = [:]
            starting = next.song
            levelPath = next.song.path
            opening = queue.first { $0.id == next.id }?.url ?? URL(fileURLWithPath: next.song.path)
            currentID = next.id
            started(replaced: true)
        } else if line.hasPrefix("ready") {
            reading = false
            log.info("Muskey Player plays the song (\(line.dropFirst(6), privacy: .public) seconds)")
            show(nil)
            // A dropped file and the same file opened by its path can name it through /private/tmp and /tmp.
            let resolved = { (path: String?) in path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } }
            let replaced = hasSong && current != nil
            if replaced, resolved(current?.path) == resolved(starting?.path) { log.info("Muskey Player plays the same file again from its start") }
            // Muskey Player dropped the song given with `next` when it opened this one.
            nextSent = nil
            sentNext = [:]
            started(replaced: replaced)
        } else if line.hasPrefix("failed") {
            reading = false
            nextSent = nil
            log.error("Muskey Player can't play the song: \(line.dropFirst(7), privacy: .public)")
            current = nil
            // A link whose download was no song, like the login page of a site saved as an MP3, is downloaded again
            // at the next try instead of failing from the cache every time.
            if let failed = starting?.path, failed.hasPrefix(cache.folder.path + "/") { cache.forget(file: failed) }
            show(.unplayable(name: opening.map { $0.isFileURL ? $0.lastPathComponent : SongName.link($0) ?? $0.host() ?? $0.absoluteString } ?? "Song"))
        } else if line == "ended", download != nil {
            // The song that was asked for is still downloading, and plays when it is here. Counting on from it would
            // skip it, and cancel its download.
            log.info("the song ended while the next one downloads")
        } else if line == "ended", currentID == nil ? resume < queue.count : index + 1 < queue.count {
            skip(1)
        } else if line.hasPrefix("moved "), let seconds = Double(line.dropFirst(6)) {
            onMove(seconds)
        } else if line.hasPrefix("fading "), let seconds = Double(line.dropFirst(7)) {
            onFade(seconds)
        } else if line.hasPrefix("stemsfailed ") {
            log.error("Muskey Player can't read the stems")
            stems = nil
            onStemsFailed(String(line.dropFirst(12)))
        } else if line.hasPrefix("at ") {
            let values = line.dropFirst(3).split(separator: " ").compactMap { Double($0) }
            if values.count == 3 { onClock(values[0], values[1], values[2]) }
        } else if line == "next" || line == "previous" {
            log.info("\(line, privacy: .public) song in Muskey Player")
            skip(line == "next" ? 1 : -1)
        }
    }
}

/// yt-dlp, from Homebrew, pipx or Muskey's folder, where Install yt-dlp puts the official build for macOS. A GUI app
/// has no shell PATH, so the places are listed.
enum Downloader {
    static let installed = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Muskey/yt-dlp")
    /// A stand-in for yt-dlp in the self-tests, which run without the network.
    nonisolated(unsafe) static var override: URL?

    static func find() -> URL? {
        if let override { return override }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        // `--no-yt-dlp` leaves only the copy in Muskey's folder, to test Install yt-dlp on a Mac that has Homebrew's.
        let places = TestFlags.has("--no-yt-dlp") ? [] : ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp", "\(home)/.local/bin/yt-dlp"]
        return (places + [installed.path])
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    /// ffmpeg lets yt-dlp take any audio and convert it. Without it, yt-dlp takes only the formats that AVFoundation
    /// plays.
    static var ffmpeg: String? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static let environment: [String: String] = {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        return environment
    }()
}

/// Downloads the official yt-dlp build for macOS from its GitHub releases into Muskey's folder, checks it against the
/// SHA-256 sums published with it, and runs it once to see that it works.
final class DownloaderInstall: NSObject, URLSessionDownloadDelegate {
    var onProgress: (Double?) -> Void = { _ in }
    private var done: ((Bool) -> Void)?
    private var session: URLSession?
    /// Cancel, read by the checks that run off the main thread, which then install nothing.
    private let stopped = StopFlag()
    private static let release = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/"

    func start(_ done: @escaping (Bool) -> Void) {
        self.done = done
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 600
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        self.session = session
        session.downloadTask(with: URL(string: Self.release + "yt-dlp_macos")!).resume()
    }

    func urlSession(_: URLSession, downloadTask _: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten written: Int64, totalBytesExpectedToWrite total: Int64) {
        onProgress(total > 0 ? Double(written) / Double(total) : nil)
    }

    /// Cancel on the install: nothing more is reported, the link doesn't open, and nothing of yt-dlp is left on the
    /// Mac. The part that downloaded goes with its session.
    func cancel() {
        guard done != nil else { return }
        stopped.set()
        done = nil
        session?.invalidateAndCancel()
        log.notice("installing yt-dlp was stopped")
    }

    func urlSession(_: URLSession, downloadTask _: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard !stopped.isSet else { return }
        // The checks that follow have no part to show.
        onProgress(nil)
        // The file at `location` goes away when this returns, so it is moved first.
        let staged = FileManager.default.temporaryDirectory.appending(path: "muskey-yt-dlp-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: staged)
        } catch {
            return finish(false, "moving yt-dlp failed: \(error)")
        }
        Task { [self] in
            let ok = await verify(staged)
            await MainActor.run { finish(ok, ok ? "yt-dlp installed" : "yt-dlp didn't pass its checks") }
        }
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(false, "downloading yt-dlp failed: \(error.localizedDescription)") }
    }

    private func verify(_ staged: URL) async -> Bool {
        defer { try? FileManager.default.removeItem(at: staged) }
        guard let sums = try? await quickSession.data(from: URL(string: Self.release + "SHA2-256SUMS")!).0,
              let line = String(decoding: sums, as: UTF8.self).split(separator: "\n").first(where: { $0.hasSuffix(" yt-dlp_macos") }),
              let data = try? Data(contentsOf: staged)
        else { return false }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard line.hasPrefix(digest) else { return false }
        let target = Downloader.installed
        guard !stopped.isSet else { return false }
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: target)
        guard (try? FileManager.default.copyItem(at: staged, to: target)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        let version = await LinkDownload.run(target, ["--version"], seconds: 60)
        // Cancel during the checks takes back the copy that was just put in place.
        if stopped.isSet {
            try? FileManager.default.removeItem(at: target)
            return false
        }
        return version?.isEmpty == false
    }

    private func finish(_ ok: Bool, _ line: String) {
        guard let done else { return }
        self.done = nil
        log.log(level: ok ? .notice : .error, "\(line, privacy: .public)")
        session?.invalidateAndCancel()
        done(ok)
    }
}

/// Downloads a link into Muskey's cache: a link to an audio or video file directly, and any other page with yt-dlp.
/// The audio is kept in an M4A file that AVFoundation plays with the right length, with the title, artist and cover
/// that the page gives.
final class LinkDownload: NSObject, URLSessionDownloadDelegate {
    static let directExtensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf", "mp4", "m4v", "mov"]

    /// The step, the song once the page names it, and the part done while it is known.
    var onProgress: (OpenStep, FilePlayer.Song?, Double?) -> Void = { _, _, _ in }
    private let url: URL
    private let folder: URL
    private let direct: Bool
    private var done: ((FilePlayer.Song?) -> Void)?
    private var process: Process?
    private var session: URLSession?
    /// The title and the artist of the page, once yt-dlp names them.
    private var title: FilePlayer.Song?
    private var cancelled = false
    /// The song is whole and was handed over, so its files are no part of a download any more.
    private var finished = false

    init(url: URL, folder: URL, direct: Bool) {
        self.url = url
        self.folder = folder
        self.direct = direct
    }

    func start(_ done: @escaping (FilePlayer.Song?) -> Void) {
        self.done = done
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        direct ? downloadFile() : downloadPage(updated: false)
    }

    /// Stops the download and deletes what it wrote: the part of the song, the page's details and its cover. yt-dlp
    /// leads its own group of processes, so ffmpeg, which converts for it, stops with it.
    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        if let process, process.isRunning {
            kill(-process.processIdentifier, SIGTERM)
            process.terminate()
        }
        session?.invalidateAndCancel()
        done = nil
        let deleted = discard()
        log.info("a link's download was stopped, \(deleted, privacy: .public) of its files deleted")
    }

    private func finish(_ song: FilePlayer.Song?) {
        guard let done else { return }
        self.done = nil
        finished = song != nil
        done(song)
    }

    /// The files of this link in the folder, which only a download that isn't whole leaves there: a song that was
    /// downloaded before plays from the cache and never downloads again. A song that was handed over keeps its files.
    @discardableResult
    private func discard() -> Int {
        guard !finished else { return 0 }
        let key = Self.key(url)
        let prefixes = ["page-\(key)", "link-\(key)"]
        var deleted = 0
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where prefixes.contains(where: name.hasPrefix) {
            if (try? FileManager.default.removeItem(at: folder.appending(path: name))) != nil { deleted += 1 }
        }
        return deleted
    }

    // MARK: A file

    private func downloadFile() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 900
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        self.session = session
        session.downloadTask(with: url).resume()
    }

    func urlSession(_: URLSession, downloadTask _: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten written: Int64, totalBytesExpectedToWrite total: Int64) {
        onProgress(.downloading, nil, total > 0 ? Double(written) / Double(total) : nil)
    }

    func urlSession(_: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        // A site that answers a song's link with a page (a login, an expired link) sends text, which is no song.
        let page = downloadTask.response?.mimeType?.hasPrefix("text/") ?? false
        guard status == 200, !page else { return finish(nil) }
        let target = folder.appending(path: "link-\(Self.key(url)).\(url.pathExtension.lowercased())")
        try? FileManager.default.removeItem(at: target)
        guard (try? FileManager.default.moveItem(at: location, to: target)) != nil else { return finish(nil) }
        // The file keeps the name of the link's file after its key, for a person who looks in the folder. The player
        // reads the file's own title, and a file without one is named by the link (`Song.name`), never by this file.
        let name = (SongName.link(url) ?? "").replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let named = folder.appending(path: "link-\(Self.key(url))-\(name.prefix(80)).\(url.pathExtension.lowercased())")
        try? FileManager.default.removeItem(at: named)
        let path = !name.isEmpty && (try? FileManager.default.moveItem(at: target, to: named)) != nil ? named.path : target.path
        finish(FilePlayer.Song(path: path))
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, !cancelled {
            log.error("downloading a link failed: \(error.localizedDescription, privacy: .public)")
            finish(nil)
        }
    }

    // MARK: A page, with yt-dlp

    /// Lines of yt-dlp's output that Muskey reads, from its `--print` and `--progress-template` options.
    private static let progressTag = "muskey-progress ", titleTag = "muskey-title ", fileTag = "muskey-file ", convertTag = "muskey-convert"

    /// The title and the artist from what yt-dlp prints about a page before it downloads it, cleaned as they are for
    /// the song that plays later.
    static func named(_ json: String) -> FilePlayer.Song? {
        guard let info = try? JSONDecoder().decode(PageInfo.self, from: Data(json.utf8)), let title = info.song.title, !title.isEmpty else { return nil }
        return FilePlayer.Song(path: "", title: SongName.title(title), artist: info.song.artist)
    }

    /// Asks the language model about the page's title while the song downloads, so that its answer is ready, or
    /// nearly, by the time the song is named.
    static func askModel(_ json: String) {
        guard let video = (try? JSONDecoder().decode(PageInfo.self, from: Data(json.utf8)))?.video else { return }
        Task.detached(priority: .utility) { _ = await TitleModel.names(for: video) }
    }

    /// yt-dlp downloads the audio alone, in a format that AVFoundation plays. With ffmpeg, it converts any audio to
    /// M4A. The link comes after `--`, so a link can't pass options, and no config file is read. Of a link that is only
    /// a list, like a playlist or a YouTube search for a Spotify song, only the first song downloads.
    private func downloadPage(updated: Bool) {
        guard let downloader = Downloader.find() else { return finish(nil) }
        // The artists of the library tell the artist of a video apart from its channel.
        Task.detached(priority: .utility) { await MacAlbums.rememberArtists() }
        let base = "page-\(Self.key(url))"
        var arguments = ["--ignore-config", "--no-playlist", "--playlist-items", "1", "--no-mtime", "--no-part", "--write-info-json", "--no-write-playlist-metafiles",
                         "-o", folder.appending(path: "\(base).download.%(ext)s").path,
                         "--progress", "--newline", "--progress-template",
                         "download:\(Self.progressTag)%(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s",
                         "--print", "before_dl:\(Self.titleTag)%(.{title,track,artist,uploader,channel})j", "--print", "post_process:\(Self.convertTag)",
                         "--print", "after_move:\(Self.fileTag)%(filepath)s"]
        if let ffmpeg = Downloader.ffmpeg {
            arguments += ["--ffmpeg-location", ffmpeg, "-f", "ba[ext=m4a]/ba/b", "-x", "--audio-format", "m4a"]
        } else {
            arguments += ["-f", "ba[ext=m4a]/ba[ext=mp3]/b[ext=mp4]"]
        }
        arguments += ["--", url.absoluteString]

        let process = Process()
        process.executableURL = downloader
        process.arguments = arguments
        process.environment = Downloader.environment
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        self.process = process

        var file: String?
        var errorText = ""
        var pending = Data()
        var lastLine = Date()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            // At its end, a pipe stays readable and would call the handler again at once, without end.
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, !data.isEmpty else { return }
                pending.append(data)
                while let end = pending.firstIndex(of: 0x0A) {
                    let line = String(decoding: pending[pending.startIndex ..< end], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex ... end)
                    lastLine = Date()
                    if line.hasPrefix(Self.titleTag) {
                        let json = String(line.dropFirst(Self.titleTag.count))
                        self.title = Self.named(json)
                        Self.askModel(json)
                        self.onProgress(.downloading, self.title, nil)
                    } else if line.hasPrefix(Self.convertTag) {
                        // The download is whole: ffmpeg takes the audio out of it, and then Muskey writes its M4A.
                        self.onProgress(.converting, self.title, nil)
                    } else if line.hasPrefix(Self.progressTag) {
                        let numbers = line.dropFirst(Self.progressTag.count).split(separator: " ").map { Double($0) }
                        let total = numbers.count == 3 ? numbers[1] ?? numbers[2] : nil
                        if let downloaded = numbers.first ?? nil, let total, total > 0 { self.onProgress(.downloading, self.title, min(1, downloaded / total)) }
                    } else if line.hasPrefix(Self.fileTag) {
                        file = String(line.dropFirst(Self.fileTag.count))
                    }
                }
            }
        }
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async { if errorText.count < 4000 { errorText += String(decoding: data, as: UTF8.self) } }
        }
        // The download is kept until yt-dlp ends, also after a stop, so that what yt-dlp wrote after the stop goes too.
        process.terminationHandler = { ended in
            DispatchQueue.main.async { [self] in
                output.fileHandleForReading.readabilityHandler = nil
                errors.fileHandleForReading.readabilityHandler = nil
                if cancelled {
                    self.process = nil
                    discard()
                    return
                }
                self.process = nil
                if ended.terminationStatus == 0, let file {
                    Task { await self.finishPage(file: file, base: base) }
                    return
                }
                let error = errorText.split(separator: "\n").last { $0.hasPrefix("ERROR") }.map(String.init) ?? "exit \(ended.terminationStatus)"
                log.error("yt-dlp failed: \(error, privacy: .public)")
                // Sites change faster than yt-dlp's releases, so the copy that Muskey installed updates itself once.
                if !updated, downloader == Downloader.installed {
                    onProgress(.updating, nil, nil)
                    Task {
                        _ = await Self.run(downloader, ["-U"], seconds: 120)
                        await MainActor.run {
                            // Cancel during the update leaves the link alone.
                            guard !self.cancelled else { return }
                            self.onProgress(.reading, nil, nil)
                            self.downloadPage(updated: true)
                        }
                    }
                    return
                }
                finish(nil)
            }
        }
        do {
            try process.run()
        } catch {
            log.error("starting yt-dlp failed: \(String(describing: error), privacy: .public)")
            self.process = nil
            return finish(nil)
        }
        // A download that writes nothing for two minutes is stuck, and none takes longer than 20 minutes.
        let started = Date()
        func watch() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, self.process === process, process.isRunning else { return }
                if Date().timeIntervalSince(lastLine) > 120 || Date().timeIntervalSince(started) > 1200 {
                    log.error("yt-dlp stopped answering, ending it")
                    process.terminate()
                    return
                }
                watch()
            }
        }
        watch()
    }

    /// Writes the audio into an M4A that AVFoundation reads with the right length (the DASH M4A from YouTube reads
    /// as twice as long), and reads the title, artist, album and cover that the page gives.
    private func finishPage(file: String, base: String) async {
        let source = URL(fileURLWithPath: file)
        let target = folder.appending(path: "\(base).m4a")
        let ok = await Self.remux(source, to: target)
        if ok { try? FileManager.default.removeItem(at: source) }
        let infoURL = folder.appending(path: "\(base).download.info.json")
        let infoData = try? Data(contentsOf: infoURL)
        let info = infoData.flatMap { try? JSONDecoder().decode(PageInfo.self, from: $0) }
        try? FileManager.default.removeItem(at: infoURL)
        var song = FilePlayer.Song(path: ok ? target.path : file)
        // Read apart from the names, so a date of an unexpected type never loses the title and the cover.
        song.dates = infoData.flatMap(PageDates.read)
        if let info {
            let named = await info.namedSong()
            song.title = named.title.map(SongName.title)
            song.artist = named.artist
            song.album = info.album
            if let thumbnail = info.thumbnail.flatMap(URL.init(string:)), thumbnail.scheme == "https",
               let (data, response) = try? await quickSession.data(from: thumbnail),
               (response as? HTTPURLResponse)?.statusCode == 200, data.count < 10_000_000, NSImage(data: data) != nil
            {
                let cover = folder.appending(path: "\(base).cover")
                if (try? data.write(to: cover)) != nil { song.artwork = cover.path }
            }
        }
        let found = song
        await MainActor.run {
            // A stop while the M4A was written deletes it too.
            if cancelled { discard() } else { finish(found) }
        }
    }

    /// The release and upload dates of a page, read with yt-dlp without downloading anything, for a song that was
    /// downloaded before Muskey kept them. Nil when they should be read again later: yt-dlp is missing, the network
    /// failed or the read took too long. Empty dates when the page has none, or when yt-dlp can't read the page at all.
    static func readDates(_ link: String) async -> PageDates? {
        guard let downloader = Downloader.find() else { return nil }
        let arguments = ["--ignore-config", "--no-warnings", "--skip-download", "--no-playlist", "--playlist-items", "1",
                         "--print", "%(.{release_year,release_date,upload_date})j", "--", link]
        let result = await LinkReader.run(downloader, arguments, seconds: 40)
        guard result.status == 0 else {
            log.info("the dates of a page couldn't be read: \(result.error, privacy: .public)")
            let error = result.error.lowercased()
            let network = ["unable to download", "urlopen error", "timed out", "nodename nor servname", "network", "connection"].contains { error.contains($0) }
            return result.status == LinkReader.timedOut || result.status == -1 || network ? nil : PageDates()
        }
        let line = String(decoding: result.output, as: UTF8.self).split(separator: "\n").last { $0.hasPrefix("{") }
        return line.flatMap { PageDates.read(Data($0.utf8)) } ?? PageDates()
    }

    /// Copies the audio into a new M4A without converting it, or converts the audio of a video into M4A.
    static func remux(_ source: URL, to target: URL) async -> Bool {
        try? FileManager.default.removeItem(at: target)
        let asset = AVURLAsset(url: source)
        let video = ((try? await asset.loadTracks(withMediaType: .video)) ?? []).isEmpty == false
        guard let export = AVAssetExportSession(asset: asset, presetName: video ? AVAssetExportPresetAppleM4A : AVAssetExportPresetPassthrough) else { return false }
        do {
            try await export.export(to: target, as: .m4a)
            return true
        } catch {
            return false
        }
    }

    /// What yt-dlp says about the page.
    struct PageInfo: Decodable {
        let title: String?
        let track: String?
        let artist: String?
        let album: String?
        let uploader: String?
        let channel: String?
        let thumbnail: String?

        /// The title and artist for Now Playing. Music sites name the track and the artist. A video names the
        /// artist in its title, as `Artist - Title (Official Video)`, or by its channel.
        var song: (title: String?, artist: String?) {
            if let track, !track.isEmpty, let artist, !artist.isEmpty { return (track, artist.components(separatedBy: ", ").first) }
            guard let title else { return (nil, nil) }
            let named = AlbumNames.song(title: title, channel: uploader ?? channel)
            return (named.title, named.artist)
        }

        /// The video for the language model, nil when the site names the track and the artist.
        var video: TitleModel.Video? {
            guard let title, !title.isEmpty else { return nil }
            let video = TitleModel.Video(title: title, channel: uploader ?? channel, track: track, artist: artist)
            return video.named ? nil : video
        }

        /// The names that the language model reads from the title when it answers in time, `song` otherwise.
        func namedSong() async -> (title: String?, artist: String?) {
            if let video, let names = await TitleModel.names(for: video) { return (names.title, names.artist) }
            return song
        }

        /// `Artist - Topic`, `ArtistVEVO` and `Artist Official` name the artist.
        static func channelName(_ name: String) -> String {
            var name = name
            for suffix in [" - Topic", "VEVO", " Official", " official"] where name.hasSuffix(suffix) {
                name = String(name.dropLast(suffix.count))
            }
            return name.trimmingCharacters(in: .whitespaces)
        }
    }

    /// Runs a program for its output, which comes back nil when it fails or takes longer than `seconds`.
    static func run(_ program: URL, _ arguments: [String], seconds: Double) async -> String? {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = program
            process.arguments = arguments
            process.environment = Downloader.environment
            process.standardInput = FileHandle.nullDevice
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            let lock = NSLock()
            var resumed = false
            let resume = { (text: String?) in
                lock.withLock {
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: text)
                }
            }
            do { try process.run() } catch { return resume(nil) }
            DispatchQueue.global().async {
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let status = process.waitForExit()
                resume(status == 0 || (status == Process.unknownExit && !data.isEmpty) ? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                if process.isRunning { process.terminate() }
                resume(nil)
            }
        }
    }

    /// A name for the files of a link, the same each time.
    static func key(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// The songs that links were downloaded into, in `~/Library/Caches/Muskey/Links`, so a link opened again plays at
/// once. The songs opened longest ago go once the folder holds more than 2 GB. When a song was opened is its file's
/// access date: the stems, the waveform and the notes of a song are cached under its file's modification date, which
/// has to stay the date of the download.
final class LinkCache {
    /// The folder of the self-tests, which leave the cache of links alone.
    nonisolated(unsafe) static var testFolder: URL?
    let folder = LinkCache.testFolder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey/Links")
    private var index: URL { folder.appending(path: "links.json") }
    private static let limit = 2_000_000_000
    /// Every read and write of the index, from every instance and from the cleanup, one at a time. A song kept
    /// after a download is written there off the main thread, and a read waits for it, as does quitting.
    private static let queue: DispatchQueue = {
        let queue = DispatchQueue(label: "muskey.links", qos: .utility)
        StoreFiles.add(queue)
        return queue
    }()

    func song(for url: URL) -> FilePlayer.Song? {
        guard let song = Self.queue.sync(execute: load)[url.absoluteString], FileManager.default.fileExists(atPath: song.path) else { return nil }
        // Opened again, so it is the newest for the limit.
        var values = URLResourceValues()
        values.contentAccessDate = Date()
        var file = URL(fileURLWithPath: song.path)
        try? file.setResourceValues(values)
        return song
    }

    /// The link that the song at `path` was downloaded from.
    func link(ofFile path: String) -> URL? {
        Self.queue.sync(execute: load).first { $0.value.path == path }.flatMap { URL(string: $0.key) }
    }

    /// The link was downloaded before, and its song plays at once.
    func has(_ url: URL) -> Bool {
        Self.queue.sync(execute: load)[url.absoluteString].map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// The links that songs were downloaded from, the song opened last first.
    func recent(_ limit: Int) -> [(link: URL, song: FilePlayer.Song)] {
        Self.queue.sync(execute: load).compactMap { key, song -> (URL, FilePlayer.Song, Date)? in
            guard let link = URL(string: key),
                  let date = try? URL(fileURLWithPath: song.path).resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate
            else { return nil }
            return (link, song, date)
        }
        .sorted { $0.2 > $1.2 }
        .prefix(limit)
        .map { (link: $0.0, song: $0.1) }
    }

    /// Deletes a downloaded file that turned out to be no song, and forgets its link.
    func forget(file path: String) {
        Self.queue.async { [self] in
            var songs = load()
            songs = songs.filter { $0.value.path != path }
            if let data = try? JSONEncoder().encode(songs) { try? data.write(to: index, options: .atomic) }
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    /// Adds the song to the index, after deleting the oldest songs past the limit, which lists the whole folder.
    /// A song of the cache with the dates of its page, which a song downloaded before Muskey kept them gets from a
    /// read of the page, kept in the cache.
    static func dated(_ song: FilePlayer.Song, for url: URL, direct: Bool, in cache: LinkCache) async -> FilePlayer.Song {
        guard song.dates == nil, !direct, let dates = await LinkDownload.readDates(url.absoluteString) else { return song }
        var dated = song
        dated.dates = dates
        cache.keep(dated, for: url)
        return dated
    }

    func keep(_ song: FilePlayer.Song, for url: URL) {
        Self.queue.async { [self] in
            var songs = load()
            songs[url.absoluteString] = song
            trim(&songs)
            if let data = try? JSONEncoder().encode(songs) { try? data.write(to: index, options: .atomic) }
        }
    }

    private func load() -> [String: FilePlayer.Song] {
        (try? Data(contentsOf: index)).flatMap { try? JSONDecoder().decode([String: FilePlayer.Song].self, from: $0) } ?? [:]
    }

    /// Deletes the songs that weren't opened for `age`, except the ones at `kept`, and forgets their links.
    func sweep(olderThan age: TimeInterval, keeping kept: Set<String>) -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentAccessDateKey])) ?? []
        let deadline = Date().addingTimeInterval(-age)
        var removed = 0
        for file in files where file.lastPathComponent != "links.json" && !kept.contains(file.path) {
            guard let date = try? file.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate, date < deadline else { continue }
            if (try? FileManager.default.removeItem(at: file)) != nil { removed += 1 }
        }
        guard removed > 0 else { return 0 }
        Self.queue.sync {
            let songs = load().filter { FileManager.default.fileExists(atPath: $0.value.path) }
            if let data = try? JSONEncoder().encode(songs) { try? data.write(to: index, options: .atomic) }
        }
        return removed
    }

    private func trim(_ songs: inout [String: FilePlayer.Song]) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentAccessDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        let sized = files.filter { $0.lastPathComponent != "links.json" }.compactMap { file -> (URL, Int, Date)? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return (file, values.fileSize ?? 0, values.contentAccessDate ?? .distantPast)
        }.sorted { $0.2 < $1.2 }
        var total = sized.reduce(0) { $0 + $1.1 }
        for (file, size, _) in sized where total > Self.limit {
            try? FileManager.default.removeItem(at: file)
            total -= size
        }
        songs = songs.filter { FileManager.default.fileExists(atPath: $0.value.path) }
    }
}
