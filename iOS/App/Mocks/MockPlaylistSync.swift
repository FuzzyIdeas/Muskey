import Foundation

/// `--playlist-sync` puts Road Trip by Various Artists in the library: an album made from a YouTube playlist, with Sync
/// with Playlist on, for screenshots of its toggle and its Sync button. `--playlist-sync=off` leaves sync off,
/// `=failed` shows a check that failed, `=checking` holds a check, and `=adding` holds a download at 1 of 3. A sync on
/// the Studio Mac, or on the iPhone with `--no-mac`, adds the two songs that the playlist got since.
@MainActor
enum MockPlaylistSync {
    static let mode: String? = ProcessInfo.processInfo.arguments.first { $0 == "--playlist-sync" || $0.hasPrefix("--playlist-sync=") }
        .map { $0 == "--playlist-sync" ? "on" : String($0.dropFirst(16)) }
    static let link = "https://www.youtube.com/playlist?list=PLroadtripexample01"
    /// `--second-playlist` adds Night Drive by Kite, another album made from a playlist, which Add to Playlist offers
    /// for the songs of Road Trip.
    static let second = ProcessInfo.processInfo.arguments.contains("--second-playlist")
    static let folder = "Various Artists/Road Trip"
    static let album = "Road Trip"
    static let artist = "Various Artists"

    /// The songs that the album has, then the two that the playlist got since.
    static let playlist: [(title: String, duration: Double)] = [
        ("Open Road", 214), ("Gas Station Lights", 198), ("Mile Marker", 241), ("Rest Stop", 205), ("County Line", 223),
    ]
    static let kept = 3

    /// The Studio Mac's synced albums.
    private static var macList: [PlaylistSync] = []

    static func video(_ index: Int) -> String { String(format: "roadtrip%03d", index) }
    static func watch(_ index: Int) -> String { "https://www.youtube.com/watch?v=" + video(index) }

    /// The iPhone's song of the playlist's song at `index`, as Add Album wrote it into the album's folder.
    static func song(_ index: Int, track: Int? = nil) -> Song {
        let number = track ?? index + 1
        let path = folder + "/" + AlbumNames.fileName(title: playlist[index].title, track: number)
        var song = Song(id: "local:" + path, source: .local(path: path), title: playlist[index].title, artist: artist, album: album,
                        trackNumber: number, discNumber: 1, duration: playlist[index].duration, size: 6_000_000,
                        key: ["D", "A", "Em", "G", "Bm"][index % 5], bpm: 104 + Double(index * 3))
        song.sourceLink = watch(index)
        song.albumSourceLink = link
        return song
    }

    /// Puts Road Trip in the library and its sync in the store, as the flag asks. Every mock launch starts without the
    /// synced albums of another one.
    static func setUp(_ model: AppModel) {
        macList = []
        guard let mode else { return PlaylistSyncs.shared.mock(PlaylistSyncStore()) }
        model.library.localSongs += (0 ..< kept).map { song($0) }
        if second { model.library.localSongs += secondSongs }
        guard mode != "off" else { return PlaylistSyncs.shared.mock(PlaylistSyncStore()) }
        let now = Date().timeIntervalSince1970
        var entry = PlaylistSync(link: link, album: album, artist: artist, folder: folder)
        entry.videos = (0 ..< kept).map(video)
        entry.count = kept
        entry.checked = now
        entry.listed = now
        entry.by = model.mac?.current?.name ?? PlaylistSyncStore.iPhone
        if mode == "failed" { entry.error = "Playlist not found" }
        var store = PlaylistSyncStore()
        store.playlists = [entry]
        if model.mac?.current != nil {
            macList = [entry]
        } else {
            // An iPhone without a Mac turned it on itself.
            store.turnedOn = [link]
        }
        let activity: [String: PlaylistSyncActivity] = switch mode {
        case "checking": [link: .checking]
        case "adding": [link: .adding(completed: 1, total: 3)]
        default: [:]
        }
        PlaylistSyncs.shared.mock(store, activity: activity)
    }

    static var answer: PlaylistSyncList { PlaylistSyncList(playlists: macList) }

    /// Night Drive by Kite, the second playlist of `--second-playlist`.
    private static var secondSongs: [Song] {
        [("Coast Road", "June Harlow", 231.0), ("Harbour Run", "Ola Brandt", 204.0)].enumerated().map { index, entry in
            let path = "Kite/Night Drive/" + AlbumNames.fileName(title: entry.0, track: index + 1)
            var song = Song(id: "local:" + path, source: .local(path: path), title: entry.0, artist: entry.1, album: "Night Drive",
                            trackNumber: index + 1, discNumber: 1, duration: entry.2, size: 6_000_000, key: ["F", "C"][index], bpm: 96)
            song.albumArtist = "Kite"
            song.sourceLink = "https://www.youtube.com/watch?v=nightdrive0\(index)"
            song.albumSourceLink = "https://www.youtube.com/playlist?list=PLnightdriveexample01"
            return song
        }
    }

    /// A change on the Studio Mac, as `/api/playlists` takes it: nil when it took it, or why it refused.
    static func handle(_ request: PlaylistSyncRequest) -> String? {
        if let videos = request.videos, let index = macList.firstIndex(where: { $0.link == request.link }) {
            macList[index].videos = PlaylistSyncStore.union(macList[index].videos, videos)
        }
        if request.on == true {
            guard let folder = request.folder, let album = request.album, let artist = request.artist else { return "Send the album's folder, name and artist" }
            if !macList.contains(where: { $0.link == request.link }) {
                macList.append(PlaylistSync(link: request.link, album: album, artist: artist, folder: folder))
            }
            sync(request.link)
        } else if request.on == false {
            macList.removeAll { $0.link == request.link }
        }
        if request.now == true {
            guard macList.contains(where: { $0.link == request.link }) else { return "That album isn't synced" }
            sync(request.link)
        }
        return nil
    }

    /// A sync on the Studio Mac: the playlist is listed for 2 seconds, and Road Trip gets the songs that it lacks,
    /// which the folder sync brings over.
    private static func sync(_ link: String) {
        guard let index = macList.firstIndex(where: { $0.link == link }), macList[index].syncing != true else { return }
        macList[index].syncing = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard let index = macList.firstIndex(where: { $0.link == link }) else { return }
            let added = PlaylistFeed.playlistID(of: link) == PlaylistFeed.playlistID(of: Self.link) ? join() : []
            macList[index].syncing = nil
            macList[index].added = added.count
            macList[index].error = nil
            macList[index].listed = Date().timeIntervalSince1970
            macList[index].videos = PlaylistSyncStore.union(macList[index].videos, added)
        }
    }

    /// The songs of the playlist that the library lacks join it, numbered after the album's songs. Their videos.
    private static func join() -> [String] {
        guard let library = AppModel.shared?.library else { return [] }
        var videos: [String] = []
        var next = (library.localSongs.filter { $0.albumSourceLink == link }.map(\.trackNumber).max() ?? 0) + 1
        for index in playlist.indices where !library.localSongs.contains(where: { $0.sourceLink == watch(index) }) {
            library.localSongs.append(song(index, track: next))
            videos.append(video(index))
            next += 1
        }
        return videos
    }

    /// The playlist as a read of its link gives it.
    static var details: MacWire.LinkDetails {
        let entries = playlist.indices.map { index in
            MacWire.LinkDetails.Entry(title: playlist[index].title, artist: artist, duration: playlist[index].duration, cover: nil, link: watch(index))
        }
        return MacWire.LinkDetails(kind: .list, site: "YouTube", title: album, artist: "Ada Vale", link: link, count: entries.count, entries: entries)
    }

    /// A sync on the iPhone without a Mac: the songs that the album lacks download one by one.
    static func addOnIPhone(_ details: MacWire.LinkDetails, link: URL, sync: PlaylistAlbumSync,
                            progress: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus {
        let entries = sync.entries(of: details.entries ?? [])
        // The album's files aren't on disk in a mock launch, so the new songs are numbered after the library's.
        let first = (AppModel.shared?.library.localSongs.filter { $0.albumSourceLink == Self.link }.map(\.trackNumber).max() ?? 0) + 1
        var status = AlbumStatus(id: UUID().uuidString, link: link.absoluteString, title: sync.album, artist: sync.artist, synced: true,
                                 folder: sync.folder)
        status.list(entries.map { ($0.title, $0.link) })
        progress(status)
        for (index, entry) in entries.enumerated() {
            status.downloading(index)
            progress(status)
            try await Task.sleep(for: .milliseconds(600))
            status.finished(index, file: sync.folder + "/" + AlbumNames.fileName(title: entry.title, track: first + index))
            progress(status)
            if let position = playlist.indices.first(where: { watch($0) == entry.link }) {
                AppModel.shared?.library.localSongs.append(song(position, track: first + index))
            }
        }
        status.done = true
        status.progress = 1
        return status
    }
}
