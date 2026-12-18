import Foundation
import Observation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "PlaylistSync")

/// What an album's Sync button shows while its sync runs.
enum PlaylistSyncActivity: Equatable {
    /// The playlist is read, on the Mac or on the iPhone.
    case checking
    /// New songs download on the iPhone, `completed` of `total`.
    case adding(completed: Int, total: Int)
}

/// Keeps the albums made from YouTube playlists up to date from the iPhone. The Mac checks them whenever it answers:
/// at launch and when the app comes to the front, at most every 30 minutes, the iPhone asks the Mac for its list, tells
/// it what changed while it was away, and asks it to sync an album that it hasn't checked for an hour. While no Mac
/// answers, the iPhone reads the feed of each album itself, and lists the playlist and adds its new songs when the feed
/// shows one, or when a playlist longer than its feed wasn't listed for 6 hours. The Mac takes in the videos that the
/// iPhone added the next time it answers.
@MainActor @Observable
final class PlaylistSyncs {
    static let shared = PlaylistSyncs()

    private(set) var store: PlaylistSyncStore
    /// What each album's Sync button shows while a sync runs, by link.
    private(set) var activity: [String: PlaylistSyncActivity] = [:]

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var lastRound = Date.distantPast
    @ObservationIgnored private var round: Task<Void, Never>?
    /// The syncs that run, by link, one for each album at a time.
    @ObservationIgnored private var running: [String: Task<String?, Never>] = [:]
    /// Reads a playlist's feed. Mock launches read none.
    @ObservationIgnored private var readFeed: @MainActor (String) async throws -> [PlaylistFeed.Entry] = { try await PlaylistFeed.read($0) }

    /// How often the albums are checked.
    static let checkEvery: Double = 30 * 60
    /// How often a playlist longer than its feed is listed in full.
    static let listEvery: Double = 6 * 3600
    /// An album that the Mac hasn't checked for this long is synced now, as after the Mac slept.
    static let macStale: Double = 3600
    /// How long the Sync button follows a sync that the Mac runs.
    static let followFor: Double = 3600

    static var url: URL {
        if SongsTestProbe.enabled { return FileManager.default.temporaryDirectory.appending(path: "mock-playlist-sync.json") }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "PlaylistSync.json")
    }

    private init() {
        store = Self.load()
    }

    private static func load() -> PlaylistSyncStore {
        guard let data = try? Data(contentsOf: url), let store = try? JSONDecoder().decode(PlaylistSyncStore.self, from: data) else {
            return PlaylistSyncStore()
        }
        // A sync of the Mac that was followed when the app quit is asked about again.
        return store.withoutSyncing()
    }

    private func save() {
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(store) { try? data.write(to: Self.url, options: .atomic) }
    }

    var hasAlbums: Bool { !store.playlists.isEmpty }

    /// Songs taken out of a synced album stay out: their videos count as the album's, so the next sync doesn't add
    /// them again. The Mac is told about them with the album's other videos.
    func takenOut(_ videos: [String], of link: String, folder: String?) {
        guard !videos.isEmpty, let playlist = store.playlist(link: link, folder: folder) else { return }
        store.added(videos, to: playlist.link)
        save()
    }

    /// Checks the albums each time the app comes to the front, which it also does after launch.
    func start(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PlaylistSyncs.shared.checkIfDue() }
        }
    }

    // MARK: Albums

    /// The synced album of an album of the library, by its playlist link or its folder.
    func playlist(for album: Album) -> PlaylistSync? {
        store.playlist(link: album.sourceLink, folder: album.muskeyFolder)
    }

    func playlist(link: String) -> PlaylistSync? { store.playlist(link: link, folder: nil) }

    func failure(_ link: String) -> String? { store.failure(link) }

    /// The ✕ of a failed check: the Sync button stops showing it, until a check fails again.
    func dismissFailure(_ link: String) {
        guard let error = store.playlist(link)?.error else { return }
        store.dismissed[link] = error
        save()
    }

    // MARK: Sync on and off

    /// Sync from YouTube Playlist turned on: the album is kept on the iPhone at once, and the Mac, which syncs it at once, is
    /// told. While no Mac answers, the iPhone checks it.
    func turnOn(link: String, album: String, artist: String, folder: String) {
        guard PlaylistFeed.playlistID(of: link) != nil, !folder.isEmpty else { return }
        store.turnOn(PlaylistSync(link: link, album: album, artist: artist, folder: folder))
        save()
        log.info("sync turned on for a playlist album")
        Task { _ = await run(link) { await self.firstSync(link) } }
    }

    /// Sync from YouTube Playlist in an album's More menu. The names come from the tags of the album's first file, because
    /// the library lists an album of several artists under each song's artist, and its new songs need the album
    /// artist that its files have.
    func turnOn(_ album: Album) {
        guard let link = album.playlistLink, let folder = album.muskeyFolder else { return }
        Task {
            let tags = await Self.albumTags(in: Library.folder.appending(path: folder))
            let artist = [tags?.albumArtist, tags?.artist].compactMap { $0 }.first { !$0.isEmpty } ?? album.artist
            let name = tags?.album.flatMap { $0.isEmpty ? nil : $0 } ?? album.title
            turnOn(link: link, album: name, artist: artist, folder: folder)
        }
    }

    nonisolated static func albumTags(in folder: URL) async -> TagEdit.Tags? {
        guard let file = AlbumNames.songFiles(in: folder).first else { return nil }
        return try? await TagEdit.read(file)
    }

    /// Sync from YouTube Playlist turned off: a sync that runs on the iPhone stops, and the Mac is told.
    func turnOff(_ link: String) {
        running[link]?.cancel()
        store.turnOff(link)
        activity[link] = nil
        save()
        log.info("sync turned off for a playlist album")
        Task { _ = try? await askMac(asks: false) }
    }

    private func firstSync(_ link: String) async -> String? {
        if let answer = try? await askMac(asks: false), answer.playlists.contains(where: { $0.link == link }) {
            _ = await followMac(link)
            return nil
        }
        #if !APPSTORE
            _ = await checkOnIPhone(link, listing: false)
        #endif
        return nil
    }

    // MARK: Sync button

    /// The Sync button and its Retry: the Mac syncs the album while it answers, and the iPhone lists the playlist and
    /// adds its new songs otherwise. The text of the pill that tells how it went, nil after a failure.
    func syncNow(_ link: String) async -> String? {
        if store.dismissed[link] != nil {
            store.dismissed[link] = nil
            save()
        }
        return await run(link) { await self.pressed(link) }
    }

    private func pressed(_ link: String) async -> String? {
        if let mac = model?.mac, let answer = try? await askMac(asks: false), let entry = answer.playlists.first(where: { $0.link == link }) {
            if entry.syncing != true {
                do {
                    // The videos that the iPhone added go with it, so the Mac's sync doesn't add them again.
                    let after = try await mac.changePlaylists(PlaylistSyncRequest(link: link, now: true, videos: store.unsent[link]), asks: false)
                    take(after)
                    guard after.playlists.first(where: { $0.link == link })?.syncing == true else {
                        failed(link, "The Mac didn't sync the album")
                        return nil
                    }
                } catch {
                    failed(link, error.localizedDescription)
                    return nil
                }
            }
            return await followMac(link)
        }
        #if APPSTORE
            failed(link, "No Mac answered")
            return nil
        #else
            return await checkOnIPhone(link, listing: true)
        #endif
    }

    /// The pill after a sync that the Sync button started.
    static func pill(added: Int, album: String) -> String {
        added == 0 ? "No new songs in \(quotedName(album))" : "Added \(spacedCount(added)) \(added == 1 ? "song" : "songs") to \(quotedName(album))"
    }

    // MARK: Checks

    /// At launch and when the app comes to the front, at most every 30 minutes.
    func checkIfDue() {
        guard model != nil, round == nil, Date().timeIntervalSince(lastRound) >= Self.checkEvery else { return }
        guard hasAlbums || model?.mac?.macs.isEmpty == false else { return }
        lastRound = Date()
        round = Task { @MainActor in
            // A moment after the app comes to the front, so the probe of the Macs has asked them first.
            try? await Task.sleep(for: .seconds(3))
            _ = await checkAll(asks: true)
            round = nil
        }
    }

    /// The background refresh checks the albums as the app does when it comes to the front, and the new songs that a
    /// check on the iPhone finds download in the same time. True when the Mac answered or every check worked.
    func checkInBackground() async -> Bool {
        guard model != nil, hasAlbums || model?.mac?.macs.isEmpty == false else { return false }
        lastRound = Date()
        return await checkAll(asks: true)
    }

    /// Asks the Mac, which checks the albums that it lists, and has it sync the ones that it hasn't checked for an
    /// hour. The iPhone checks the albums that no Mac checks: every album while no Mac answers, and the ones that the
    /// Mac refused to sync.
    private func checkAll(asks: Bool) async -> Bool {
        let now = Date().timeIntervalSince1970
        var listed: Set<String> = []
        var worked = false
        if let mac = model?.mac, let answer = try? await askMac(asks: asks) {
            worked = true
            listed = Set(answer.playlists.map(\.link))
            for entry in answer.playlists where entry.syncing != true && now - PlaylistSyncStore.lastCheck(entry) >= Self.macStale {
                guard !Task.isCancelled else { return worked }
                log.info("the Mac hasn't checked a synced playlist album for an hour, asking it to sync it")
                if let after = try? await mac.changePlaylists(PlaylistSyncRequest(link: entry.link, now: true, quiet: true), asks: asks) { take(after) }
            }
        }
        #if !APPSTORE
            let due = store.playlists.filter { !listed.contains($0.link) && now - ($0.checked ?? 0) >= Self.checkEvery - 60 }
            if !due.isEmpty, !worked { worked = true }
            for entry in due {
                guard !Task.isCancelled else { return false }
                guard running[entry.link] == nil else { continue }
                let link = entry.link
                _ = await run(link) { await self.checkOnIPhone(link, listing: false) }
                if store.playlist(link)?.error != nil { worked = false }
            }
        #endif
        return worked
    }

    /// Runs one sync of an album at a time: one asked for while another runs waits for it and takes its result. A
    /// cancel of the caller, like the end of the background time, stops the sync.
    private func run(_ link: String, _ work: @escaping @MainActor () async -> String?) async -> String? {
        if let task = running[link] { return await task.value }
        activity[link] = .checking
        let task = Task { @MainActor in await work() }
        running[link] = task
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if running[link] == task {
            running[link] = nil
            activity[link] = nil
        }
        return result
    }

    // MARK: The Mac

    /// Asks the Mac for its list, tells it what changed on the iPhone while it was away, and takes its answer in.
    /// Throws when no Mac answers.
    @discardableResult
    private func askMac(asks: Bool) async throws -> PlaylistSyncList {
        guard let mac = model?.mac else { throw MacLink.Failure.noMac }
        var answer = try await mac.playlists(asks: asks)
        take(answer)
        var sent: [PlaylistSyncRequest] = []
        var synced = false
        while sent.count < 20, let request = store.requests(for: answer).first(where: { !sent.contains($0) }) {
            sent.append(request)
            // The songs that the iPhone added to an album turned on without a Mac go to the Mac first, so the Mac's
            // first sync of the album finds them in its folder.
            if request.on == true, !synced, !(store.unsent[request.link] ?? []).isEmpty {
                synced = true
                try? await mac.sync()
            }
            do {
                answer = try await mac.changePlaylists(request, asks: asks)
                take(answer)
            } catch let MacLink.Failure.mac(text) {
                // The Mac answered and refused, as one without a synced folder does. An album that it didn't turn on
                // stays on the iPhone, which checks it.
                log.error("the Mac refused a change of a synced playlist album: \(text, privacy: .public)")
            }
        }
        return answer
    }

    private func take(_ answer: PlaylistSyncList) {
        let merged = store.merged(with: answer)
        guard merged != store else { return }
        store = merged
        save()
    }

    /// Follows a sync that the Mac runs, from its list every 2 seconds, until the Mac ended it. The Mac goes on while
    /// it doesn't answer, so it is asked again for a minute before the sync counts as failed. The pill's text once
    /// the sync ended without a failure.
    private func followMac(_ link: String) async -> String? {
        guard let mac = model?.mac else { return nil }
        let deadline = Date().addingTimeInterval(Self.followFor)
        var lost: Date?
        var last: PlaylistSync?
        while store.playlist(link)?.syncing == true {
            guard !Task.isCancelled, Date() < deadline else { return nil }
            try? await Task.sleep(for: .seconds(2))
            do {
                let answer = try await mac.playlists(asks: lost != nil)
                take(answer)
                last = answer.playlists.first { $0.link == link }
                lost = nil
            } catch {
                let since = lost ?? Date()
                lost = since
                if Date().timeIntervalSince(since) > 60 {
                    failed(link, error.localizedDescription)
                    return nil
                }
            }
        }
        // The sync that the Mac just ended is the album's newest check, even after a failed check on the iPhone.
        if let last, last.syncing != true {
            change(link) {
                $0.checked = Date().timeIntervalSince1970
                $0.error = last.error
                $0.added = last.added
                $0.by = last.by
                $0.count = last.count ?? $0.count
            }
        }
        guard let entry = store.playlist(link), entry.error == nil else { return nil }
        let added = entry.added ?? 0
        // The folder sync brings the new songs over.
        if added > 0 { try? await mac.sync() }
        return Self.pill(added: added, album: entry.album)
    }

    private func change(_ link: String, _ edit: (inout PlaylistSync) -> Void) {
        guard let index = store.playlists.firstIndex(where: { $0.link == link }) else { return }
        edit(&store.playlists[index])
        save()
    }

    /// A check that failed, which turns the album's Sync button red.
    private func failed(_ link: String, _ text: String) {
        log.error("a synced playlist album couldn't be checked: \(text, privacy: .public)")
        change(link) {
            $0.checked = Date().timeIntervalSince1970
            $0.error = text
            $0.by = PlaylistSyncStore.iPhone
        }
    }

    // MARK: The iPhone

    #if !APPSTORE
        /// Checks an album on the iPhone: its feed, and the whole playlist when the feed shows a video that the album
        /// lacks, when a playlist longer than its feed wasn't listed for 6 hours, or with `listing`, as the Sync button
        /// asks. The new songs download into the album. The pill's text after a listing that worked, nil otherwise.
        private func checkOnIPhone(_ link: String, listing: Bool) async -> String? {
            guard let entry = store.playlist(link), let id = PlaylistFeed.playlistID(of: link), let url = URL(string: link) else { return nil }
            guard let links = model?.links else {
                failed(link, "Links can't be read on this iPhone")
                return nil
            }
            let folder = Library.folder.appending(path: entry.folder)
            let known = await Self.knownVideos(entry.videos, in: folder)
            // The album knows them before anything downloads, so a sync that stops halfway still knows them.
            change(link) { $0.videos = PlaylistSyncStore.union($0.videos, known.sorted()) }
            do {
                if !listing {
                    let feed = try await readFeed(id)
                    let new = PlaylistFeed.newVideos(feed, known: known)
                    change(link) {
                        $0.checked = Date().timeIntervalSince1970
                        $0.error = nil
                        $0.by = PlaylistSyncStore.iPhone
                    }
                    let longer = (entry.count ?? Int.max) > PlaylistFeed.limit
                    let due = Date().timeIntervalSince1970 - (entry.listed ?? 0) >= Self.listEvery
                    guard !new.isEmpty || longer && due else { return nil }
                    log.info("a synced playlist has \(new.count) new videos in its feed, listing it on the iPhone")
                }
                try Task.checkCancellation()
                let details = try await links.details(of: url)
                try Task.checkCancellation()
                let sync = PlaylistAlbumSync(album: entry.album, artist: entry.artist, folder: entry.folder, known: known,
                                             firstTrack: AlbumNames.lastTrack(in: folder) + 1)
                let status = try await links.addAlbum(details, link: url, known: librarySongs(), previous: nil, sync: sync) { status in
                    Task { @MainActor in PlaylistSyncs.shared.progress(link, status) }
                }
                return await ended(link, status: status, details: details)
            } catch {
                // A sync that was turned off, or the end of the background time, is no failure.
                if Task.isCancelled || error is CancellationError { return nil }
                failed(link, error.localizedDescription)
                return nil
            }
        }

        private func progress(_ link: String, _ status: AlbumStatus) {
            guard running[link] != nil, status.total > 0 else { return }
            activity[link] = .adding(completed: status.completed, total: status.total)
        }

        /// A sync on the iPhone ended: the videos that it added or took from the library are known from now on, and the
        /// Mac is told about them once it answers. A sync that stopped goes on at the next check, from the parts of
        /// songs that it kept.
        private func ended(_ link: String, status: AlbumStatus, details: MacWire.LinkDetails) async -> String? {
            var videos: [String] = []
            for track in status.tracks ?? [] where track.state == .done || track.state == .skipped {
                if let id = PlaylistFeed.videoID(of: track.link) { videos.append(id) }
            }
            store.added(videos, to: link)
            let now = Date().timeIntervalSince1970
            change(link) {
                $0.checked = now
                $0.added = status.added
                $0.error = status.error == "Stopped" ? nil : status.error
                $0.by = PlaylistSyncStore.iPhone
                if status.error == nil {
                    $0.listed = now
                    $0.count = max(details.count ?? 0, details.entries?.count ?? 0)
                }
            }
            log.info("a synced playlist added \(status.added) songs on the iPhone")
            // The folder sync carries the new songs to the Mac.
            if status.added > 0, model?.mac?.current != nil { try? await model?.mac?.sync() }
            guard status.error == nil else { return nil }
            return Self.pill(added: status.added, album: store.playlist(link)?.album ?? status.title ?? "")
        }

        /// The library's songs, which a song of the playlist that the library has is written into the album from.
        private func librarySongs() -> [(title: String, artist: String?, file: URL?)] {
            (model?.library.allSongs ?? []).map { song in
                guard case let .local(path) = song.source else { return (song.title, song.artist, nil) }
                return (song.title, song.artist, Library.folder.appending(path: path))
            }
        }
    #endif

    /// The videos that the album has: the ones that its songs were downloaded from, read from the files in its folder,
    /// and the ones that a sync added or took from the library before.
    nonisolated static func knownVideos(_ videos: [String], in folder: URL) async -> Set<String> {
        var known = Set(videos)
        for file in AlbumNames.songFiles(in: folder) {
            if let id = PlaylistFeed.videoID(of: await SourceLinks.read(file: file).song) { known.insert(id) }
        }
        return known
    }

    // MARK: Mocks

    /// A mock launch: the albums and what their Sync buttons show for a screenshot, no feed reads, and no check until
    /// one is asked for.
    func mock(_ store: PlaylistSyncStore, activity: [String: PlaylistSyncActivity] = [:]) {
        self.store = store
        self.activity = activity
        save()
        readFeed = { _ in [] }
        lastRound = Date()
    }
}

extension Album {
    /// The album's folder inside the Muskey folder, when every one of its iPhone songs sits in that one folder.
    var muskeyFolder: String? {
        let folders = Set(songs.compactMap { song -> String? in
            guard case let .local(path) = song.source else { return nil }
            return (path as NSString).deletingLastPathComponent
        })
        guard folders.count == 1, let folder = folders.first, !folder.isEmpty else { return nil }
        return folder
    }

    /// The playlist that Sync from YouTube Playlist syncs the album with: the link that its songs keep as their album's, when
    /// it is a playlist whose songs change.
    var playlistLink: String? {
        guard let link = sourceLink, PlaylistFeed.playlistID(of: link) != nil else { return nil }
        return link
    }
}
