import Foundation

/// A sync of a playlist album on the iPhone, for Add Album: only the playlist's videos that the album lacks are added,
/// numbered after the album's last song, under the album's names and into its folder, as the Mac's sync adds them.
struct PlaylistAlbumSync: Equatable, Sendable {
    var album: String
    var artist: String
    /// The album's folder inside the Muskey folder, like `Various Artists/Road Trip`.
    var folder: String
    /// The videos that the album has or had, which never download again.
    var known: Set<String>
    /// The track number of the first new song: the one after the album's highest.
    var firstTrack: Int

    /// The songs of the playlist that the album lacks, in the playlist's order, each once. A song without a video id is
    /// left out, since the next sync couldn't tell whether the album has it.
    func entries(of entries: [MacWire.LinkDetails.Entry]) -> [MacWire.LinkDetails.Entry] {
        var seen = known
        return entries.filter { entry in
            guard let id = PlaylistFeed.videoID(of: entry.link) else { return false }
            return seen.insert(id).inserted
        }
    }

    /// The track number of the new song at `index` of the songs that `entries(of:)` kept.
    func track(_ index: Int) -> Int { firstTrack + index }

    /// How many songs the album holds once `count` new songs are added, which each new song's tags count.
    func tracks(adding count: Int) -> Int { firstTrack + count - 1 }
}

/// The synced playlist albums as the iPhone keeps them, in Application Support and never in the Muskey folder, which
/// the folder sync carries to the Mac. The Mac's list only says what is synced now, so the iPhone also keeps the
/// changes that the Mac hasn't heard of yet: an album turned on or off while no Mac answered, and the videos that the
/// iPhone added.
struct PlaylistSyncStore: Codable, Equatable, Sendable {
    var playlists: [PlaylistSync] = []
    /// Links of the albums turned on that the Mac doesn't list yet.
    var turnedOn: [String] = []
    /// Links of the albums turned off that the Mac may still list.
    var turnedOff: [String] = []
    /// The videos that the iPhone added to each album, by link, until the Mac lists them.
    var unsent: [String: [String]] = [:]
    /// The failure that each album's Sync button stopped showing after its ✕, by link.
    var dismissed: [String: String] = [:]

    /// The name of the device in `by` after a check on the iPhone.
    static let iPhone = "iPhone"

    func playlist(_ link: String) -> PlaylistSync? { playlists.first { $0.link == link } }

    /// The synced album with this playlist link or this folder. Links of one playlist differ in the parts that only say
    /// who shared them, so the playlists' ids are compared.
    func playlist(link: String?, folder: String?) -> PlaylistSync? {
        let id = link.flatMap(PlaylistFeed.playlistID(of:))
        if let id, let found = playlists.first(where: { PlaylistFeed.playlistID(of: $0.link) == id }) { return found }
        guard let folder, !folder.isEmpty else { return nil }
        return playlists.first { $0.folder == folder }
    }

    /// When the album's playlist was last read, its feed or the whole playlist.
    static func lastCheck(_ playlist: PlaylistSync) -> Double { max(playlist.checked ?? 0, playlist.listed ?? 0) }

    /// The failure that the album's Sync button shows: the last check's, until its ✕ dismisses it.
    func failure(_ link: String) -> String? {
        guard let error = playlist(link)?.error, dismissed[link] != error else { return nil }
        return error
    }

    // MARK: Changes on the iPhone

    mutating func turnOn(_ playlist: PlaylistSync) {
        if let index = playlists.firstIndex(where: { $0.link == playlist.link }) {
            playlists[index].album = playlist.album
            playlists[index].artist = playlist.artist
            playlists[index].folder = playlist.folder
        } else {
            playlists.append(playlist)
        }
        turnedOff.removeAll { $0 == playlist.link }
        if !turnedOn.contains(playlist.link) { turnedOn.append(playlist.link) }
    }

    mutating func turnOff(_ link: String) {
        playlists.removeAll { $0.link == link }
        turnedOn.removeAll { $0 == link }
        if !turnedOff.contains(link) { turnedOff.append(link) }
        unsent[link] = nil
        dismissed[link] = nil
    }

    /// The videos that a sync on the iPhone added or took from the library: the album knows them from now on, and the
    /// Mac is told about them once it answers.
    mutating func added(_ videos: [String], to link: String) {
        guard let index = playlists.firstIndex(where: { $0.link == link }) else { return }
        playlists[index].videos = Self.union(playlists[index].videos, videos)
        let sent = unsent[link] ?? []
        let new = Self.union(sent, videos)
        if !new.isEmpty { unsent[link] = new }
    }

    // MARK: The Mac's list

    /// The Mac's list with what only the iPhone knows. An album turned on that the Mac doesn't list yet stays, and one
    /// turned off stays away. An album that the Mac doesn't list and that wasn't turned on here was turned off on the
    /// Mac, so it goes. Each album keeps the videos of both sides, and the newest check's results: a check on the
    /// iPhone while the Mac was away is newer than the Mac's last one.
    func merged(with mac: PlaylistSyncList) -> PlaylistSyncStore {
        var result = self
        var merged: [PlaylistSync] = []
        for remote in mac.playlists where !turnedOff.contains(remote.link) && !merged.contains(where: { $0.link == remote.link }) {
            var entry = remote
            if let local = playlist(remote.link) {
                entry.videos = Self.union(remote.videos, local.videos)
                // The Mac's sync of a whole playlist records only when it listed it, so both of its times count.
                if local.by == Self.iPhone, (local.checked ?? 0) > Self.lastCheck(remote) {
                    entry.error = local.error
                    entry.added = local.added
                    entry.by = local.by
                    entry.count = local.count ?? remote.count
                }
                entry.checked = Self.later(remote.checked, local.checked)
                entry.listed = Self.later(remote.listed, local.listed)
            }
            merged.append(entry)
        }
        let listed = Set(mac.playlists.map(\.link))
        for local in playlists where turnedOn.contains(local.link) && !listed.contains(local.link) {
            var entry = local
            entry.syncing = nil
            merged.append(entry)
        }
        result.playlists = merged
        result.turnedOn = turnedOn.filter { !listed.contains($0) }
        result.turnedOff = turnedOff.filter { listed.contains($0) }
        var left: [String: [String]] = [:]
        for (link, videos) in unsent where merged.contains(where: { $0.link == link }) {
            // A video that the Mac lists was taken in. Only the Mac's own list tells that, not the merged one.
            let taken = Set(mac.playlists.first { $0.link == link }?.videos ?? [])
            let missing = videos.filter { !taken.contains($0) }
            if !missing.isEmpty { left[link] = missing }
        }
        result.unsent = left
        result.dismissed = dismissed.filter { link, error in merged.first { $0.link == link }?.error == error }
        return result
    }

    /// What the Mac is told after it answered `mac`, one request at a time: the albums turned off, the albums turned on
    /// that it doesn't list (with the album's folder, names and videos), and the videos that the iPhone added to the
    /// albums that it lists.
    func requests(for mac: PlaylistSyncList) -> [PlaylistSyncRequest] {
        let listed = Dictionary(mac.playlists.map { ($0.link, $0) }, uniquingKeysWith: { first, _ in first })
        var requests: [PlaylistSyncRequest] = []
        for link in turnedOff where listed[link] != nil {
            requests.append(PlaylistSyncRequest(link: link, on: false))
        }
        for link in turnedOn where listed[link] == nil {
            guard let local = playlist(link) else { continue }
            let videos = Self.union(local.videos, unsent[link] ?? [])
            requests.append(PlaylistSyncRequest(link: link, folder: local.folder, album: local.album, artist: local.artist, on: true,
                                                videos: videos.isEmpty ? nil : videos))
        }
        for (link, videos) in unsent.sorted(by: { $0.key < $1.key }) {
            guard let remote = listed[link], !turnedOff.contains(link) else { continue }
            let taken = Set(remote.videos)
            let left = videos.filter { !taken.contains($0) }
            if !left.isEmpty { requests.append(PlaylistSyncRequest(link: link, videos: left)) }
        }
        return requests
    }

    /// The Mac's list after a change that went to it: the albums that it syncs now are only in its answers.
    func withoutSyncing() -> PlaylistSyncStore {
        var result = self
        for index in result.playlists.indices { result.playlists[index].syncing = nil }
        return result
    }

    static func union(_ first: [String], _ second: [String]) -> [String] {
        var seen = Set(first)
        return first + second.filter { seen.insert($0).inserted }
    }

    private static func later(_ a: Double?, _ b: Double?) -> Double? {
        switch (a, b) {
        case let (a?, b?): max(a, b)
        case let (a?, nil): a
        case let (nil, b?): b
        case (nil, nil): nil
        }
    }
}
