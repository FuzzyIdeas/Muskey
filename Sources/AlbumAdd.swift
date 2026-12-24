import AVFoundation
import CryptoKit
import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "AlbumAdd")

/// An album as Add Album downloads it: its names, its cover, and for each song the page that it downloads from.
struct AlbumPlan {
    struct Song {
        var tags: AlbumTags
        /// The page that the song downloads from, or nil until a search finds it, as for a Spotify song that the
        /// album on YouTube Music doesn't have.
        var link: String?
        /// The length that a search result has to match, from Spotify.
        var duration: Double?
        /// The song's page on Spotify for a Spotify album, which the file keeps in place of the video that it downloads
        /// from, as the link hotkey keeps a Spotify song's link.
        var page: String? = nil
        /// The video's title and channel, which the language model names the song from, for a playlist whose videos
        /// name their songs in any way. Nil for the songs of an album, which the site names.
        var video: TitleModel.Video? = nil
        /// The artist that the video names, nil when the album's artist stands in for it.
        var videoArtist: String? = nil
    }

    var title: String
    var artist: String
    /// The addresses of the cover, the best first.
    var covers: [String]
    var songs: [Song]
    /// The channel of the playlist, which is the album's artist when its songs share none.
    var owner: String? = nil
    /// The first of `covers` is a picture that the playlist's owner chose, which none of its songs has.
    var ownCover = false
}

// MARK: Reading an album

enum AlbumReader {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// What `yt-dlp --dump-single-json --flat-playlist` says about a playlist.
    struct Page: Decodable {
        struct Thumbnail: Decodable {
            var url: String
            var width: Int?
            var height: Int?
        }

        struct Entry: Decodable {
            var id: String?
            var url: String?
            var title: String?
            var duration: Double?
            var uploader: String?
            var channel: String?
        }

        var title: String?
        var uploader: String?
        var channel: String?
        var thumbnails: [Thumbnail]?
        var entries: [Entry]?
    }

    /// The album of a YouTube playlist: the songs in the playlist's order, with the artist that most of them share as
    /// the album's artist. The covers are the playlist's square pictures, largest first (an album of YouTube Music
    /// has them), and otherwise the pictures of the first video, whose middle square is the cover of a song that a
    /// label uploaded.
    /// A synced playlist passes a higher `limit` than an add, since the songs added to it come at its end.
    static func plan(youtube data: Data, kind: AlbumNames.LinkKind, limit: Int = LinkParse.maxEntries) -> AlbumPlan? {
        guard let page = try? JSONDecoder().decode(Page.self, from: data), let entries = page.entries else { return nil }
        let hidden: Set<String> = ["[Private video]", "[Deleted video]", "[Unavailable video]"]
        let listed = entries.prefix(limit).compactMap { entry -> (Page.Entry, (title: String, artist: String?))? in
            guard let url = entry.url, url.hasPrefix("https://") || url.hasPrefix("http://"), let title = entry.title, !hidden.contains(title) else { return nil }
            return (entry, AlbumNames.song(title: title, channel: entry.uploader ?? entry.channel, plain: kind == .youtubeMusicAlbum))
        }
        guard !listed.isEmpty else { return nil }
        let album = AlbumNames.albumTitle(page.title ?? "")
        let albumArtist = AlbumNames.albumArtist(listed.map(\.1.artist), owner: page.uploader ?? page.channel)
        let songs = listed.enumerated().map { index, item in
            AlbumPlan.Song(tags: AlbumTags(title: item.1.title, artist: item.1.artist ?? albumArtist, album: album.isEmpty ? "Unknown Album" : album,
                                           albumArtist: albumArtist, track: index + 1, tracks: listed.count),
                           link: item.0.url, duration: item.0.duration,
                           video: kind == .youtubePlaylist ? item.0.title.map { TitleModel.Video(title: $0, channel: item.0.uploader ?? item.0.channel) } : nil,
                           videoArtist: item.1.artist)
        }
        let square = (page.thumbnails ?? []).filter { t in
            guard let width = t.width, let height = t.height, width > 0 else { return false }
            return abs(width - height) * 20 < width && t.url.hasPrefix("https://")
        }.sorted { ($0.width ?? 0) > ($1.width ?? 0) }.map(\.url)
        let video = AlbumNames.videoCovers(of: listed.first?.0.url)
        return AlbumPlan(title: album.isEmpty ? "Unknown Album" : album, artist: albumArtist, covers: square + video, songs: songs,
                         owner: page.uploader ?? page.channel,
                         ownCover: kind == .youtubePlaylist && square.first.map { !AlbumNames.isVideoCover($0) } ?? false)
    }

    /// The plan with the names that the language model reads from the titles of the playlist's videos. The album's
    /// artist is taken again from the songs' artists, unless the album has one already, as a synced playlist does.
    /// Without `asking`, only the answers kept from before name the songs.
    static func named(_ plan: AlbumPlan, keepingArtist: Bool, asking: Bool = true) async -> AlbumPlan {
        let asked = plan.songs.indices.filter { plan.songs[$0].video != nil }
        guard !asked.isEmpty else { return plan }
        let answers = await TitleModel.names(for: asked.compactMap { plan.songs[$0].video }, asking: asking)
        var plan = plan
        var answered = Set<Int>()
        for (index, names) in zip(asked, answers) {
            guard let names else { continue }
            plan.songs[index].tags.title = names.title
            plan.songs[index].videoArtist = names.artist
            answered.insert(index)
        }
        guard !answered.isEmpty else { return plan }
        if !keepingArtist {
            plan.artist = AlbumNames.albumArtist(plan.songs.map(\.videoArtist), owner: plan.owner)
            for index in plan.songs.indices { plan.songs[index].tags.albumArtist = plan.artist }
        }
        // The songs without an artist of their own take the album's artist, which can be another one now.
        for index in plan.songs.indices where answered.contains(index) || (!keepingArtist && plan.songs[index].videoArtist == nil) {
            plan.songs[index].tags.artist = plan.songs[index].videoArtist ?? plan.artist
        }
        return plan
    }

    /// The album of a Spotify link, named as on Spotify, in Spotify's order. The songs have no pages yet.
    static func plan(spotify answer: SpotifyLinks.Answer) -> AlbumPlan? {
        let tracks = answer.tracks.filter { !$0.title.isEmpty }
        guard !tracks.isEmpty else { return nil }
        let albumArtist = answer.owner.flatMap { $0.isEmpty ? nil : $0 } ?? tracks.first?.artists.first ?? "Unknown Artist"
        let songs = tracks.enumerated().map { index, track in
            AlbumPlan.Song(tags: AlbumTags(title: track.title, artist: track.artists.isEmpty ? albumArtist : track.artists.joined(separator: ", "),
                                           album: answer.title, albumArtist: albumArtist, track: index + 1, tracks: tracks.count),
                           link: nil, duration: track.duration, page: SourceLinks.clean(track.uri))
        }
        let cover = answer.cover ?? tracks.first?.cover
        return AlbumPlan(title: answer.title, artist: albumArtist, covers: cover.map { [AlbumNames.largeSpotifyCover($0), $0] } ?? [], songs: songs)
    }

    /// Reads the album of a link: a YouTube or YouTube Music playlist with yt-dlp, or a Spotify album through
    /// Noiseblend, whose songs are then looked for in the same album on YouTube Music.
    static func plan(for link: String, downloader: URL, limit: Int = LinkParse.maxEntries) async throws -> AlbumPlan {
        guard let kind = AlbumNames.kind(of: link) else { throw Failure("That isn't a link to an album") }
        if kind == .spotifyAlbum {
            let session = URLSession(configuration: .ephemeral)
            let answer: SpotifyLinks.Answer
            do { answer = try await SpotifyLinks.read(link, session: session) } catch { throw Failure("Spotify's album couldn't be read: \(error.localizedDescription)") }
            guard var plan = plan(spotify: answer) else { throw Failure("Spotify has no songs for that album") }
            // `--add-album-search` looks for each song on its own, as for an album that YouTube Music doesn't have.
            if !TestFlags.has("--add-album-search"), let found = await findOnYouTubeMusic(plan, downloader: downloader) {
                for (index, candidate) in found { plan.songs[index].link = candidate.link }
                log.info("the album is on YouTube Music with \(found.count) of its \(plan.songs.count) songs")
            } else {
                log.info("the album isn't on YouTube Music, each song is searched for")
            }
            return plan
        }
        let arguments = ["--ignore-config", "--no-warnings", "--dump-single-json", "--flat-playlist", "--playlist-items", "1:\(limit)", "--", link]
        let result = await LinkReader.run(downloader, arguments, seconds: 60)
        guard result.status == 0 else {
            log.error("yt-dlp couldn't read an album: \(result.error, privacy: .public)")
            throw Failure("The link has no album that Muskey can read")
        }
        guard let plan = plan(youtube: result.output, kind: kind, limit: limit) else { throw Failure("The album has no songs that Muskey can download") }
        return plan
    }

    /// The songs of the same album on YouTube Music, by the index of each song of `plan`: the first of the albums that
    /// a search for the artist and the title finds where most songs have the same titles and lengths.
    static func findOnYouTubeMusic(_ plan: AlbumPlan, downloader: URL) async -> [Int: AlbumNames.Candidate]? {
        var components = URLComponents(string: "https://music.youtube.com/search")!
        components.queryItems = [URLQueryItem(name: "q", value: "\(LyricsFinder.firstArtistName(plan.artist)) \(plan.title)")]
        guard let search = components.url?.absoluteString else { return nil }
        let found = await LinkReader.run(downloader, ["--ignore-config", "--no-warnings", "--dump-single-json", "--flat-playlist", "--playlist-items", "1:3", "--",
                                                      search + "#albums"], seconds: 40)
        guard found.status == 0, let page = try? JSONDecoder().decode(Page.self, from: found.output) else { return nil }
        let albums = (page.entries ?? []).compactMap(\.url).filter { $0.contains("/browse/MPREb_") }
        let songs = plan.songs.map { (title: $0.tags.title, duration: $0.duration) }
        let pages = await withTaskGroup(of: (Int, [AlbumNames.Candidate]).self) { group in
            for (index, album) in albums.enumerated() {
                group.addTask {
                    let read = await LinkReader.run(downloader, ["--ignore-config", "--no-warnings", "--dump-single-json", "--flat-playlist", "--", album], seconds: 40)
                    guard read.status == 0, let page = try? JSONDecoder().decode(Page.self, from: read.output) else { return (index, []) }
                    return (index, (page.entries ?? []).compactMap { entry in
                        guard let url = entry.url, let title = entry.title else { return nil }
                        return AlbumNames.Candidate(title: title, channel: entry.uploader ?? entry.channel, duration: entry.duration, link: url)
                    })
                }
            }
            var pages: [Int: [AlbumNames.Candidate]] = [:]
            for await (index, entries) in group { pages[index] = entries }
            return pages
        }
        // The search's order, so the album that YouTube Music ranks first wins over an edition that matches as well.
        for index in albums.indices {
            if let entries = pages[index], let matched = AlbumNames.matchAlbum(songs, to: entries) { return matched }
        }
        return nil
    }

    /// The page of a song that the album on YouTube Music doesn't have: the YouTube video whose title has the song's
    /// title and whose length is within a few seconds of Spotify's.
    static func search(_ song: AlbumPlan.Song, downloader: URL) async -> String? {
        let artist = LyricsFinder.firstArtistName(song.tags.artist ?? song.tags.albumArtist)
        let title = LyricsFinder.clean(song.tags.title, artist: artist).title
        let result = await LinkReader.run(downloader, ["--ignore-config", "--no-warnings", "--dump-single-json", "--flat-playlist", "--",
                                                       "ytsearch8:\(artist) \(title.isEmpty ? song.tags.title : title)"], seconds: 40)
        guard result.status == 0, let page = try? JSONDecoder().decode(Page.self, from: result.output) else { return nil }
        let candidates = (page.entries ?? []).compactMap { entry -> AlbumNames.Candidate? in
            guard let url = entry.url, let title = entry.title else { return nil }
            return AlbumNames.Candidate(title: title, channel: entry.uploader ?? entry.channel, duration: entry.duration, link: url)
        }
        return AlbumNames.pick(candidates, title: song.tags.title, artist: song.tags.artist, duration: song.duration)?.link
    }

    /// The first cover that loads, square and as JPEG.
    static func cover(_ addresses: [String]) async -> Data? {
        for address in addresses {
            guard let url = URL(string: address), url.scheme == "https",
                  let (data, response) = try? await quickSession.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200, data.count < 15_000_000,
                  let jpeg = AlbumNames.coverJPEG(data)
            else { continue }
            return jpeg
        }
        return nil
    }
}

extension LyricsFinder {
    /// The first of the artists of a song, as Spotify and YouTube join them: `Daft Punk, Pharrell Williams`.
    static func firstArtistName(_ artists: String) -> String {
        let cut = [",", " & ", " feat", " ft.", " x "].compactMap { artists.range(of: $0, options: .caseInsensitive)?.lowerBound }.min()
        return (cut.map { String(artists[..<$0]) } ?? artists).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: Downloading a song

enum AlbumDownload {
    /// What yt-dlp says about a song's page before it downloads it.
    struct Info: Codable {
        var release_year: Int?
        var release_date: String?
        var upload_date: String?
        var duration: Double?

        var dates: PageDates { PageDates(releaseYear: release_year, releaseDate: release_date, uploadDate: upload_date) }
    }

    private static let progressTag = "muskey-progress ", infoTag = "muskey-info ", fileTag = "muskey-file "

    /// Downloads the audio of a page into `folder` as `name` with yt-dlp: M4A when the site has it, which is kept as
    /// it is, and with ffmpeg any other audio converted to M4A. The link comes after `--`, so it can't pass options.
    static func run(_ link: String, into folder: URL, name: String, downloader: URL, stopped: @escaping @Sendable () -> Bool = { false },
                    progress: @escaping @Sendable (Double) -> Void) async -> (file: URL, info: Info?, error: String)? {
        // Without `--no-part`, a song that stops downloading stays as a `.part` file, which yt-dlp continues from the
        // next time, and a file under the song's own name is always whole.
        var arguments = ["--ignore-config", "--no-warnings", "--no-playlist", "--no-mtime", "--continue",
                         "-o", folder.appending(path: "\(name).%(ext)s").path,
                         "--progress", "--newline", "--progress-template",
                         "download:\(progressTag)%(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s",
                         "--print", "before_dl:\(infoTag)%(.{release_year,release_date,upload_date,duration})j",
                         "--print", "after_move:\(fileTag)%(filepath)s"]
        if let ffmpeg = Downloader.ffmpeg {
            arguments += ["--ffmpeg-location", ffmpeg, "-f", "ba[ext=m4a]/ba/b", "-x", "--audio-format", "m4a"]
        } else {
            arguments += ["-f", "ba[ext=m4a]/ba[ext=mp3]/b[ext=mp4]"]
        }
        arguments += ["--", link]
        let lines = await Lines.run(downloader, arguments, seconds: 1200, quiet: 180, stopped: stopped) { line in
            guard line.hasPrefix(progressTag) else { return }
            let numbers = line.dropFirst(progressTag.count).split(separator: " ").map { Double($0) }
            let total = numbers.count == 3 ? numbers[1] ?? numbers[2] : nil
            if let done = numbers.first ?? nil, let total, total > 0 { progress(min(1, done / total)) }
        }
        let info = lines.output.last { $0.hasPrefix(infoTag) }.flatMap { try? JSONDecoder().decode(Info.self, from: Data($0.dropFirst(infoTag.count).utf8)) }
        // yt-dlp prints the file's path only once the file is in place, so a run that ended without a status but printed
        // it downloaded the song.
        guard lines.status == 0 || lines.status == Process.unknownExit, let path = lines.output.last(where: { $0.hasPrefix(fileTag) })?.dropFirst(fileTag.count),
              FileManager.default.fileExists(atPath: String(path))
        else { return nil }
        return (URL(fileURLWithPath: String(path)), info, lines.error)
    }

    /// The title and artist of each song file in `folder` and the folders inside it, read from their tags.
    static func songs(in folder: URL) async -> [(title: String, artist: String?, file: URL?)] {
        let audio: Set<String> = ["m4a", "mp3", "aac", "flac", "wav", "aif", "aiff", "alac", "opus", "ogg"]
        let files = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? [])
            .filter { audio.contains($0.pathExtension.lowercased()) }
        var songs: [(String, String?, URL?)] = []
        for file in files.prefix(2000) {
            let common = (try? await AVURLAsset(url: file).load(.commonMetadata)) ?? []
            func string(_ key: AVMetadataKey) async -> String? {
                guard let item = AVMetadataItem.metadataItems(from: common, withKey: key, keySpace: .common).first else { return nil }
                return try? await item.load(.stringValue)
            }
            let title = await string(.commonKeyTitle) ?? SongName.title(file.deletingPathExtension().lastPathComponent)
            songs.append((title, await string(.commonKeyArtist), file))
        }
        return songs
    }
}

/// Runs a program and hands each line that it prints to `line` as it comes, for its progress. A run that prints
/// nothing for `quiet` seconds, or that takes longer than `seconds`, is ended, and so is a run once `stopped` is true.
enum Lines {
    static func run(_ program: URL, _ arguments: [String], seconds: Double, quiet: Double, stopped: @escaping @Sendable () -> Bool = { false },
                    line: @escaping @Sendable (String) -> Void) async -> (status: Int32, output: [String], error: String) {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = program
            process.arguments = arguments
            process.environment = Downloader.environment
            process.standardInput = FileHandle.nullDevice
            let output = Pipe(), errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            let last = OSAllocatedUnfairLock(initialState: Date())
            // Set once the output ends, so the watch below stops and never signals a process ID that is used again.
            let ended = OSAllocatedUnfairLock(initialState: false)
            do { try process.run() } catch { return continuation.resume(returning: (-1, [], "the program didn't start")) }
            // The errors are read on their own, since a full pipe of errors would stop the program before it ends.
            let errorsRead = DispatchGroup()
            var errorText = ""
            errorsRead.enter()
            DispatchQueue.global().async {
                let data = errors.fileHandleForReading.readDataToEndOfFile()
                errorText = String(decoding: data.suffix(8000), as: UTF8.self)
                errorsRead.leave()
            }
            DispatchQueue.global().async {
                let handle = output.fileHandleForReading
                var pending = Data()
                var kept: [String] = []
                func take(_ text: String) {
                    if !text.hasPrefix("muskey-progress ") { kept.append(text) }
                    line(text)
                }
                while true {
                    let data = handle.availableData
                    if data.isEmpty { break }
                    last.withLock { $0 = Date() }
                    pending.append(data)
                    while let end = pending.firstIndex(of: 0x0A) {
                        take(String(decoding: pending[pending.startIndex ..< end], as: UTF8.self))
                        pending.removeSubrange(pending.startIndex ... end)
                    }
                }
                if !pending.isEmpty { take(String(decoding: pending, as: UTF8.self)) }
                errorsRead.wait()
                ended.withLock { $0 = true }
                let status = process.waitForExit()
                if status == Process.unknownExit { log.error("\(program.lastPathComponent, privacy: .public) ended without a status, so its output decides") }
                let error = errorText.split(separator: "\n").last { $0.hasPrefix("ERROR") }.map(String.init) ?? ""
                continuation.resume(returning: (status, kept, error))
            }
            let started = Date()
            func watch() {
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    guard process.isRunning, !ended.withLock({ $0 }) else { return }
                    if stopped() {
                        process.terminate()
                        return
                    }
                    if Date().timeIntervalSince(last.withLock { $0 }) > quiet || Date().timeIntervalSince(started) > seconds {
                        log.error("yt-dlp stopped answering, ending it")
                        process.terminate()
                        return
                    }
                    watch()
                }
            }
            watch()
        }
    }
}

// MARK: Adding

/// An album that is being added, or that was. Read and changed on the main thread only.
final class AlbumJob: @unchecked Sendable {
    let id = String(UUID().uuidString.prefix(8)).lowercased()
    let link: String
    /// Started from the iPhone with Hide HUD for phone actions on, or a sync of a playlist album that started on its
    /// own: the Mac shows no pill for it. A sync that finds songs to download shows them, unless the Playlist downloads
    /// notice is off.
    var quiet: Bool
    /// The folder that `muskey --add -o` names, which the album goes into instead of the synced folder. Its songs are
    /// checked only against the songs already in that folder.
    let into: URL?
    /// `into` is one of the music folders in Settings > Library, where the link hotkey adds albums on a Mac without a synced
    /// folder, so the album's songs are checked against every song of those folders, as they are for the synced folder.
    let library: Bool
    /// Added from the Mac, with Open URL's Add Album or the link hotkey: the tag sheet shows its songs while they
    /// download, for their tags to be fixed and saved.
    let review: Bool
    fileprivate(set) var status: AlbumStatus
    /// The album's folder, for Show in Finder.
    fileprivate(set) var folder: URL?
    /// False while the album waits for the one before it.
    fileprivate(set) var started = false
    /// The album's page, once it is read: the titles, numbers and links of its songs.
    fileprivate(set) var plan: AlbumPlan?
    /// The file written for each song of `plan`, by its index.
    fileprivate(set) var files: [Int: URL] = [:]
    /// The pictures of the videos of a playlist's songs, by the song's index, read while the songs download.
    fileprivate var pictures: [Int: Data] = [:]
    /// Ctrl-C in `muskey --add`: the songs that download stop, no new song starts downloading, and nothing more is
    /// written.
    fileprivate(set) var cancelled = false
    /// Set with `cancelled`, for the threads that watch yt-dlp.
    let stop = StopFlag()
    /// Keep or Delete, from the ✕ of the album's pill, the Downloads view, the iPhone or the web remote. Nil for a
    /// stop that the next add of the album goes on from.
    fileprivate(set) var ending: AlbumEnd?
    /// The songs that had finished downloading when Keep was pressed, which Keep writes into the album.
    fileprivate(set) var keeping: Set<Int> = []
    /// When the add was stopped, after which the songs that still download are waited for only a few seconds.
    fileprivate(set) var stoppedAt: Date?
    /// Where the songs go and how they are named, with the album's cover and year once they are known, for a retry of
    /// the songs that failed.
    fileprivate var context: AlbumContext?
    /// The songs while they download, which a retry puts the songs that failed back into.
    fileprivate var running: AlbumRun?
    /// Songs that Retry asked for while the add wrote the others, which download once those are written.
    fileprivate var retryLater: [Int] = []
    /// Retries of the add after it ended. The tag sheet of the album isn't made again for one.
    fileprivate(set) var retries = 0
    /// The songs that the add wrote before a retry of it, which Delete during the retry leaves in the album.
    fileprivate var earlier: Set<Int> = []

    /// A sync of a playlist album, which adds only the songs that the album lacks. Nil for every other add.
    let sync: AlbumSyncPlan?
    /// The songs of the whole playlist, for a sync, before the ones that the album has were left out.
    fileprivate(set) var listed: Int?
    fileprivate var syncReported = false

    init(link: String, quiet: Bool, into: URL? = nil, library: Bool = false, review: Bool = false, sync: AlbumSyncPlan? = nil) {
        self.link = link
        self.quiet = quiet
        self.into = into
        self.library = library
        self.review = review
        self.sync = sync
        status = AlbumStatus(id: id, link: link)
    }
}

/// Where the songs of an add go and how they are named, and the album's cover and year once they are known. A retry
/// of the songs that failed writes them with the same.
private struct AlbumContext {
    let folder: URL
    let names: [String]
    let albumFolder: String
    let synced: Bool
    let work: URL
    let downloader: URL
    let discs: Int
    let kind: AlbumNames.LinkKind?
    var year: Int?
    var art: Data?
    /// The next song written carries `art`, which is the playlist's own picture.
    var ownCover = false
}

/// Add Album: downloads every song of an album or a playlist from a link into the synced folder, in the layout of
/// the albums already there (`Artist/Album/01 Title.m4a`), with the album's tags and cover, so the folder sync carries
/// it to the iPhone like any other album. Songs that the library has already are left out. Without a synced folder,
/// the album goes into the Downloads folder. One album is added at a time, and a few of its songs download at once.
@MainActor final class AlbumAdder {
    static let shared = AlbumAdder()

    /// Every change of a job, for the pill at the top right of the screen.
    var onChange: (AlbumJob) -> Void = { _ in }
    /// The songs of an album were written, before the job ends.
    var onWritten: (AlbumJob) -> Void = { _ in }
    /// The songs that the library has, which an album's songs are checked against.
    var librarySongs: () async -> [(title: String, artist: String?, file: URL?)] = { await AlbumAdder.macLibrary() }
    /// The folder that albums go into, or nil for the Downloads folder.
    var destination: () -> URL? = {
        guard let folder = WebSync.folder, (try? folder.checkResourceIsReachable()) == true else { return nil }
        return folder
    }

    var downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    /// Songs of an album that download at once.
    static let parallel = 3

    private var jobs: [String: AlbumJob] = [:]
    private var last: Task<Void, Never>?

    func job(_ id: String) -> AlbumJob? { jobs[id] }

    /// An add of a link that wrote its album into the synced folder, while Muskey runs.
    func added(_ link: String) -> AlbumStatus? {
        jobs.values.first { $0.status.link == link && $0.status.done && $0.status.error == nil && $0.status.synced && $0.status.folder != nil }?.status
    }

    /// The files that the adds wrote, by the page of each song, while Muskey runs.
    private var written: [String: URL] = [:]

    /// The file that an add wrote for the song of a page, so a Play all of the list after it was added plays the
    /// album's songs instead of downloading them again.
    func writtenFile(for page: String) -> URL? {
        guard let file = written[Self.pageKey(page)], FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file
    }

    /// A YouTube page by its video, which the playlist and the watch page name in different addresses.
    static func pageKey(_ page: String) -> String {
        URLComponents(string: page)?.queryItems?.first { $0.name == "v" }?.value ?? page
    }

    /// An album is being added, so the next one waits for it.
    var busy: Bool { jobs.values.contains { $0.started && !$0.status.done } }

    /// Adds the album of a link after the albums that are being added already, into the synced folder or into
    /// `folder`, which is a folder of the library with `library`. A link that is being added into the same place gives
    /// the job that adds it.
    @discardableResult
    func add(_ link: String, quiet: Bool = false, into folder: URL? = nil, library: Bool = false, review: Bool = false, sync: AlbumSyncPlan? = nil) -> AlbumJob {
        if let running = jobs.values.first(where: { $0.link == link && $0.into == folder && !$0.status.done && !$0.cancelled }) { return running }
        let job = AlbumJob(link: link, quiet: quiet, into: folder, library: library, review: review, sync: sync)
        // An album that was added is asked about for a while after, by a phone that was in the background.
        jobs = jobs.filter { Date().timeIntervalSince(finished[$0.key] ?? Date()) < 3600 }
        jobs[job.id] = job
        // A new add of a link that failed before starts without that failure.
        Self.save(job) {
            $0.failed = nil
            $0.error = nil
        }
        let previous = last
        last = Task { @MainActor in
            await previous?.value
            await self.run(job)
        }
        onChange(job)
        return job
    }

    private var finished: [String: Date] = [:]

    /// Stops adding an album: the songs that download stop, no other song starts, and nothing more is written into the
    /// album's folder.
    func cancel(_ id: String) {
        guard let job = jobs[id], !job.status.done else { return }
        job.cancelled = true
        job.stoppedAt = Date()
        job.stop.set()
        log.info("adding an album was stopped")
    }

    /// Keep or Delete: the songs that download stop and no other song starts. Keep writes the songs that had finished
    /// into the album, where a finished add writes them, with the tags that they would have had. Delete deletes every
    /// song that the add downloaded or wrote, with its work folder. Before any song finished, there is nothing to keep
    /// and the add is deleted.
    func finish(_ id: String, keep: Bool) {
        guard let job = jobs[id], !job.status.done, job.ending == nil else { return }
        let finished = Set((job.status.tracks ?? []).indices.filter { job.status.tracks?[$0].state == .done })
        job.ending = keep && !finished.isEmpty ? .kept : .deleted
        job.keeping = finished
        job.cancelled = true
        job.stoppedAt = Date()
        job.stop.set()
        log.notice("adding an album is stopping with \(job.ending == .kept ? "Keep, \(finished.count) songs to keep" : "Delete", privacy: .public)")
        onChange(job)
        // An album that waits for the one before it ends at once, rather than when its turn comes.
        if !job.started {
            job.started = true
            halt(job)
        }
    }

    private func update(_ job: AlbumJob, _ change: (inout AlbumStatus) -> Void) {
        change(&job.status)
        onChange(job)
        if job.sync != nil, job.status.done, !job.syncReported {
            job.syncReported = true
            PlaylistSyncer.shared.ended(job)
        }
    }

    private func end(_ job: AlbumJob, error: String? = nil) {
        if let error {
            log.error("adding an album failed: \(error, privacy: .public)")
            Self.save(job) {
                $0.failed = job.status.failed
                $0.error = error
            }
        }
        finished[job.id] = Date()
        update(job) {
            $0.done = true
            $0.error = error
            $0.progress = error == nil ? 1 : $0.progress
        }
    }

    /// Ends an album that was stopped before every song was tried: the songs that downloaded wait again with what
    /// they have on disk, which the next add of the album goes on from.
    private func stop(_ job: AlbumJob) {
        log.info("adding an album stopped")
        Self.unsave(job)
        finished[job.id] = Date()
        update(job) {
            $0.stop()
            $0.error = "Stopped"
        }
    }

    /// An add that stopped before the songs were written: Ctrl-C leaves it to go on from later, Delete takes back what
    /// it made, and Keep, which had nothing written, ends it.
    private func halt(_ job: AlbumJob) {
        switch job.ending {
        case nil: stop(job)
        case .deleted: discard(job)
        case .kept: kept(job)
        }
    }

    /// Delete: the songs written into the album, the downloads in the work folder and the folders that this left
    /// empty go. Songs that the library had before are never touched, and neither are the songs that the add wrote
    /// before a retry of it.
    private func discard(_ job: AlbumJob) {
        let fm = FileManager.default
        let files = job.files.filter { !job.earlier.contains($0.key) }.map(\.value)
        var deleted = 0
        for file in files where (try? fm.removeItem(at: file)) != nil { deleted += 1 }
        written = written.filter { !files.contains($0.value) }
        job.files = job.files.filter { job.earlier.contains($0.key) }
        let work = Self.workFolder(for: job)
        let parts = (try? fm.contentsOfDirectory(atPath: work.path))?.filter { $0 != Self.savedName }.count ?? 0
        try? fm.removeItem(at: work)
        if let folder = job.folder, Self.removeIfEmpty(folder) {
            let parent = folder.deletingLastPathComponent().standardizedFileURL
            let roots = [downloads, job.into, destination()].compactMap { $0?.standardizedFileURL.path }
            if !roots.contains(parent.path) { _ = Self.removeIfEmpty(parent) }
        }
        log.notice("adding an album was stopped with Delete: kept the \(job.files.count) songs written before a retry, deleted \(deleted) songs written into the album and \(parts) files of its downloads")
        finished[job.id] = Date()
        update(job) { $0.delete(keeping: job.earlier) }
    }

    /// Keep: the songs that were written stay as ordinary songs of the album. The parts of the songs that didn't
    /// finish stay in the work folder for a later add of the same album, as after a stop, until a week passes.
    private func kept(_ job: AlbumJob) {
        Self.unsave(job)
        log.notice("adding an album was stopped with Keep: kept \(job.files.count) songs, deleted nothing, the parts of the others stay for a later add")
        finished[job.id] = Date()
        update(job) { $0.keep(written: Set(job.files.keys)) }
    }

    /// Waits for the workers to download every song. Once the add is stopped, a run of yt-dlp that doesn't end is
    /// waited for only a few seconds, so Keep, Delete and Ctrl-C always end the add.
    private static func wait(for workers: [Task<Void, Never>], of job: AlbumJob) async {
        let once = Once()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                for worker in workers { await worker.value }
                if once.claim() { continuation.resume() }
            }
            Task { @MainActor in
                while !once.claimed {
                    try? await Task.sleep(for: .seconds(1))
                    guard let stopped = job.stoppedAt, Date().timeIntervalSince(stopped) > 10, once.claim() else { continue }
                    log.error("adding an album was stopped and a song still downloads after 10 s, ending it without that song")
                    continuation.resume()
                }
            }
        }
    }

    /// Lets only the first of a few tasks go on.
    @MainActor private final class Once {
        private(set) var claimed = false
        func claim() -> Bool {
            guard !claimed else { return false }
            claimed = true
            return true
        }
    }

    /// Removes a folder that holds nothing but Finder's `.DS_Store`.
    private static func removeIfEmpty(_ folder: URL) -> Bool {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path), names.allSatisfy({ $0 == ".DS_Store" }) else { return false }
        return (try? fm.removeItem(at: folder)) != nil
    }

    /// The folder that an album's songs download into before they are written into the album: one for each link and
    /// destination, kept when the add stops or fails, so the next add of the same album takes the songs that are
    /// whole from there and continues the ones that aren't.
    static func workFolder(for job: AlbumJob) -> URL { workFolder(link: job.link, into: job.into) }

    static func workFolder(link: String, into: URL?) -> URL {
        let key = link + "|" + (into?.path ?? "")
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return works.appending(path: hash)
    }

    static var works: URL {
        testWorks ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey/Albums")
    }

    /// The work folders of the self-tests, which leave the real ones alone.
    static var testWorks: URL?

    // MARK: Saved adds

    /// What an add keeps in its work folder, for the Downloads view to offer Retry after Muskey quits: the link and the
    /// place that Retry adds again, and how the add ended. Keep, Delete, Ctrl-C and a finished add remove it, and the
    /// ✕ of the add's row in the Downloads view.
    struct Saved: Codable, Equatable {
        var link: String
        var into: String?
        var library = false
        var review = false
        var title: String?
        var total = 0
        /// Set once the add ended with songs that failed or before any song; nil while it runs, and for an add that
        /// Muskey quit during.
        var error: String?
        var failed: Int?

        var intoURL: URL? { into.map { URL(fileURLWithPath: $0, isDirectory: true) } }
    }

    static let savedName = "add.json"

    private static func save(_ job: AlbumJob, _ change: (inout Saved) -> Void = { _ in }) {
        let work = workFolder(for: job)
        let file = work.appending(path: savedName)
        var saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
            ?? Saved(link: job.link)
        saved.into = job.into?.path
        saved.library = job.library
        saved.review = job.review
        change(&saved)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: file, options: .atomic) }
    }

    private static func saved(_ job: AlbumJob) -> Saved? {
        (try? Data(contentsOf: workFolder(for: job).appending(path: savedName))).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
    }

    private static func unsave(_ job: AlbumJob) {
        try? FileManager.default.removeItem(at: workFolder(for: job).appending(path: savedName))
    }

    /// The ✕ of an add's row in the Downloads view: the row stays away after a restart. The parts that downloaded stay
    /// for a later add of the same album, until a week passes.
    static func forgetSaved(link: String, into: URL?) {
        forgetSaved(in: workFolder(link: link, into: into))
    }

    static func forgetSaved(in folder: URL) {
        try? FileManager.default.removeItem(at: folder.appending(path: savedName))
    }

    /// The adds that didn't finish before Muskey quit, and the ones that ended with songs that failed, with the songs
    /// that each one has downloaded.
    static func savedAdds() -> [(folder: URL, saved: Saved, downloaded: Int)] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: works, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appending(path: savedName)),
                  let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
            let downloaded = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".done.json") }.count
            return (folder, saved, downloaded)
        }
        .sorted { modified($0.folder) > modified($1.folder) }
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    /// Removes the work folders of albums that nobody added again for a week.
    private static func clearOldWork(except kept: URL) {
        let fm = FileManager.default
        let old = Date().addingTimeInterval(-7 * 24 * 3600)
        for folder in (try? fm.contentsOfDirectory(at: works, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where folder != kept {
            let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < old { try? fm.removeItem(at: folder) }
        }
    }

    private func run(_ job: AlbumJob) async {
        // An album that was deleted while it waited for its turn.
        guard !job.status.done else { return }
        let started = Date()
        job.started = true
        update(job) { _ in }
        guard !job.cancelled else { return halt(job) }
        guard let downloader = Downloader.find() else { return end(job, error: "Adding an album needs yt-dlp. Install it from the HUD with Open URL") }
        var plan: AlbumPlan
        do {
            // A synced playlist is listed whole, since the songs added to it come at its end.
            plan = try await AlbumReader.plan(for: job.link, downloader: downloader, limit: job.sync == nil ? LinkParse.maxEntries : 5000)
        } catch {
            return end(job, error: error.localizedDescription)
        }
        guard !job.cancelled else { return halt(job) }
        if let sync = job.sync {
            job.listed = plan.songs.count
            plan = sync.apply(to: plan)
            log.info("a synced playlist has \(plan.songs.count) songs that the album lacks")
            if !plan.songs.isEmpty, job.quiet, sync.notice, Preferences.shared.playlistNotice { job.quiet = false }
            guard !plan.songs.isEmpty else {
                job.plan = plan
                update(job) {
                    $0.title = plan.title
                    $0.artist = plan.artist
                    $0.folder = sync.relative
                    $0.synced = true
                    $0.list([])
                }
                return end(job)
            }
        }
        // The language model names the songs of a playlist, whose videos name them in any way, before they are matched
        // with the library and their files are named. An add that goes on from one that stopped after naming its songs
        // takes only the answers kept then, so the songs that it wrote are found again under the same names.
        if plan.songs.contains(where: { $0.video != nil }) {
            let resumed = job.sync == nil && Self.saved(job)?.title != nil
            plan = await AlbumReader.named(plan, keepingArtist: job.sync != nil, asking: !resumed)
            guard !job.cancelled else { return halt(job) }
        }
        job.plan = plan
        Self.save(job) {
            $0.title = plan.title
            $0.total = plan.songs.count
        }
        let root = job.into ?? destination()
        let folder: URL
        if let sync = job.sync {
            folder = sync.folder
        } else if let root {
            folder = root.appending(path: AlbumNames.folder(albumArtist: plan.artist, album: plan.title))
        } else {
            folder = downloads.appending(path: AlbumNames.downloadsFolder(albumArtist: plan.artist, album: plan.title))
        }
        job.folder = folder
        update(job) {
            $0.title = plan.title
            $0.artist = plan.artist
            $0.total = plan.songs.count
            $0.synced = root != nil && job.into == nil
            $0.folder = job.sync?.relative ?? (root != nil ? AlbumNames.folder(albumArtist: plan.artist, album: plan.title) : folder.lastPathComponent)
            $0.progress = 0
        }
        log.info("adding an album of \(plan.songs.count) songs into \(root != nil ? "the synced folder" : "Downloads", privacy: .public)")

        // Songs that the library has, and songs of the same artist in the folder that the album goes into.
        let artistFolder = (root ?? downloads).appending(path: AlbumNames.safeName(plan.artist))
        var library = job.into == nil || job.library ? await librarySongs() : []
        if root != nil { library += await AlbumDownload.songs(in: artistFolder) } else { library += await AlbumDownload.songs(in: folder) }
        // The album's songs come first, or a song that the library has in another album too would be written into this one
        // each time that it is added.
        let own = await Task.detached { [files = library.map(\.file)] in files.map { $0.map { AlbumNames.isFile($0, in: folder) } ?? false } }.value
        library = zip(library, own).filter(\.1).map(\.0) + zip(library, own).filter { !$0.1 }.map(\.0)
        let owned = own.count { $0 }
        // The titles of a large library take seconds to clean up, which would stop the HUD if they ran on the main thread.
        let titles = plan.songs.map { (title: $0.tags.title, artist: $0.tags.artist) }
        let libraryNames = library.map { (title: $0.title, artist: $0.artist) }
        let matches = await Task.detached(priority: .userInitiated) { [libraryNames] in
            let known = AlbumNames.Known(libraryNames)
            return titles.indices.map { known.match(titles[$0]) }
        }.value
        let pending = titles.indices.filter { matches[$0] == nil }
        // The songs that the library has outside this album get a clone of the library's copy in the album.
        var clones: [Int: URL] = [:]
        for index in titles.indices {
            guard let match = matches[index], match >= owned, let file = library[match].file else { continue }
            clones[index] = file
        }
        guard !job.cancelled else { return halt(job) }
        let skipped = plan.songs.count - pending.count
        let left = Set(pending)
        update(job) { $0.list(plan.songs.map { ($0.tags.title, $0.link) }, skipped: Set(plan.songs.indices).subtracting(left)) }

        async let cover = AlbumReader.cover(plan.covers)
        let work = Self.workFolder(for: job)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        Self.clearOldWork(except: work)

        // Each song's name in the album, known before it downloads, so the iPhone knows where each one lands.
        let discs = Set(plan.songs.map(\.tags.disc)).count
        let names = plan.songs.map { song in
            AlbumNames.fileName(title: song.tags.title, track: song.tags.track, disc: song.tags.disc, discs: max(song.tags.discs, discs))
        }
        let albumFolder = AlbumNames.folder(albumArtist: plan.artist, album: plan.title)
        let synced = root != nil && job.into == nil
        var context = AlbumContext(folder: folder, names: names, albumFolder: albumFolder, synced: synced, work: work, downloader: downloader,
                                   discs: discs, kind: AlbumNames.kind(of: job.link))
        job.context = context
        let fetched = await download(pending, of: job, plan: plan, context: context)
        // Keep goes on to write the songs that had finished, and only those.
        if job.cancelled, job.ending != .kept { return halt(job) }

        // The year of the album, the same for every song, once the pages are all known: Noiseblend's for an album that
        // it knows, else the year that most pages say their songs came out in, else the year that most of them were
        // uploaded in. The songs of a playlist that isn't an album keep the year of their own page.
        // Keep writes only the songs that had finished when it was pressed.
        let downloaded = job.ending == .kept ? fetched.filter { job.keeping.contains($0.key) } : fetched
        let kind = context.kind
        var year: Int?
        if kind != .youtubePlaylist, OnlineLinks.allowed {
            year = await NoiseblendMatch.shared.releaseYear(album: plan.title, artist: LyricsFinder.firstArtistName(plan.artist))
        }
        if year == nil, kind != .youtubePlaylist { year = AlbumNames.albumYear(downloaded.values.map { $0.info?.dates }) }
        var art = await cover
        // A song added to a synced album takes the cover of its songs when its video has none.
        if job.sync != nil, let first = AlbumNames.songFiles(in: folder).first { art = await TagEdit.cover(of: first) ?? art }
        context.year = year
        context.art = art
        // The songs of a playlist carry the pictures of their videos. A picture of the playlist's own goes on the first
        // song written, marked as the one that the album shows.
        context.ownCover = plan.ownCover && job.sync == nil && art != nil && AlbumNames.songFiles(in: folder).isEmpty
        job.context = context
        guard let (added, duplicates) = await write(downloaded, of: job, plan: plan, context: context) else { return }
        if !job.cancelled { await clone(clones, of: job, plan: plan, context: context) }
        let summary = String(format: "added an album in %.1f s: %d songs added, %d in the library already, %d failed, cover %@", Date().timeIntervalSince(started),
                             added, skipped + duplicates, job.status.failed, art.map { "\($0.count) bytes" } ?? "missing")
        await finish(job, context: context, summary: summary)
    }

    /// Downloads songs of the album, a few at once, into its work folder: the songs that downloaded, by their place in
    /// the album.
    private func download(_ indices: [Int], of job: AlbumJob, plan: AlbumPlan, context: AlbumContext) async -> [Int: (file: URL, info: AlbumDownload.Info?)] {
        let state = AlbumRun(pending: indices, job: job)
        let names = context.names, albumFolder = context.albumFolder, synced = context.synced
        // A song whose run of yt-dlp ended after the add ended changes nothing.
        state.onStart = { [weak self] index in if !job.status.done { self?.update(job) { $0.downloading(index) } } }
        state.onPart = { [weak self] index, part in if !job.status.done { self?.update(job) { $0.downloading(index, part: part) } } }
        state.onDone = { [weak self] index in if !job.status.done { self?.update(job) { $0.finished(index, file: synced ? albumFolder + "/" + names[index] : nil) } } }
        state.onFail = { [weak self] index in if !job.status.done { self?.update(job) { $0.failed(index) } } }
        let workers = (0 ..< min(Self.parallel, max(1, indices.count))).map { _ in
            Task { @MainActor in
                while let index = state.next() { await state.download(index, of: plan, into: context.work, downloader: context.downloader) }
                state.workers -= 1
            }
        }
        state.workers = workers.count
        job.running = state
        await Self.wait(for: workers, of: job)
        job.running = nil
        return state.downloaded
    }

    /// Writes the songs that downloaded into the album, with the album's tags and cover: the songs added, and the songs
    /// that the library had under another name. Nil when the add was stopped while it wrote.
    private func write(_ downloaded: [Int: (file: URL, info: AlbumDownload.Info?)], of job: AlbumJob, plan: AlbumPlan,
                       context: AlbumContext) async -> (added: Int, duplicates: Int)? {
        var context = context
        var added = 0, duplicates = 0
        for index in downloaded.keys.sorted() {
            if job.cancelled, job.ending != .kept {
                halt(job)
                return nil
            }
            guard let (file, info) = downloaded[index] else { continue }
            var tags = plan.songs[index].tags
            tags.year = context.kind == .youtubePlaylist ? info?.dates.year : context.year
            tags.discs = max(tags.discs, context.discs)
            tags.links = SourceLinks.Pair(song: plan.songs[index].page ?? plan.songs[index].link, album: job.link)
            // A song that the library has under another name, as the same file or the same recording, gets a clone of the
            // library's copy in the album. A song that an earlier song of this list wrote keeps that one.
            if job.into == nil || job.library, let copy = await DuplicateFinder.libraryCopy(of: file, also: Array(job.files.values), first: context.folder) {
                let inAlbum = AlbumNames.isFile(copy, in: context.folder)
                let cover = inAlbum ? nil : await cover(of: index, tags: &tags, copy: copy, job: job, context: context)
                let target = inAlbum ? nil : await AlbumNames.clone(copy, tags: tags, cover: cover, to: context.folder.appending(path: context.names[index]))
                if target != nil { context.ownCover = false }
                if inAlbum || target != nil {
                    log.info("song \(index + 1) of the album is in the library already as \(copy.lastPathComponent, privacy: .public)")
                    duplicates += 1
                    if let page = plan.songs[index].link { written[Self.pageKey(page)] = target ?? copy }
                    AlbumRun.forget(index, in: context.work)
                    if let target {
                        job.files[index] = target
                        update(job) { $0.cloned(index, file: context.synced ? context.albumFolder + "/" + target.lastPathComponent : nil) }
                    } else {
                        update(job) { $0.inLibrary(index) }
                    }
                    continue
                }
                // A copy whose tags can't be written leaves the downloaded song to be written as a song of its own.
            }
            let cover = await cover(of: index, tags: &tags, copy: nil, job: job, context: context)
            if let target = await AlbumNames.write(file, tags: tags, cover: cover, to: context.folder.appending(path: context.names[index])) {
                context.ownCover = false
                added += 1
                job.files[index] = target
                if let page = plan.songs[index].link { written[Self.pageKey(page)] = target }
                AlbumRun.forget(index, in: context.work)
            } else {
                update(job) { $0.failed(index) }
            }
        }
        return (added, duplicates)
    }

    /// The cover that a song of the album carries: the album's, or for a playlist the picture of the song's video. A
    /// `copy` in the library keeps its cover, which is nil here.
    private func cover(of index: Int, tags: inout AlbumTags, copy: URL?, job: AlbumJob, context: AlbumContext) async -> Data? {
        guard context.kind == .youtubePlaylist else { return context.art }
        if context.ownCover {
            tags.albumCover = true
            return context.art
        }
        if let copy, let old = try? await TagEdit.read(copy), old.hasCover { return nil }
        if let picture = job.pictures[index] { return picture }
        return await AlbumReader.cover(AlbumNames.videoCovers(of: job.plan?.songs[index].link)) ?? context.art
    }

    /// Writes the songs that the library has outside the album into it, each as a clone of the library's copy with the
    /// album's tags. A song whose copy can't take the album's tags stays out, as before.
    private func clone(_ clones: [Int: URL], of job: AlbumJob, plan: AlbumPlan, context: AlbumContext) async {
        var context = context
        context.ownCover = context.ownCover && AlbumNames.songFiles(in: context.folder).isEmpty
        let videos = clones.isEmpty ? [] : await AlbumNames.videos(in: context.folder)
        for (index, copy) in clones.sorted(by: { $0.key < $1.key }) {
            guard !job.cancelled else { return }
            if let id = PlaylistFeed.videoID(of: plan.songs[index].link), videos.contains(id) { continue }
            if AlbumNames.hasClone(of: copy, in: context.folder) { continue }
            var tags = plan.songs[index].tags
            tags.year = context.kind == .youtubePlaylist ? nil : context.year
            tags.discs = max(tags.discs, context.discs)
            tags.links = SourceLinks.Pair(song: plan.songs[index].page ?? plan.songs[index].link, album: job.link)
            let cover = await cover(of: index, tags: &tags, copy: copy, job: job, context: context)
            guard let target = await AlbumNames.clone(copy, tags: tags, cover: cover, to: context.folder.appending(path: context.names[index])) else {
                log.info("song \(index + 1) of the album stays out: the library's copy can't take the album's tags")
                continue
            }
            context.ownCover = false
            job.files[index] = target
            if let page = plan.songs[index].link { written[Self.pageKey(page)] = target }
            update(job) { $0.cloned(index, file: context.synced ? context.albumFolder + "/" + target.lastPathComponent : nil) }
        }
    }

    /// The songs are written: Keep ends the add there, the songs that Retry asked for while they were written download
    /// now, or the add ends, with an error when songs failed.
    private func finish(_ job: AlbumJob, context: AlbumContext, summary: String) async {
        onWritten(job)
        if job.ending == .kept { return kept(job) }
        log.info("\(summary, privacy: .public)")
        if !job.retryLater.isEmpty, !job.cancelled {
            let more = job.retryLater
            job.retryLater = []
            return await again(more, of: job)
        }
        let failed = job.status.failed
        if failed > 0 {
            return end(job, error: failed == 1 ? "1 song couldn't be downloaded" : "\(failed) songs couldn't be downloaded")
        }
        // Every song is in the album, so nothing is left to continue.
        try? FileManager.default.removeItem(at: context.work)
        end(job)
    }

    /// Retry of songs that failed, every one or only `songs`: they download again into the same album, with the place,
    /// the cover and the year of the add, and the songs that are done stay as they are. While the album downloads, they
    /// go back in its queue; once the add ended, they download after the albums that are being added. False for an add
    /// that can't take them back, as one from before a restart, which a new add of its link goes on from instead.
    @discardableResult
    func retry(_ id: String, songs: Set<Int>? = nil) -> Bool {
        guard let job = jobs[id], job.plan != nil, job.context != nil, !job.cancelled, job.ending == nil else { return false }
        let tracks = job.status.tracks ?? []
        let failed = tracks.indices.filter { tracks[$0].state == .failed && songs?.contains($0) != false }
        guard !failed.isEmpty else { return false }
        log.notice("retrying \(failed.count, privacy: .public) songs of an album that failed")
        if let running = job.running, running.requeue(failed) {
            update(job) { status in for index in failed { status.again(index) } }
            return true
        }
        guard job.status.done else {
            // The other songs are being written, and these download right after.
            job.retryLater += failed
            update(job) { status in for index in failed { status.again(index) } }
            return true
        }
        finished[job.id] = nil
        job.retries += 1
        job.earlier = Set(job.files.keys)
        Self.save(job) {
            $0.failed = nil
            $0.error = nil
        }
        update(job) { status in
            for index in failed { status.again(index) }
            status.done = false
            status.error = nil
        }
        let previous = last
        last = Task { @MainActor in
            await previous?.value
            await self.again(failed, of: job)
        }
        return true
    }

    /// The songs of a retry download and are written, and the add ends again.
    private func again(_ indices: [Int], of job: AlbumJob) async {
        guard let plan = job.plan, let context = job.context else { return }
        guard !job.cancelled else { return halt(job) }
        let started = Date()
        let fetched = await download(indices, of: job, plan: plan, context: context)
        if job.cancelled, job.ending != .kept { return halt(job) }
        let downloaded = job.ending == .kept ? fetched.filter { job.keeping.contains($0.key) } : fetched
        guard let (added, duplicates) = await write(downloaded, of: job, plan: plan, context: context) else { return }
        let summary = String(format: "retried %d songs of an album in %.1f s: %d added, %d in the library already, %d failed", indices.count,
                             Date().timeIntervalSince(started), added, duplicates, job.status.failed)
        await finish(job, context: context, summary: summary)
    }

    /// The songs of the music folders in Settings > Library, as the iPhone app lists them.
    nonisolated static func macLibrary() async -> [(title: String, artist: String?, file: URL?)] {
        let index = await WebRemote.shared.folderIndex()
        let listing = await WebLibrary.shared.listing(index) { songs in await MainActor.run { WebRemote.shared.known(songs) } }
        // The listing has one song for each song of the index, in the same order.
        guard listing.songs.count == index.songs.count else { return listing.songs.map { ($0.title, $0.artist, nil) } }
        return zip(listing.songs, index.songs).map { ($0.title, $0.artist, $1.url) }
    }
}

/// The downloads of one album's songs, which a few workers take from in turn. A song that downloaded whole before, in
/// an add of the same album that stopped or failed, is taken from the work folder without downloading it again.
@MainActor private final class AlbumRun {
    private var queue: ArraySlice<Int>
    private(set) var downloaded: [Int: (file: URL, info: AlbumDownload.Info?)] = [:]
    private var updated = false
    var onStart: (Int) -> Void = { _ in }
    var onPart: (Int, Double) -> Void = { _, _ in }
    var onDone: (Int) -> Void = { _ in }
    var onFail: (Int) -> Void = { _ in }

    private let job: AlbumJob
    /// The workers that still take songs from the queue.
    var workers = 0

    init(pending: [Int], job: AlbumJob) {
        queue = pending[...]
        self.job = job
    }

    func next() -> Int? { job.cancelled ? nil : queue.popFirst() }

    /// Retry while the album downloads: the songs go back in the queue, for a worker that is still going. False once the
    /// workers ended.
    func requeue(_ indices: [Int]) -> Bool {
        guard workers > 0, !job.cancelled else { return false }
        queue.append(contentsOf: indices)
        return true
    }

    /// What is kept beside a song that downloaded whole: its file's name and what its page said.
    private struct Kept: Codable {
        var file: String
        var info: AlbumDownload.Info?
    }

    private static func keptURL(_ index: Int, in work: URL) -> URL { work.appending(path: "\(index + 1).done.json") }

    /// The song, when it downloaded whole in an earlier add of the album.
    private static func kept(_ index: Int, in work: URL) -> (file: URL, info: AlbumDownload.Info?)? {
        guard let data = try? Data(contentsOf: keptURL(index, in: work)), let kept = try? JSONDecoder().decode(Kept.self, from: data) else { return nil }
        let file = work.appending(path: kept.file)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return (file, kept.info)
    }

    /// Removes the download of a song that was written into the album, since it isn't needed again.
    static func forget(_ index: Int, in work: URL) {
        if let kept = kept(index, in: work) { try? FileManager.default.removeItem(at: kept.file) }
        try? FileManager.default.removeItem(at: keptURL(index, in: work))
    }

    /// Reads the picture of the song's video, for a playlist's songs.
    private func readPicture(_ index: Int, of plan: AlbumPlan) async {
        guard AlbumNames.kind(of: job.link) == .youtubePlaylist, job.pictures[index] == nil else { return }
        job.pictures[index] = await AlbumReader.cover(AlbumNames.videoCovers(of: plan.songs[index].link))
    }

    func download(_ index: Int, of plan: AlbumPlan, into work: URL, downloader: URL) async {
        if let kept = Self.kept(index, in: work) {
            log.info("song \(index + 1) of the album downloaded before, taking it from there")
            downloaded[index] = kept
            await readPicture(index, of: plan)
            return onDone(index)
        }
        onStart(index)
        var song = plan.songs[index]
        if song.link == nil { song.link = await AlbumReader.search(song, downloader: downloader) }
        guard !job.cancelled else { return }
        guard let link = song.link else {
            log.error("no video has the length of song \(index + 1) of the album")
            return onFail(index)
        }
        for attempt in 0 ..< 2 {
            let stop = job.stop
            let result = await AlbumDownload.run(link, into: work, name: String(index + 1), downloader: downloader, stopped: { stop.isSet }) { [weak self] part in
                Task { @MainActor [weak self] in
                    guard let self, downloaded[index] == nil, !job.cancelled else { return }
                    onPart(index, part)
                }
            }
            if let result {
                downloaded[index] = (result.file, result.info)
                if let data = try? JSONEncoder().encode(Kept(file: result.file.lastPathComponent, info: result.info)) {
                    try? data.write(to: Self.keptURL(index, in: work), options: .atomic)
                }
                await readPicture(index, of: plan)
                return onDone(index)
            }
            // The song of an album that was stopped is neither failed nor tried again.
            guard !job.cancelled else { return }
            // Sites change faster than yt-dlp's releases, so the copy that Muskey installed updates itself once.
            guard attempt == 0, !updated, downloader == Downloader.installed else { break }
            updated = true
            _ = await LinkDownload.run(downloader, ["-U"], seconds: 120)
        }
        log.error("song \(index + 1) of the album couldn't be downloaded")
        onFail(index)
    }
}
