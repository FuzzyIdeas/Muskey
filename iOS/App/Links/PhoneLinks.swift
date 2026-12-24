import AVFoundation
import CryptoKit
import Foundation
import os
import UIKit

#if !APPSTORE
    private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "yt-dlp")
#endif

/// Reads and downloads pasted links on the iPhone itself, with the yt-dlp inside the app, while no paired Mac answers.
/// A Mac that answers reads and downloads them instead.
@MainActor
protocol PhoneLinkService: AnyObject {
    /// What a link holds: a song, or the songs of a playlist or an album.
    func details(of link: URL) async throws -> MacWire.LinkDetails
    /// Downloads a link's song into the iPhone's Muskey folder, tagged with `names` when given.
    func download(link: URL, names: MacWire.LinkNames?, progress: @Sendable @escaping (Double) -> Void) async throws -> URL
    /// The links of the albums that YouTube Music finds for an artist and an album's title, best first.
    func albumLinks(searching query: String) async throws -> [URL]
    /// Why the songs at `links` can't be played, grouped by the site's reason, read with the iPhone's yt-dlp.
    func reasons(of links: [String]) async throws -> [UnavailableGroup]
    /// Add Album without a Mac: downloads the songs of an album that `known` doesn't have into the Muskey folder, in
    /// the same layout and with the same tags as the Mac writes, which the folder sync then carries to the Mac.
    /// `previous` is the status of an earlier add of the album that stopped, which this one goes on from. With `sync`,
    /// only the playlist's songs that a synced album lacks are added, into that album.
    func addAlbum(_ details: MacWire.LinkDetails, link: URL, known: [(title: String, artist: String?, file: URL?)], previous: AlbumStatus?,
                  sync: PlaylistAlbumSync?, progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus
}

extension PhoneLinkService {
    /// Without yt-dlp, no song can be asked about, and every one counts as a song without a reason.
    func reasons(of links: [String]) async throws -> [UnavailableGroup] {
        UnavailableReasons.groups([], total: links.count)
    }

    func addAlbum(_ details: MacWire.LinkDetails, link: URL, known: [(title: String, artist: String?, file: URL?)], previous: AlbumStatus?,
                  progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus {
        try await addAlbum(details, link: link, known: known, previous: previous, sync: nil, progress: progress)
    }
}

#if !APPSTORE
/// The times and sizes of a download on the iPhone, for the self-test.
struct PhoneDownload: Sendable {
    var file: URL
    var bytes: Int64
    var fetchSeconds: Double
    /// Seconds spent waiting for the site to send the file.
    var waitSeconds: Double
    var totalSeconds: Double
    var duration: Double
    var expectedDuration: Double?
    var format: String
    var byYTDLP: Bool
    /// The page's release and upload dates, for the year of a song of an album.
    var dates: PageDates? = nil
}

@MainActor
final class PhoneLinks: PhoneLinkService {
    static let shared = PhoneLinks()

    /// Reads a link with yt-dlp. A read takes a few seconds, and it asks iOS for time to finish when the app leaves the
    /// screen, as a download does.
    func details(of link: URL) async throws -> MacWire.LinkDetails {
        let background = UIApplication.shared.beginBackgroundTask(withName: "Read a link") {}
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        return try await YTDLP.shared.details(of: link).details
    }

    func download(link: URL, names: MacWire.LinkNames?, progress: @Sendable @escaping (Double) -> Void) async throws -> URL {
        try await timedDownload(link: link, names: names, progress: progress).file
    }

    func albumLinks(searching query: String) async throws -> [URL] {
        let background = UIApplication.shared.beginBackgroundTask(withName: "Search for an album") {}
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        return try await YTDLP.shared.albumLinks(searching: query, limit: FullAlbums.candidates)
    }

    func reasons(of links: [String]) async throws -> [UnavailableGroup] {
        let background = UIApplication.shared.beginBackgroundTask(withName: "Ask about unavailable songs") {}
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        return try await YTDLP.shared.reasons(of: links)
    }

    /// Finds the song's audio, downloads it with URLSession (or with yt-dlp for a stream without a single file), writes
    /// it as a tagged M4A and adds it to the library. iOS gives an app some time to finish when it leaves the screen,
    /// and the download asks for it, so a song keeps downloading while another app is in front.
    /// With `keeping`, the audio downloads into that folder, which a download that stops leaves as it is, and the next
    /// download of the same song goes on from the part that it holds. With `lookups` (the Noiseblend integration setting of
    /// the paired Mac), Noiseblend is asked for the year of the song's album. With `askModel`, the language model names a
    /// song that `names` doesn't name while it downloads; an album names its songs before they download.
    func timedDownload(link: URL, names: MacWire.LinkNames?, into destination: URL? = nil, addToLibrary: Bool = true, keeping: URL? = nil,
                       lookups: Bool = OnlineLinks.allowed, askModel: Bool = true, progress: @Sendable @escaping (Double) -> Void) async throws -> PhoneDownload {
        let started = Date()
        let background = UIApplication.shared.beginBackgroundTask(withName: "Download a song") {}
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        progress(0)
        var (page, _) = try await YTDLP.shared.audio(of: link)
        guard var audio = page.audio else { throw YTDLP.Failure.unsupported("no audio") }
        // The model reads the title while the song downloads, so the download rarely waits for its answer.
        let video = askModel && names?.title == nil && names?.artist == nil ? YTDLPParse.video(page) : nil
        let modelNames = video.map { video in Task.detached(priority: .utility) { await TitleModel.names(for: video) } }
        let folder = keeping ?? FileManager.default.temporaryDirectory.appending(path: "link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { if keeping == nil { try? FileManager.default.removeItem(at: folder) } }
        let resume = keeping != nil

        // Reading the page is the first tenth of the bar, and writing the M4A the last few percent.
        let scaled: @Sendable (Double) -> Void = { value in progress(0.1 + value * 0.85) }
        progress(0.1)
        var source: URL
        var bytes: Int64 = 0
        var fetchSeconds = 0.0, waitSeconds = 0.0
        var byYTDLP = false
        if audio.isFile {
            source = folder.appending(path: "audio.\(audio.ext ?? "m4a")")
            do {
                (bytes, fetchSeconds, waitSeconds) = try await LinkFetch.download(audio, to: source, resume: resume, progress: scaled)
            } catch LinkFetch.Failure.status(403) where YTDLP.solver == "auto" && YTDLPParse.siteName(link.absoluteString).hasPrefix("YouTube") {
                // YouTube can refuse the address that a client without JavaScript got. The address that the client
                // which solves the challenges gets is tried once.
                log.notice("the site refused the address, finding it again with the challenges solved")
                (page, _) = try await YTDLP.shared.audio(of: link, solving: true)
                guard let solved = page.audio, solved.isFile else { throw LinkFetch.Failure.status(403) }
                audio = solved
                source = folder.appending(path: "audio.\(audio.ext ?? "m4a")")
                (bytes, fetchSeconds, waitSeconds) = try await LinkFetch.download(audio, to: source, resume: resume, progress: scaled)
            }
        } else {
            byYTDLP = true
            let fetchStarted = Date()
            source = try await YTDLP.shared.download(link, into: folder, progress: scaled).file
            fetchSeconds = Date().timeIntervalSince(fetchStarted)
            bytes = Int64((try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }

        var named = Self.names(names, page: page, link: link, model: await modelNames?.value)
        let own = (try? await TagEdit.read(source))?.year
        named.year = await LinkYear.resolve(own: own, title: named.title, artist: named.artist, album: named.album, duration: page.duration ?? audio.duration,
                                            page: page.dates, online: lookups)
        let cover = await Self.coverJPEG(named.cover)
        let ext = source.pathExtension.isEmpty ? (audio.ext ?? "m4a") : source.pathExtension
        let file = try await LinkFile.finish(source, ext: ext, names: named, cover: cover, into: destination ?? Library.folder)
        let duration = (try? await AVURLAssetDuration.seconds(of: file)) ?? 0
        if addToLibrary { await AppModel.shared?.library.scanLocal() }
        progress(1)
        let result = PhoneDownload(file: file, bytes: bytes, fetchSeconds: fetchSeconds, waitSeconds: waitSeconds, totalSeconds: Date().timeIntervalSince(started),
                                   duration: duration, expectedDuration: page.duration ?? audio.duration,
                                   format: "\(audio.formatID ?? "?") \(audio.ext ?? "?") \(audio.protocol ?? "?")", byYTDLP: byYTDLP, dates: page.dates)
        log.notice("downloaded \(file.lastPathComponent, privacy: .public): \(bytes, privacy: .public) bytes in \(String(format: "%.2f", fetchSeconds), privacy: .public) s, \(String(format: "%.1f", duration), privacy: .public) s long")
        return result
    }


    /// Downloads the songs one after the other, since the iPhone shares its network and battery with everything else,
    /// and writes each one into `Artist/Album/01 Title.m4a` in the Muskey folder with the album's tags and cover, as
    /// soon as it downloaded. An add that stops on a lost network, a full disk or a stop keeps the songs before it, and
    /// the part of the song that it stopped during. `previous` is the status of that add: the next add of the album
    /// takes the songs that it wrote as added, and goes on from the part that is kept. A song that the library has on
    /// the iPhone (`known` with a file) is written into the album as a clone of that file, which takes no more space.
    /// A sync of a playlist album adds only the songs that `sync` doesn't know, numbered after the album's last song,
    /// with the album's names and cover, into its folder.
    func addAlbum(_ details: MacWire.LinkDetails, link: URL, known: [(title: String, artist: String?, file: URL?)], previous: AlbumStatus?,
                  sync: PlaylistAlbumSync?, progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus {
        let entries = sync.map { $0.entries(of: details.entries ?? []) } ?? details.entries ?? []
        let plain = AlbumNames.kind(of: link.absoluteString) != .youtubePlaylist
        var songs = entries.map { entry -> (title: String, artist: String?) in
            if entry.artist?.isEmpty == false { return (AlbumNames.cleanTitle(entry.title), entry.artist) }
            return AlbumNames.song(title: entry.title, channel: nil, plain: plain)
        }
        // The language model names the songs of a playlist, whose videos name them in any way, before the album's
        // artist and the files' names are taken from them. An add that goes on from one that stopped takes only the
        // answers kept then, and that add's artist and titles, so the songs that it wrote are found again.
        let resumed = !plain && sync == nil ? previous : nil
        if !plain {
            let asked = entries.indices.filter { entries[$0].video?.isEmpty == false }
            let answers = await TitleModel.names(for: asked.map { TitleModel.Video(title: entries[$0].video ?? "", channel: entries[$0].channel) },
                                                 asking: resumed == nil)
            for (index, names) in zip(asked, answers) {
                if let names { songs[index] = (names.title, names.artist) }
            }
            if let tracks = resumed?.tracks {
                for index in songs.indices where tracks.indices.contains(index) && tracks[index].state == .done && tracks[index].link == entries[index].link {
                    songs[index].title = tracks[index].title
                }
            }
        }
        let album = sync?.album ?? (AlbumNames.albumTitle(details.title).isEmpty ? "Unknown Album" : AlbumNames.albumTitle(details.title))
        let albumArtist = sync?.artist ?? resumed?.artist ?? AlbumNames.albumArtist(songs.map(\.artist), owner: details.artist)
        let folder = sync?.folder ?? AlbumNames.folder(albumArtist: albumArtist, album: album)
        let track = { (index: Int) in sync?.track(index) ?? index + 1 }
        let tracks = sync?.tracks(adding: entries.count) ?? entries.count
        let places = songs.indices.map { folder + "/" + AlbumNames.fileName(title: songs[$0].title, track: track($0)) }
        let work = Self.albumWork(for: link)
        // The part of a song that an add kept goes by the song's place in the album. The songs of a sync shift between
        // runs, as the album learns the ones that were added, so a sync keeps them by their video instead.
        let keptFolder = { (index: Int) -> URL in
            if sync != nil, let id = PlaylistFeed.videoID(of: entries[index].link) { return work.appending(path: "video-" + id) }
            return work.appending(path: "\(index + 1)")
        }

        var status = AlbumStatus(id: previous?.id ?? UUID().uuidString, link: link.absoluteString, title: album, artist: albumArtist,
                                 synced: true, folder: folder)
        status.start(songs.indices.map { (songs[$0].title, entries[$0].link) }, places: places, previous: sync == nil ? previous : nil,
                     written: { FileManager.default.fileExists(atPath: Library.folder.appending(path: $0).path) },
                     known: { index in known.contains { AlbumNames.sameSong(($0.title, $0.artist), songs[index]) } },
                     kept: { Self.keptPart(in: keptFolder($0)) })
        // A playlist without new songs: nothing to read or download.
        if sync != nil, entries.isEmpty {
            status.done = true
            status.progress = 1
            progress(status)
            return status
        }

        let run = PhoneAlbumRun(status: status, report: progress)
        defer { run.end() }
        run.send()
        // A song added to a synced album takes the cover of its songs when its video has none, as on the Mac.
        let albumFolder = Library.folder.appending(path: folder)
        var cover: Data?
        if sync != nil, let first = AlbumNames.songFiles(in: albumFolder).first { cover = await TagEdit.cover(of: first) }
        if cover == nil { cover = await Self.albumCover(details) }
        // The songs of a playlist carry the pictures of their videos, as on the Mac. A picture of the playlist's own goes
        // on the first song written, marked as the one that the album shows.
        var ownCover = !plain && sync == nil && cover != nil && details.cover.map { !AlbumNames.isVideoCover($0) } ?? false
            && AlbumNames.songFiles(in: albumFolder).isEmpty
        let songCover = { (index: Int, tags: inout AlbumTags, copy: URL?) async -> Data? in
            guard !plain else { return cover }
            if ownCover {
                tags.albumCover = true
                return cover
            }
            if let copy, let old = try? await TagEdit.read(copy), old.hasCover { return nil }
            return await Self.firstCover(AlbumNames.videoCovers(of: entries[index].link)) ?? cover
        }
        // The album's year: Noiseblend's for an album that it knows, else the first year that a song's page says
        // the song came out in, as each song is written once it downloads. The songs of a playlist that isn't an album
        // keep the year of their own page.
        let kind = AlbumNames.kind(of: link.absoluteString)
        var albumYear: Int?
        if kind != .youtubePlaylist, OnlineLinks.allowed { albumYear = await NoiseblendMatch.shared.releaseYear(album: album, artist: albumArtist) }
        // A song that the library has in another album too must not be written into this one each time that it is added.
        let copied = songs.indices.filter { run.status.tracks?[$0].state == .skipped && run.status.tracks?[$0].file == nil }
        let videos = copied.isEmpty ? [] : await AlbumNames.videos(in: albumFolder)
        for index in copied {
            let target = Library.folder.appending(path: places[index])
            // A song that the album has already, in its own folder, isn't written into it a second time.
            guard !FileManager.default.fileExists(atPath: target.path),
                  PlaylistFeed.videoID(of: entries[index].link).map(videos.contains) != true
            else { continue }
            let copies = known.filter { $0.file != nil && AlbumNames.sameSong(($0.title, $0.artist), songs[index]) }.compactMap(\.file)
            guard let copy = copies.first, !copies.contains(where: { AlbumNames.isFile($0, in: albumFolder) }),
                  !AlbumNames.hasClone(of: copy, in: albumFolder)
            else { continue }
            var tags = AlbumTags(title: songs[index].title, artist: songs[index].artist ?? albumArtist, album: album, albumArtist: albumArtist,
                                 track: track(index), tracks: tracks, year: kind == .youtubePlaylist ? nil : albumYear,
                                 links: SourceLinks.Pair(song: SourceLinks.songSource(link: entries[index].link, uri: entries[index].uri),
                                                         album: link.absoluteString))
            let picture = await songCover(index, &tags, copy)
            if let written = await AlbumNames.clone(copy, tags: tags, cover: picture, to: target) {
                ownCover = false
                run.cloned(index, file: (places[index] as NSString).deletingLastPathComponent + "/" + written.lastPathComponent)
            }
        }
        for index in run.status.remaining {
            if Task.isCancelled { return run.stop("it was stopped", kept: [:]) }
            guard let url = URL(string: entries[index].link) else {
                run.failed(index)
                continue
            }
            let keeping = keptFolder(index)
            // The part kept from before shows from the start, rather than 0% until the page is read.
            let from = run.status.tracks?[index].progress ?? 0
            run.downloading(index)
            do {
                let song = try await timedDownload(link: url, names: nil, into: work, addToLibrary: false, keeping: keeping, lookups: false,
                                                   askModel: false) { part in
                    Task { @MainActor in run.part(index, max(part, from)) }
                }
                if kind != .youtubePlaylist, albumYear == nil { albumYear = song.dates?.released }
                var tags = AlbumTags(title: songs[index].title, artist: songs[index].artist ?? albumArtist, album: album, albumArtist: albumArtist,
                                     track: track(index), tracks: tracks,
                                     year: kind == .youtubePlaylist ? song.dates?.year : albumYear ?? song.dates?.year,
                                     links: SourceLinks.Pair(song: SourceLinks.songSource(link: entries[index].link, uri: entries[index].uri),
                                                             album: link.absoluteString))
                let target = Library.folder.appending(path: places[index])
                let picture = await songCover(index, &tags, nil)
                let wrote = await AlbumNames.write(song.file, tags: tags, cover: picture, to: target) != nil
                if wrote {
                    ownCover = false
                    try? FileManager.default.removeItem(at: song.file)
                    try? FileManager.default.removeItem(at: keeping)
                    run.finished(index, file: places[index])
                } else if Self.diskFull() {
                    try? FileManager.default.removeItem(at: song.file)
                    return run.stop("the disk is full", kept: [:])
                } else {
                    run.failed(index)
                }
            } catch {
                if let reason = Self.stopReason(error) {
                    return run.stop(reason, kept: [index: Self.keptPart(in: keeping) ?? 0])
                }
                log.error("a song of an album couldn't be downloaded: \(error.localizedDescription, privacy: .public)")
                run.failed(index)
            }
        }
        await AppModel.shared?.library.scanLocal()
        status = run.status
        status.done = true
        if status.failed > 0 {
            status.error = status.failed == 1 ? "1 song couldn't be downloaded" : "\(status.failed) songs couldn't be downloaded"
        } else {
            status.progress = 1
            try? FileManager.default.removeItem(at: work)
        }
        return status
    }

    /// The folder that an album's songs download into, one for each link, which an add that stops leaves for the next
    /// add of the same album. iOS may empty it when the iPhone needs space, and the songs then download from the start.
    nonisolated static func albumWork(for link: URL) -> URL {
        let hash = SHA256.hash(data: Data(link.absoluteString.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey/Albums/\(hash)")
    }

    /// The part of a song that an earlier add left in `folder`, as the share of the song's progress that it stands for.
    nonisolated static func keptPart(in folder: URL) -> Double? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        guard let share = files.lazy.compactMap({ LinkFetch.kept($0)?.share }).first else { return nil }
        // Reading the page is the first tenth of a song's progress, and writing the M4A the last few percent.
        return 0.1 + share * 0.85
    }

    /// Why an add stops at a failure, rather than counting the song as failed and going on to the next: the network
    /// went away, the disk is full, or the add was stopped. Nil for a failure of the song itself.
    nonisolated static func stopReason(_ error: Error) -> String? {
        if error is CancellationError { return "it was stopped" }
        if let failure = error as? YTDLP.Failure {
            switch failure {
            case .cancelled: return "it was stopped"
            case .network: return "the network went away"
            case .unsupported, .failed: return nil
            }
        }
        if let error = error as? URLError {
            let network: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost,
                                               .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
                                               .callIsActive, .secureConnectionFailed]
            if error.code == .cancelled { return "it was stopped" }
            if network.contains(error.code) { return "the network went away" }
            return nil
        }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteOutOfSpaceError { return "the disk is full" }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOSPC) { return "the disk is full" }
        return nil
    }

    /// Less than 100 MB is left for the iPhone's files, which a song of an album may not fit in.
    nonisolated static func diskFull() -> Bool {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let values = try? documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage else { return false }
        return free < 100_000_000
    }

    /// The album's cover, square and at most as large as the Mac writes it, from Spotify's largest when it is one.
    private static func albumCover(_ details: MacWire.LinkDetails) async -> Data? {
        await firstCover([details.cover.map(AlbumNames.largeSpotifyCover), details.cover, details.entries?.first?.cover].compactMap { $0 })
    }

    /// The first picture that loads, as a cover.
    private static func firstCover(_ addresses: [String]) async -> Data? {
        for address in addresses {
            guard let url = URL(string: address), url.scheme == "https",
                  let (data, response) = try? await URLSession.shared.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200,
                  data.count < 15_000_000, let jpeg = AlbumNames.coverJPEG(data)
            else { continue }
            return jpeg
        }
        return nil
    }

    /// A Spotify song keeps the names that Spotify gives it; a video is named from its page, as on the Mac, or by the
    /// language model's names for its title (`model`). The file keeps the link that it was downloaded from, or the
    /// Spotify page that `given` names for a song from a search.
    nonisolated static func names(_ given: MacWire.LinkNames?, page: YTDLPPage, link: URL? = nil, model: TitleModel.Names? = nil) -> LinkFile.Names {
        let rules = YTDLPParse.song(page)
        let named = model.map { (title: Optional($0.title), artist: $0.artist) } ?? rules
        let title = given?.title ?? named.title.map(YTDLPParse.plainTitle) ?? page.title ?? "Song"
        let links = SourceLinks.Pair(song: given?.source ?? link?.absoluteString, album: given?.albumSource)
        return LinkFile.Names(title: title, artist: given?.artist ?? named.artist, album: given?.album ?? page.album,
                              cover: given?.cover ?? YTDLPParse.cover(page.thumbnails, fallback: page.thumbnail), links: links.isEmpty ? nil : links)
    }

    /// The cover as JPEG, which M4A tags hold; YouTube's thumbnails are often WebP.
    private static func coverJPEG(_ address: String?) async -> Data? {
        guard let address, let url = URL(string: address), url.scheme == "https" else { return nil }
        guard let (data, response) = try? await URLSession.shared.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200,
              data.count < 10_000_000, let image = UIImage(data: data) else { return nil }
        return image.jpegData(compressionQuality: 0.9)
    }
}

enum AVURLAssetDuration {
    static func seconds(of file: URL) async throws -> Double {
        let duration = try await AVURLAsset(url: file).load(.duration)
        let seconds = CMTimeGetSeconds(duration)
        return seconds.isFinite ? seconds : 0
    }
}

/// The status of an album that the iPhone adds, which each song's progress changes. It is sent at most four times a
/// second, and every five seconds while nothing moves, so a song that stalls shows as slow.
@MainActor
final class PhoneAlbumRun {
    private(set) var status: AlbumStatus
    private let report: @Sendable (AlbumStatus) -> Void
    private var sent = Date.distantPast
    private var ticker: Task<Void, Never>?

    init(status: AlbumStatus, report: @escaping @Sendable (AlbumStatus) -> Void) {
        self.status = status
        self.report = report
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                send()
            }
        }
    }

    func send() {
        sent = Date()
        report(status.marked())
    }

    func downloading(_ index: Int) {
        status.downloading(index)
        send()
    }

    /// A part of a song came. One that comes after the song ended, or after the add stopped, is left out.
    func part(_ index: Int, _ value: Double) {
        guard status.tracks?.indices.contains(index) == true, status.tracks?[index].state == .downloading else { return }
        status.downloading(index, part: value)
        if Date().timeIntervalSince(sent) > 0.25 { send() }
    }

    func finished(_ index: Int, file: String) {
        status.finished(index, file: file)
        send()
    }

    func failed(_ index: Int) {
        status.failed(index)
        send()
    }

    func cloned(_ index: Int, file: String) {
        status.cloned(index, file: file)
        send()
    }

    /// Ends the add before every song was tried, keeping `kept` of the song that it stopped during.
    func stop(_ reason: String, kept: [Int: Double]) -> AlbumStatus {
        log.notice("adding an album stopped because \(reason, privacy: .public)")
        status.stop(kept: kept)
        status.error = "Stopped"
        send()
        return status
    }

    func end() { ticker?.cancel() }
}
#endif
