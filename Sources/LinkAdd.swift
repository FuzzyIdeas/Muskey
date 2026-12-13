import AppKit
import AVFoundation
import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "LinkAdd")

/// The link hotkey (Settings > General > Download music from copied URL): adds the link on the clipboard to the
/// library without asking anything. A link to an album or a playlist goes to Add Album, which writes
/// `Artist/Album/01 Title.m4a`. Any other
/// link downloads one song, written at the top of the library as `Artist - Title.m4a` with its title, artist, album
/// and cover but no track number, the way the iPhone writes the songs of its links, so that the iPhone lists it in the
/// artist's Singles or Live. The library is the synced folder, or else the first music folder of Settings > Library. The songs
/// download one at a time, and the pill at the top right of the screen shows how each one goes.
@MainActor final class LinkAdder {
    static let shared = LinkAdder()

    /// Where the hotkey adds songs and albums.
    struct Place {
        enum Kind {
            /// The synced folder, which Add Album knows.
            case synced
            /// A music folder of Settings > Library.
            case library
            /// A folder of its own, for `--add-link-to`, whose albums are checked only against the songs already in it.
            case folder
        }

        let root: URL
        let kind: Kind
    }

    /// What a press of the hotkey started.
    enum Started {
        case album(AlbumJob)
        case song
        case nothing
    }

    /// The pill for the songs of the hotkey and for its failures, nil when it shows nothing of the hotkey.
    var onActivity: (OpenActivity?) -> Void = { _ in }
    var place: () -> Place? = { LinkAdder.library() }

    private(set) var activity: OpenActivity?
    /// The links of the songs that wait for the one that downloads.
    private var queue: [String] = []
    private var running: String?
    /// The name of the song that downloads, once its page names it.
    private var name = "song"
    /// The songs that couldn't be downloaded since the queue last ran out, which Retry adds again.
    private var failedSongs: [(link: String, name: String)] = []
    /// The link that waits for yt-dlp to be installed, or nil when Retry reads the clipboard again.
    private var pending: String?
    private var install: DownloaderInstall?
    /// The file of the last song added, for Show in Library.
    private var addedFile: URL?
    /// The progress of the song that downloads, kept for the pill that shows it again when another link waits.
    private var progress: Double?
    /// Show in Library: the vinyl cabinet opens on the song's album.
    var showInLibrary: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    /// The list of downloads that wait for Keep. With one, a song and an album wait there instead of going straight
    /// into the library. The command line's adds and `--add-link-to` have none.
    var waiting: () -> WaitingDownloads? = { nil }
    /// A song downloaded into the list of waiting downloads, which plays at once.
    var onWaiting: (URL) -> Void = { _ in }

    /// Songs download or wait to.
    var busy: Bool { running != nil || !queue.isEmpty }

    /// The folder picked in Settings > Library > Download folder, or else the synced folder, or else the first music
    /// folder, when the Mac can reach it. Never the Downloads folder, since a song there isn't in the library.
    static func library() -> Place? {
        let reachable = { (url: URL) in (try? url.checkResourceIsReachable()) == true }
        let folders = UserDefaults.standard.stringArray(forKey: "remoteFolders") ?? []
        // A picked folder that left the list of music folders, or that isn't the synced folder any more, counts as
        // Automatic.
        if let picked = UserDefaults.standard.string(forKey: "downloadFolder") {
            let folder = URL(fileURLWithPath: picked, isDirectory: true)
            if let synced = WebSync.folder, synced.standardizedFileURL.path == folder.standardizedFileURL.path, reachable(synced) {
                return Place(root: synced, kind: .synced)
            }
            if folders.contains(picked), reachable(folder) { return Place(root: folder, kind: .library) }
        }
        if let synced = WebSync.folder, reachable(synced) { return Place(root: synced, kind: .synced) }
        for path in folders {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            if reachable(folder) { return Place(root: folder, kind: .library) }
        }
        return nil
    }

    // MARK: Starting

    /// The hotkey: adds the link on the clipboard.
    @discardableResult
    func addCopied() -> Started {
        add(text: Self.clipboardText())
    }

    /// Adds the link that `text` is, or shows that it isn't one.
    @discardableResult
    func add(text: String?) -> Started {
        guard let link = Self.link(in: text) else {
            log.info("the clipboard has no link")
            pending = nil
            show(.noLink)
            return .nothing
        }
        return start(link)
    }

    private func start(_ link: String) -> Started {
        guard let place = place() else {
            log.notice("no library folder for a link")
            pending = nil
            show(.noLibrary)
            return .nothing
        }
        let album = AlbumNames.kind(of: link) != nil
        let direct = !album && Self.direct(link)
        guard direct || Downloader.find() != nil else {
            log.notice("a link needs yt-dlp, which isn't installed")
            pending = link
            show(.needsDownloader(name: LinkParse.siteName(link)))
            return .nothing
        }
        if album {
            log.info("adding an album from a link")
            // Add Album's pill takes over, unless a song still downloads.
            if running == nil { show(nil) }
            // An album goes straight into the library, and the tag sheet shows its songs while they download. Downloads
            // holds only single songs.
            let job = switch place.kind {
            case .synced: AlbumAdder.shared.add(link, review: true)
            case .library: AlbumAdder.shared.add(link, into: place.root, library: true, review: true)
            case .folder: AlbumAdder.shared.add(link, into: place.root)
            }
            return .album(job)
        }
        let song = Self.songLink(link)
        // Retry offers the songs that failed since the songs last ran out.
        if !busy { failedSongs = [] }
        if running != song, !queue.contains(song) { queue.append(song) }
        next()
        // The pill of the song that downloads counts the links that wait for it.
        if running != nil, case .addingSong = activity { showAdding(progress) }
        return .song
    }

    private func next() {
        guard running == nil else { return }
        guard !queue.isEmpty else {
            // A song that failed while others waited shows once they are done.
            if let last = failedSongs.last {
                show(.songFailed(name: failedSongs.count == 1 ? last.name : "\(failedSongs.count) songs", retry: true))
            }
            return
        }
        let link = queue.removeFirst()
        running = link
        Task { @MainActor in
            await self.download(link)
            self.running = nil
            self.next()
        }
    }

    // MARK: A song

    private func download(_ link: String) async {
        let started = Date()
        name = "song"
        showAdding(nil)
        guard let place = place() else { return show(.noLibrary) }
        let waiting = place.kind == .folder ? nil : waiting()
        // The same link copied again plays the song that waits, rather than downloading it again.
        if let waiting, let known = waiting.song(link: link) {
            name = known.pageTitle ?? "song"
            log.info("the song of a link waits in Downloads already")
            return added(waiting.url(of: known), waits: true)
        }
        let direct = Self.direct(link)
        var page = URL(string: link)
        var names: LinkNames?
        if !direct {
            // The details tell a song from a list, name the song before it downloads, and give the YouTube search that
            // a Spotify song downloads from.
            let answer = await LinkReader.shared.details(for: link)
            guard let details = answer.details else { return failed(link) }
            name = details.title
            guard details.kind == .song, let target = details.link.flatMap(URL.init(string:)) else {
                log.notice("a link to a list that isn't an album can't be added")
                return show(.songFailed(name: details.title, retry: false))
            }
            page = target
            if details.site == "Spotify" { names = LinkNames(title: details.title, artist: details.artist, album: nil, cover: details.cover) }
            showAdding(nil)
        }
        guard let page else { return failed(link) }
        // A Spotify song keeps Spotify's title, rather than the title of the video that it downloads from.
        let named = names != nil
        let song = await fetch(page, direct: direct) { [weak self] step, found, progress in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !named, let title = found?.title, !title.isEmpty { self.name = title }
                self.showAdding(step == .downloading ? progress : nil)
            }
        }
        guard let song else { return failed(link) }

        let source = URL(fileURLWithPath: song.path)
        let own = await Self.tags(of: source)
        let title = names?.title ?? song.title ?? own.title ?? song.name ?? "Song"
        let artist = names?.artist ?? song.artist ?? own.artist
        let album = names?.album ?? song.album ?? own.album
        name = title
        let inLibrary = place.root.appending(path: Self.fileName(title: title, artist: artist))
        let target = waiting.map { $0.newSongFolder().appending(path: Self.fileName(title: title, artist: artist)) } ?? inLibrary
        // The same link added again finds the song that it wrote, rather than writing a second copy.
        if FileManager.default.fileExists(atPath: inLibrary.path) {
            // The empty folder that the song would have waited in.
            if waiting != nil { try? FileManager.default.removeItem(at: target.deletingLastPathComponent()) }
            log.info("the song of a link is in the library already")
            return added(inLibrary)
        }
        if FileManager.default.fileExists(atPath: target.path) {
            log.info("the song of a link is in the library already")
            return added(target)
        }
        var cover = await AlbumReader.cover(names?.cover.map { [AlbumNames.largeSpotifyCover($0), $0] } ?? [])
        if cover == nil, let artwork = song.artwork, let data = try? Data(contentsOf: URL(fileURLWithPath: artwork)) { cover = AlbumNames.coverJPEG(data) }
        if cover == nil { cover = own.cover.flatMap { AlbumNames.coverJPEG($0) } }
        let duration = try? await AVURLAsset(url: source).load(.duration).seconds
        let year = await LinkYear.resolve(own: own.year, title: title, artist: artist, album: album, duration: duration, page: song.dates,
                                          online: OnlineLinks.allowed)
        // The link that was copied is kept as the song's link: a Spotify song keeps its page on Spotify rather than the search
        // that it downloaded from.
        let items = Self.metadata(title: title, artist: artist, album: album, year: year, cover: cover) + SourceLinks.items(SourceLinks.Pair(song: link))
        guard let written = await AlbumNames.write(source, metadata: items, to: target) else { return failed(link) }
        if let waiting {
            // The page's title, channel and dates, which the suggestions of the Downloads list read.
            waiting.add(written, link: link, site: LinkParse.siteName(link), pageTitle: song.title ?? names?.title, channel: song.artist,
                        dates: song.dates)
            log.info("\(String(format: "downloaded the song of a link in %.1f s, waiting for Keep, cover %@", Date().timeIntervalSince(started), cover == nil ? "missing" : "written"), privacy: .public)")
            return added(written, waits: true)
        }
        log.info("\(String(format: "added the song of a link in %.1f s into the %@, cover %@", Date().timeIntervalSince(started), place.kind == .synced ? "synced folder" : "library", cover == nil ? "missing" : "written"), privacy: .public)")
        added(written)
    }

    /// The song of a link from Muskey's cache of links, or downloaded into it as when it plays.
    private func fetch(_ url: URL, direct: Bool, progress: @escaping (OpenStep, FilePlayer.Song?, Double?) -> Void) async -> FilePlayer.Song? {
        let cache = LinkCache()
        if var song = cache.song(for: url) {
            song.name = SongName.link(url)
            return await LinkCache.dated(song, for: url, direct: direct, in: cache)
        }
        let download = LinkDownload(url: url, folder: cache.folder, direct: direct)
        download.onProgress = progress
        let found: FilePlayer.Song? = await withCheckedContinuation { continuation in
            download.start { continuation.resume(returning: $0) }
        }
        guard var song = found else { return nil }
        song.name = SongName.link(url)
        cache.keep(song, for: url)
        return song
    }

    private func failed(_ link: String) {
        log.error("the song of a link couldn't be added")
        failedSongs.append((link, name))
        if queue.isEmpty { show(.songFailed(name: failedSongs.count == 1 ? name : "\(failedSongs.count) songs", retry: true)) }
    }

    private func added(_ file: URL, waits: Bool = false) {
        addedFile = file
        if waits {
            // The song plays at once, and waits in Downloads for its tags and Keep.
            show(.songWaiting(name: name))
            onWaiting(file)
        } else {
            // The song lists of the phone show the new song at once, instead of after the next walk of the folders.
            WebRemote.shared.forgetFolderIndex()
            show(.songAdded(name: name))
        }
        // The pill of a song that was added goes away after a while, as the pill of an album does.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.addedFile == file else { return }
                switch self.activity {
                case .songAdded, .songWaiting: self.show(nil)
                default: break
                }
            }
        }
    }

    // MARK: The pill's actions

    /// Retry: the songs that failed download again, and after No link copied the clipboard is read again.
    func retry() {
        if case .installFailed = activity { return installDownloader() }
        let songs = failedSongs
        failedSongs = []
        show(nil)
        if !songs.isEmpty {
            for song in songs { _ = start(song.link) }
        } else if let pending {
            _ = start(pending)
        } else {
            addCopied()
        }
    }

    /// Install yt-dlp, from the pill of a link that needs it. The link is added once it is installed.
    func installDownloader() {
        guard install == nil else { return }
        show(.installing(progress: nil))
        let install = DownloaderInstall()
        self.install = install
        install.onProgress = { [weak self, weak install] progress in
            MainActor.assumeIsolated {
                guard let self, self.install === install else { return }
                self.show(.installing(progress: progress))
            }
        }
        install.start { [weak self, weak install] ok in
            MainActor.assumeIsolated {
                guard let self, self.install === install else { return }
                self.install = nil
                guard ok else { return self.show(.installFailed) }
                self.show(nil)
                if let link = self.pending {
                    self.pending = nil
                    _ = self.start(link)
                }
            }
        }
    }

    /// Show in Finder on a song that was added.
    func reveal() {
        if let addedFile { showInLibrary(addedFile) }
        show(nil)
    }

    /// The ✕ of the pill.
    func dismiss() {
        install?.cancel()
        install = nil
        failedSongs = []
        show(nil)
    }

    private func showAdding(_ progress: Double?) {
        self.progress = progress
        show(.addingSong(name: name, progress: progress, queued: queue.count))
    }

    private func show(_ next: OpenActivity?) {
        guard next != activity else { return }
        activity = next
        onActivity(next)
    }

    // MARK: Links

    /// The text on the clipboard, or the address of a link copied without text.
    static func clipboardText() -> String? {
        let board = NSPasteboard.general
        if let text = board.string(forType: .string) { return text }
        return board.string(forType: .URL)
    }

    /// The link that the whole of `text` is: a web address with its scheme, or a Spotify link or URI. The hotkey acts
    /// without a look at the link first, so a word with a dot in it, which Open URL takes for an address, isn't one.
    nonisolated static func link(in text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if Spotify.uri(from: text) != nil { return text }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.contains(".") == true else { return nil }
        return text
    }

    /// A link to an audio or video file, which downloads without yt-dlp.
    nonisolated static func direct(_ link: String) -> Bool {
        guard Spotify.uri(from: link) == nil, let url = URL(string: link) else { return false }
        return LinkDownload.directExtensions.contains(url.pathExtension.lowercased())
    }

    /// A YouTube song opened from a playlist or a Mix as the song alone, since yt-dlp reads such a link as the list.
    nonisolated static func songLink(_ link: String) -> String {
        guard var components = URLComponents(string: link), let host = components.host?.lowercased() else { return link }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if ["youtube.com", "m.youtube.com", "music.youtube.com"].contains(bare), components.path == "/watch",
           let id = components.queryItems?.first(where: { $0.name == "v" })?.value, !id.isEmpty
        {
            components.queryItems = [URLQueryItem(name: "v", value: id)]
            return components.string ?? link
        }
        if bare == "youtu.be", components.queryItems != nil {
            components.queryItems = nil
            return components.string ?? link
        }
        return link
    }

    // MARK: Files

    /// `Artist - Title.m4a`, the name that the iPhone gives the song of a link, without the characters that a file name
    /// can't hold.
    nonisolated static func fileName(title: String, artist: String?) -> String {
        let artist = artist?.trimmingCharacters(in: .whitespaces) ?? ""
        var name = artist.isEmpty ? title : "\(artist) - \(title)"
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if name.isEmpty { name = "Song" }
        return String(name.prefix(120)) + ".m4a"
    }

    /// The tags that the iPhone writes for the song of a link: no track number, so it goes in the artist's Singles or
    /// Live until four songs of its album are in the library. The year is written as `LinkYear` picks it.
    nonisolated static func metadata(title: String, artist: String?, album: String?, year: String? = nil, cover: Data?) -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: (any NSCopying & NSObjectProtocol)?) -> AVMetadataItem? {
            guard let value else { return nil }
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            if identifier == .commonIdentifierArtwork { item.dataType = kCMMetadataBaseDataType_JPEG as String }
            return item
        }
        let text = { (value: String?) in value.flatMap { $0.isEmpty ? nil : $0 as NSString } }
        return [
            item(.commonIdentifierTitle, title as NSString),
            item(.commonIdentifierArtist, text(artist)),
            item(.commonIdentifierAlbumName, text(album)),
            item(.iTunesMetadataReleaseDate, text(year)),
            item(.commonIdentifierArtwork, cover as NSData?),
            item(.iTunesMetadataEncodingTool, AlbumNames.encoder as NSString),
        ].compactMap { $0 }
    }

    /// The title, artist, album, year and cover that a downloaded file carries, which a link to a file keeps.
    nonisolated static func tags(of file: URL) async -> (title: String?, artist: String?, album: String?, year: String?, cover: Data?) {
        let common = (try? await AVURLAsset(url: file).load(.commonMetadata)) ?? []
        func string(_ key: AVMetadataKey) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: common, withKey: key, keySpace: .common).first,
                  let value = try? await item.load(.stringValue), !value.isEmpty
            else { return nil }
            return value
        }
        let art = AVMetadataItem.metadataItems(from: common, withKey: AVMetadataKey.commonKeyArtwork, keySpace: .common).first
        // The year as the tag editor reads it, from the tags of M4A and MP3 files.
        let year = (try? await TagEdit.read(file))?.year
        return (await string(.commonKeyTitle).map(SongName.title), await string(.commonKeyArtist), await string(.commonKeyAlbumName), year,
                art == nil ? nil : try? await art?.load(.dataValue))
    }
}

// MARK: Testing

enum LinkAddSelfTest {
    /// `--add-link <link> --add-link-to <folder>`: does what the link hotkey does with the link, into `folder` instead
    /// of the library, prints each state of the pill, then each audio file in the folder with its tags as the iPhone
    /// reads them, and quits without starting the app.
    static func run(_ link: String, into folder: String) -> Never {
        Task { @MainActor in
            let root = URL(fileURLWithPath: folder, isDirectory: true)
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let adder = LinkAdder.shared
            adder.place = { LinkAdder.Place(root: root, kind: .folder) }
            var lastLine = ""
            func say(_ line: String) {
                guard line != lastLine else { return }
                lastLine = line
                print(line)
            }
            adder.onActivity = { activity in
                guard let activity else { return say("pill: none") }
                if case let .addingSong(name, progress, _) = activity {
                    // A line for each tenth, rather than for each part that yt-dlp reports.
                    return say("pill: adding \(name)" + (progress.map { String(format: " %.0f%%", ($0 * 10).rounded(.down) * 10) } ?? ""))
                }
                say("pill: \(activity)")
            }
            AlbumAdder.shared.onChange = { job in
                say(String(format: "album: %@  %3.0f%%", CLIService.response(job).step ?? "", ((job.status.progress ?? 0) * 10).rounded(.down) * 10))
            }
            let started = Date()
            var ok: Bool
            switch adder.add(text: link) {
            case let .album(job):
                while !job.status.done { try? await Task.sleep(for: .milliseconds(300)) }
                if let error = job.status.error { print("album error: \(error)") }
                ok = job.status.error == nil
            case .song:
                while adder.busy { try? await Task.sleep(for: .milliseconds(300)) }
                if case .songAdded = adder.activity { ok = true } else { ok = false }
            case .nothing:
                ok = false
            }
            print(String(format: "done in %.1f s", Date().timeIntervalSince(started)))
            let audio: Set<String> = ["m4a", "mp3", "aac", "wav", "aif", "aiff", "flac"]
            let files = ((FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?.allObjects as? [URL]) ?? [])
                .filter { audio.contains($0.pathExtension.lowercased()) }
                .sorted { $0.path < $1.path }
            for file in files {
                let path = String(file.path.dropFirst(root.path.count + 1))
                print("\(path)\n    \(await WebLibrary.describe(file) ?? "unreadable")")
            }
            exit(ok ? 0 : 1)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(3600))
        exit(2)
    }
}
