import Foundation

/// The songs that Muskey Player played last, files and links, the newest first. They show on the back of the record
/// while nothing plays, and a click plays one again. Kept in the defaults as `recentSongs`. Main thread only.
enum RecentSongs {
    struct Entry: Codable {
        /// The file, or the link that a song was downloaded from.
        var url: URL
        /// The download of a link, with the title, artist and cover that the download found. Nil for a file, whose
        /// details are read from the file.
        var song: FilePlayer.Song?
        var played: Date
    }

    static let limit = 20
    private static let key = "recentSongs"

    /// The songs played last. A file that is gone is left out, and a link whose download is gone stays, since it
    /// downloads again.
    static func load() -> [Entry] {
        let entries = stored ?? seed()
        // A file on a network volume is taken as there: asking a server that went away blocks for as long as the
        // mount takes to give up, and this runs on the main thread whenever the HUD shows Recents.
        return entries.filter { !$0.url.isFileURL || Volumes.remote($0.url.path) || FileManager.default.fileExists(atPath: $0.url.path) }
    }

    /// Muskey Player started a song: it moves to the top of the list.
    static func add(_ url: URL, song: FilePlayer.Song?) {
        var entries = stored ?? seed()
        entries.removeAll { same($0.url, url) }
        entries.insert(Entry(url: url, song: url.isFileURL ? nil : song, played: Date()), at: 0)
        save(Array(entries.prefix(limit)))
    }

    static func remove(_ url: URL) {
        save((stored ?? seed()).filter { !same($0.url, url) })
    }

    /// A song file moved after an edit of its tags, and stays in the list at its new place.
    static func moved(from: URL, to: URL) {
        guard var entries = stored, entries.contains(where: { same($0.url, from) || $0.url.path == from.path }) else { return }
        for i in entries.indices where same(entries[i].url, from) || entries[i].url.path == from.path {
            entries[i].url = to
        }
        save(entries)
    }

    /// An empty list is kept as one, so the seed of downloaded links doesn't fill it again.
    static func clear() {
        save([])
    }

    private static var stored: [Entry]? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) }
    }

    private static func save(_ entries: [Entry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    /// Before the first song is kept, the list starts with the links downloaded before, so it isn't empty after an
    /// update. Muskey kept no list of the files it played.
    private static func seed() -> [Entry] {
        LinkCache().recent(limit).map { Entry(url: $0.link, song: $0.song, played: Date.distantPast) }
    }

    /// A dropped file and the same file opened by its path can name it through /private/tmp and /tmp.
    static func same(_ a: URL, _ b: URL) -> Bool {
        guard a.isFileURL, b.isFileURL else { return a.absoluteString == b.absoluteString }
        return a.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path
    }
}

/// How many times Muskey Player started each song file, by path, for the Smart order of the vinyl cabinet. The iPhone
/// counts the songs of each album that start playing in the same way. Kept in the defaults as `songPlays`. Main thread
/// only.
enum SongPlays {
    private static let key = "songPlays"
    private static let limit = 5000
    private static var counts: [String: Int] = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
    /// When each file played last and its plays counted with less weight the older they are, as `[score, last]` with
    /// the score as it was at `last` (seconds since 1970). Kept in the defaults as `songPlayTimes`.
    private static let timesKey = "songPlayTimes"
    private static var times: [String: [Double]] = loadTimes()

    /// The play times, or the first ones when Muskey kept none yet: one play for each song in Recents, at the date it
    /// played last, so the songs played just before the update count as played lately.
    private static func loadTimes() -> [String: [Double]] {
        if let stored = UserDefaults.standard.dictionary(forKey: timesKey) as? [String: [Double]] { return stored }
        var first: [String: [Double]] = [:]
        for (path, played) in recentDates() where played > .distantPast {
            first[path] = [1, played.timeIntervalSince1970]
        }
        UserDefaults.standard.set(first, forKey: timesKey)
        return first
    }

    static func add(_ url: URL, at now: Date = Date()) {
        guard url.isFileURL else { return }
        let path = url.standardizedFileURL.path
        counts[path, default: 0] += 1
        // The songs played least go first, once the list is longer than any library plays through.
        if counts.count > limit {
            for (path, _) in counts.sorted(by: { $0.value < $1.value }).prefix(counts.count - limit) { counts[path] = nil }
        }
        UserDefaults.standard.set(counts, forKey: key)
        times[path] = [recent(times[path], now: now) + 1, now.timeIntervalSince1970]
        // The songs played longest ago go first.
        if times.count > limit {
            for (path, _) in times.sorted(by: { ($0.value.last ?? 0) < ($1.value.last ?? 0) }).prefix(times.count - limit) { times[path] = nil }
        }
        UserDefaults.standard.set(times, forKey: timesKey)
    }

    /// A song file moved after an edit of its tags, and keeps its plays.
    static func moved(from: URL, to: URL) {
        let old = from.standardizedFileURL.path, new = to.standardizedFileURL.path
        if let plays = counts.removeValue(forKey: old) {
            counts[new, default: 0] += plays
            UserDefaults.standard.set(counts, forKey: key)
        }
        if let time = times.removeValue(forKey: old), time.count == 2 {
            let now = Date()
            let last = max(time[1], times[new]?.last ?? 0)
            times[new] = [recent(time, now: now) + recent(times[new], now: now), last]
            UserDefaults.standard.set(times, forKey: timesKey)
        }
    }

    private static func recent(_ time: [Double]?, now: Date) -> Double {
        guard let time, time.count == 2 else { return 0 }
        return SmartOrder.decayed(time[0], since: Date(timeIntervalSince1970: time[1]), now: now)
    }

    /// What the Smart order knows about an album: its plays, its plays of lately, and when it played last, from the
    /// counts and from Recents.
    static func signals(of album: MacAlbum, recents: [String: Date], now: Date) -> SmartOrder.Signals {
        var signals = SmartOrder.Signals(plays: of(album, recents: Set(recents.keys)), arrived: album.added, artist: album.artist)
        var last: Double?
        for song in album.songs {
            let path = song.url.standardizedFileURL.path
            if let time = times[path], time.count == 2 {
                signals.recentPlays += recent(time, now: now)
                last = max(last ?? 0, time[1])
            }
            if let played = recents[path] { last = max(last ?? 0, played.timeIntervalSince1970) }
        }
        signals.lastPlayed = last.map(Date.init(timeIntervalSince1970:))
        if !album.untagged { signals.genres = ArtistGenres.shared.genres(of: album.artist) }
        return signals
    }

    /// The plays of an album's songs, and at least one for an album with a song in Recents, which covers the songs
    /// played before Muskey counted them.
    static func of(_ album: MacAlbum, recents: Set<String>) -> Int {
        let paths = album.songs.map { $0.url.standardizedFileURL.path }
        let counted = paths.reduce(0) { $0 + (counts[$1] ?? 0) }
        if counted > 0 { return counted }
        return paths.contains(where: recents.contains) ? 1 : 0
    }

    /// The plays of every file counted, by path, for Jump to.
    static var all: [String: Int] { counts }

    /// The paths of the files in Recents, for `of(_:recents:)`.
    static func recentPaths() -> Set<String> {
        Set(recentDates().keys)
    }

    /// When each file in Recents played last, by path, for `signals(of:recents:now:)`.
    static func recentDates() -> [String: Date] {
        Dictionary(RecentSongs.load().lazy.filter(\.url.isFileURL).map { ($0.url.standardizedFileURL.path, $0.played) },
                   uniquingKeysWith: { max($0, $1) })
    }
}

/// Which paths are on a network volume, from the list of mounts that the kernel keeps, which answers at once also when
/// a server doesn't.
enum Volumes {
    private static var cache: (at: Date, remote: [String])?

    static func remote(_ path: String) -> Bool {
        if cache == nil || Date().timeIntervalSince(cache!.at) > 2 {
            var mounts: UnsafeMutablePointer<statfs>?
            let count = getmntinfo(&mounts, MNT_NOWAIT)
            var remote: [String] = []
            if let mounts, count > 0 {
                for mount in UnsafeBufferPointer(start: mounts, count: Int(count)) where mount.f_flags & UInt32(MNT_LOCAL) == 0 {
                    var name = mount.f_mntonname
                    let point = withUnsafePointer(to: &name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
                    if point != "/" { remote.append(point.hasSuffix("/") ? point : point + "/") }
                }
            }
            cache = (Date(), remote)
        }
        return cache?.remote.contains { path.hasPrefix($0) } ?? false
    }
}
