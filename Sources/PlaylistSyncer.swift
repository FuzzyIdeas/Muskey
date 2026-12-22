import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "PlaylistSync")

/// Keeps the albums made from YouTube playlists up to date on the Mac. Every 30 minutes it reads the feed of each
/// synced playlist, which lists the first 15 videos. When the feed has a video that the album lacks, or when a longer
/// playlist wasn't listed in full for 6 hours, Add Album lists the whole playlist and adds only the songs that the
/// album lacks, numbered after its last song. The iPhone asks the Mac first, and checks on its own when no Mac answers.
@MainActor final class PlaylistSyncer {
    static let shared = PlaylistSyncer()

    private(set) var playlists: [PlaylistSync] = []
    /// Every change of a synced album, for the menus and the iPhone.
    var onChange: () -> Void = {}

    /// How often the feed of a playlist is read. YouTube caches it for 15 minutes.
    static let feedEvery: Double = 30 * 60
    /// How often a playlist longer than its feed is listed in full.
    static let listEvery: Double = 6 * 3600

    private var timer: Timer?
    private var checking = false
    /// The playlists that Add Album syncs now, by link.
    private var running: Set<String> = []
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }()

    static var file: URL {
        testFile ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Muskey/playlist-sync.json")
    }

    /// The list and the synced folder of the self-test, which leave the real ones alone.
    static var testFile: URL?
    static var testRoot: URL?

    func start() {
        load()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { _ in
            Task { @MainActor in await PlaylistSyncer.shared.checkDue() }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            await self.checkDue()
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.file), let list = try? JSONDecoder().decode(PlaylistSyncList.self, from: data) else { return }
        playlists = list.playlists
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(PlaylistSyncList(playlists: playlists)) { try? data.write(to: Self.file, options: .atomic) }
        onChange()
    }

    private func change(_ link: String, _ edit: (inout PlaylistSync) -> Void) {
        guard let index = playlists.firstIndex(where: { $0.link == link }) else { return }
        edit(&playlists[index])
        save()
    }

    func playlist(_ link: String) -> PlaylistSync? { playlists.first { $0.link == link } }

    /// The synced playlist of the album in `folder`, a path inside the synced folder.
    func playlist(folder: String) -> PlaylistSync? { playlists.first { $0.folder == folder } }

    /// The path inside the synced folder of the one folder that holds every song of an album, nil for an album whose
    /// songs are elsewhere or in several folders.
    static func relativeFolder(of songs: [URL]) -> String? {
        guard let root = (testRoot ?? WebSync.folder)?.resolvingSymlinksInPath().standardizedFileURL.path,
              let first = songs.first?.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path,
              first.hasPrefix(root + "/"),
              songs.allSatisfy({ $0.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == first })
        else { return nil }
        return String(first.dropFirst(root.count + 1))
    }

    /// The album's folder on the Mac.
    func folder(of playlist: PlaylistSync) -> URL? {
        guard let root = Self.testRoot ?? WebSync.folder else { return nil }
        return root.appending(path: playlist.folder)
    }

    // MARK: Sync on and off

    /// Turns sync on for an album made from a playlist, and syncs it now. Nil when the link isn't a playlist that can
    /// be synced.
    @discardableResult
    func enable(link: String, album: String, artist: String, folder: String, shown: Bool) -> PlaylistSync? {
        guard PlaylistFeed.playlistID(of: link) != nil else { return nil }
        if playlist(link) == nil {
            playlists.append(PlaylistSync(link: link, album: album, artist: artist, folder: folder))
            log.info("sync turned on for a playlist album")
            save()
        }
        sync(link, shown: shown)
        return playlist(link)
    }

    func disable(link: String) {
        guard playlists.contains(where: { $0.link == link }) else { return }
        playlists.removeAll { $0.link == link }
        log.info("sync turned off for a playlist album")
        save()
    }

    /// Takes in the videos that the iPhone added or saw, so the Mac doesn't add them again.
    func take(videos: [String], link: String) {
        change(link) { playlist in
            let known = Set(playlist.videos)
            playlist.videos += videos.filter { !known.contains($0) }
        }
    }

    // MARK: Checks

    /// Reads the feed of each playlist whose last check is older than `feedEvery`.
    func checkDue() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let now = Date().timeIntervalSince1970
        for playlist in playlists where now - (playlist.checked ?? 0) >= Self.feedEvery - 60 {
            await check(playlist.link)
        }
    }

    /// Reads the playlist's feed, and lists the whole playlist when the feed has a video that the album lacks or a
    /// longer playlist is due for a full listing.
    func check(_ link: String) async {
        guard let playlist = playlist(link), !running.contains(link), let id = PlaylistFeed.playlistID(of: link) else { return }
        let known = await knownVideos(of: playlist)
        do {
            let entries = try await PlaylistFeed.read(id, session: session)
            let new = PlaylistFeed.newVideos(entries, known: known)
            change(link) {
                $0.checked = Date().timeIntervalSince1970
                $0.error = nil
                $0.by = WebRemote.computerName
            }
            let longer = (playlist.count ?? Int.max) > PlaylistFeed.limit
            let due = Date().timeIntervalSince1970 - (playlist.listed ?? 0) >= Self.listEvery
            if !new.isEmpty || (longer && due) {
                log.info("a synced playlist has \(new.count) new videos in its feed, listing it")
                sync(link, shown: false, notice: true)
            }
        } catch {
            log.error("the feed of a synced playlist couldn't be read: \(error.localizedDescription, privacy: .public)")
            change(link) {
                $0.checked = Date().timeIntervalSince1970
                $0.error = error.localizedDescription
            }
        }
    }

    /// The videos that the album has: the ones that its songs were downloaded from, and the ones that the sync added
    /// or took from the library before.
    func knownVideos(of playlist: PlaylistSync) async -> Set<String> {
        var known = Set(playlist.videos)
        guard let folder = folder(of: playlist) else { return known }
        for file in AlbumNames.songFiles(in: folder) {
            if let id = await PlaylistFeed.videoID(of: SourceLinks.read(file: file).song) { known.insert(id) }
        }
        return known
    }

    /// Lists the whole playlist and adds the songs that the album lacks, with Add Album. `shown` puts the add in the
    /// pill at the top right, for Sync Now.
    /// Starts a sync, false when the album isn't synced or its folder is gone. A sync that runs already counts. A sync
    /// that started on its own (`notice`) shows in the pill only when it downloads songs.
    @discardableResult func sync(_ link: String, shown: Bool, notice: Bool = false) -> Bool {
        guard !running.contains(link) else { return true }
        guard let playlist = playlist(link), let folder = folder(of: playlist) else { return false }
        running.insert(link)
        onChange()
        Task { @MainActor in
            // Read again, for the videos that the iPhone sent with the request that turned sync on.
            let known = await knownVideos(of: self.playlist(link) ?? playlist)
            let last = AlbumNames.lastTrack(in: folder)
            let plan = AlbumSyncPlan(album: playlist.album, artist: playlist.artist, folder: folder, relative: playlist.folder, known: known, firstTrack: last + 1,
                                     notice: notice)
            change(link) { $0.videos = Array(known) }
            AlbumAdder.shared.add(link, quiet: !shown, sync: plan)
        }
        return true
    }

    func isSyncing(_ link: String) -> Bool { running.contains(link) }

    /// The album of the synced folder that was added from a playlist: the `Artist/Album` folder whose first song names
    /// the playlist as its album's link, with the album's name and artist from that song's tags.
    func findAlbum(_ link: String) async -> (album: String, artist: String, folder: String)? {
        guard let id = PlaylistFeed.playlistID(of: link), let root = Self.testRoot ?? WebSync.folder else { return nil }
        let fm = FileManager.default
        let folders = { (url: URL) in
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        }
        for artist in folders(root) {
            for album in folders(artist) {
                guard let first = AlbumNames.songFiles(in: album).first,
                      let source = await SourceLinks.read(file: first).album, PlaylistFeed.playlistID(of: source) == id,
                      let tags = try? await TagEdit.read(first)
                else { continue }
                return (tags.album ?? album.lastPathComponent, tags.albumArtist ?? tags.artist ?? artist.lastPathComponent,
                        artist.lastPathComponent + "/" + album.lastPathComponent)
            }
        }
        return nil
    }

    /// The synced albums as `/api/playlists` answers, with the ones that sync now marked.
    var answer: PlaylistSyncList {
        PlaylistSyncList(playlists: playlists.map { playlist in
            var marked = playlist
            marked.syncing = running.contains(playlist.link) ? true : nil
            return marked
        })
    }

    /// A change from the iPhone or the web remote: the videos that the iPhone added, sync on or off, or sync now.
    func handle(_ request: PlaylistSyncRequest, shown: Bool) -> String? {
        if request.on == true {
            // The web remote names only the link of an album that it just added.
            let added = AlbumAdder.shared.added(request.link)
            guard let album = request.album ?? added?.title, let artist = request.artist ?? added?.artist, let folder = request.folder ?? added?.folder
            else { return "Send the album's folder, name and artist" }
            guard enable(link: request.link, album: album, artist: artist, folder: folder, shown: shown) != nil else { return "That playlist can't be synced" }
        } else if request.on == false {
            disable(link: request.link)
        }
        // After turning sync on, so the videos of an album that the Mac didn't list yet are kept.
        if let videos = request.videos, !videos.isEmpty { take(videos: videos, link: request.link) }
        if request.now == true {
            guard playlist(request.link) != nil else { return "That album isn't synced" }
            let quiet = request.quiet == true
            guard sync(request.link, shown: shown && !quiet, notice: quiet) else { return "The album's folder is missing" }
        }
        return nil
    }

    /// An add of a synced playlist ended: the videos that it wrote or took from the library are known from now on,
    /// and a video that failed is tried again at the next sync.
    func ended(_ job: AlbumJob) {
        running.remove(job.link)
        let status = job.status
        var videos: [String] = []
        var added = 0
        for (index, track) in (status.tracks ?? []).enumerated() where track.state == .done || track.state == .skipped {
            if let id = PlaylistFeed.videoID(of: job.plan?.songs[safe: index]?.link ?? track.link) { videos.append(id) }
            if track.state == .done || track.file != nil { added += 1 }
        }
        change(job.link) { playlist in
            let known = Set(playlist.videos)
            playlist.videos += videos.filter { !known.contains($0) }
            playlist.added = added
            playlist.error = status.error == "Stopped" ? nil : status.error
            playlist.checked = Date().timeIntervalSince1970
            if status.error == nil {
                playlist.listed = Date().timeIntervalSince1970
                if let total = job.listed { playlist.count = total }
            }
            playlist.by = WebRemote.computerName
        }
        log.info("a synced playlist added \(added) songs")
        onChange()
    }
}

/// A sync of a playlist album for Add Album: only the playlist's videos that the album lacks are added, numbered after
/// the album's last song, under the album's names and into its folder.
struct AlbumSyncPlan: Sendable {
    var album: String
    var artist: String
    /// The album's folder on the Mac, and its path inside the synced folder.
    var folder: URL
    var relative: String
    var known: Set<String>
    var firstTrack: Int
    /// The sync started on its own: the pill shows it once it has songs to download.
    var notice = false

    func apply(to plan: AlbumPlan) -> AlbumPlan {
        var result = plan
        result.title = album
        result.artist = artist
        result.covers = []
        result.ownCover = false
        var seen = known
        var songs: [AlbumPlan.Song] = []
        for var song in plan.songs {
            guard let id = PlaylistFeed.videoID(of: song.link), !seen.contains(id) else { continue }
            seen.insert(id)
            song.tags.album = album
            song.tags.albumArtist = artist
            song.tags.track = firstTrack + songs.count
            song.tags.disc = 1
            song.tags.discs = 1
            songs.append(song)
        }
        for index in songs.indices { songs[index].tags.tracks = firstTrack + songs.count - 1 }
        result.songs = songs
        return result
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
