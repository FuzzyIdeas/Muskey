import Foundation
import Observation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVLibrary")

/// The library of the Mac that an iPhone shared with this TV: its songs as the Mac lists them at `/api/library`, grouped
/// into albums as the iPhone groups them (AlbumGrouping), in the order picked under the flow, Smart by default. The
/// albums of the top shelf come first and the bottom shelf's last, as in the iPhone's vinyl cabinet, from the lists that
/// the Mac shares with its iPhones and iPads (`/api/shelves`), which a held click on an album changes here too. The
/// Mac's recordings stand before them in the Recordings box (`GET /api/recordings`), and the presets between the box and
/// the top shelf (TVPresets). The covers come from the Mac too, and the artwork store keeps, trims and styles them as on
/// the iPhone. The listing is kept in the caches, so the albums show at launch before the Mac answers.
@MainActor @Observable
final class TVLibrary: CoverSupply, CoverSources {
    enum Phase: Equatable {
        /// No Mac was shared with this TV yet.
        case noMac
        case loading
        case ready
        /// The Mac didn't answer, and the albums are the ones of its last listing, if any.
        case unreachable
    }

    let artwork = ArtworkStore()
    /// The flow's position and the cover turned over to its tracks, kept while Now Playing covers the library.
    let flow = SleeveFlowModel()
    private(set) var phase = Phase.noMac
    /// The Mac whose albums show.
    private(set) var mac: MacInfo?
    /// The albums in the order that the flow shows them: the top shelf's, oldest first, then the others in the order
    /// picked, then the bottom shelf's, newest first. The hidden ones are left out.
    private(set) var albums: [Album] = []
    /// How many albums at the start of `albums` stand on the top shelf, and how many at its end on the bottom shelf.
    private(set) var shelfCount = 0
    private(set) var bottomCount = 0
    /// The Mac's recordings, newest first, as the songs of an album, which the Recordings box before the top shelf holds.
    private(set) var recordings: Album?
    /// The box that the flow and the grid show for the recordings, while the Mac has any.
    private(set) var recordingsBox: RecordingsBox?
    /// The presets, which stand between the box and the top shelf.
    let presets = TVPresets()
    private(set) var order: AlbumOrder
    /// The vinyl cabinet or the grid, picked under the flow.
    private(set) var view: AlbumView
    /// Goes up with each new order, so the flow goes back to its first album.
    private(set) var draws = 0
    /// The Mac answered the last request, so a cover that it didn't give is missing.
    private(set) var answers = false
    /// The track that the clicks up and down move to on the back of the turned cover.
    var backTrack = 0
    /// An album that a Top Shelf item opened, which the flow brings to the front once the library shows.
    private(set) var shownAlbumID: String?

    @ObservationIgnored private let macs: TVMacs
    /// Every album, by artist in A–Z, as the grouping gives them.
    @ObservationIgnored private var all: [Album] = []
    @ObservationIgnored private var drawn: [String] = []
    /// The Mac's own entry of each song, by the song's id, with the id that `/api/file` takes.
    @ObservationIgnored private var entries: [String: MacWire.LibrarySong] = [:]
    /// The Mac's entry of each recording, by the id of its song.
    @ObservationIgnored private var recordingEntries: [String: MacWire.Recording] = [:]
    @ObservationIgnored private var recordingsTask: Task<Void, Never>?
    /// The shelves and the hidden albums of `--mock-library`, with the changes made to them on the TV.
    @ObservationIgnored var mockMarks = ShelfMarks()
    /// The lists go to the Mac now, and go again after it because they changed meanwhile.
    @ObservationIgnored private var shelvesSending = false
    @ObservationIgnored private var shelvesAgain = false
    /// The albums that have a cover in one of their songs, by album id.
    @ObservationIgnored private var covered: Set<String> = []
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let defaults = UserDefaults.standard
    /// The plays of each album on this TV, for the Smart order: every play, and the plays of lately with the time of
    /// the last one, as the iPhone counts them.
    @ObservationIgnored private var plays: [String: Int]
    @ObservationIgnored private var playTimes: [String: [Double]]

    init(macs: TVMacs) {
        self.macs = macs
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
        order = UserDefaults.standard.string(forKey: "albumOrder").flatMap(AlbumOrder.init(rawValue:)) ?? .smart
        let grid = UserDefaults.standard.string(forKey: "albumView").flatMap(AlbumView.init(rawValue:)) == .grid
        let mockGrid = TVMockLibrary.argument("--mock-grid") != nil || TVMockLibrary.argument("--mock-grid-open") != nil
        view = grid || mockGrid ? .grid : .cabinet
        plays = defaults.dictionary(forKey: "albumPlays") as? [String: Int] ?? [:]
        playTimes = defaults.dictionary(forKey: "albumPlayTimes") as? [String: [Double]] ?? [:]
        artwork.sources = self
        if TVMockLibrary.enabled {
            TVMockLibrary.fill(self)
            return
        }
        if let mac = macs.macs.first, let listing = Self.loadListing(mac.id) {
            self.mac = mac
            presets.open(mac.id)
            take(listing, of: mac)
            phase = .loading
        }
    }

    /// A Mac was shared with this TV, or the library shows again: the albums are asked for again.
    func refresh() {
        guard !TVMockLibrary.enabled else { return }
        guard let mac = macs.macs.first else {
            phase = .noMac
            return
        }
        if mac.id != self.mac?.id {
            self.mac = mac
            all = []
            albums = []
            shelfCount = 0
            bottomCount = 0
            drawn = []
            entries = [:]
            setRecordings([], of: mac.id)
            presets.open(mac.id)
            draws += 1
        }
        if albums.isEmpty { phase = .loading }
        refreshing?.cancel()
        refreshing = Task { [weak self] in await self?.load(mac) }
        recordingsTask?.cancel()
        recordingsTask = Task { [weak self] in await self?.loadRecordings(mac) }
    }

    private func load(_ mac: MacInfo) async {
        do {
            let data = try await get("/api/library", mac: mac)
            let listing = try JSONDecoder().decode(MacWire.Library.self, from: data)
            guard !Task.isCancelled, self.mac?.id == mac.id else { return }
            take(listing, of: mac)
            phase = .ready
            Self.keep(data, of: mac.id)
            await exchangeShelves(mac)
            await loadPresets(mac)
            guard !Task.isCancelled else { return }
            // The Mac reads the tags of new files in the background, and says how many it hasn't read yet.
            if listing.pending > 0 {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                await load(mac)
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            log.error("the library didn't load: \(error.localizedDescription, privacy: .public)")
            phase = .unreachable
        }
    }

    private func take(_ listing: MacWire.Library, of mac: MacInfo) {
        var songs: [Song] = []
        var entries: [String: MacWire.LibrarySong] = [:]
        var covered: Set<String> = []
        for entry in listing.songs {
            let song = entry.song(macID: mac.id)
            songs.append(song)
            entries[song.id] = entry
            if entry.cover || entry.albumPicture != nil { covered.insert(song.albumID) }
        }
        self.entries = entries
        self.covered = covered
        let shelves = AlbumShelves.shelves(of: songs)
        songs = AlbumGrouping.marked(songs, own: AlbumGrouping.ownCovers(songs, shelves: shelves))
        all = AlbumGrouping.artists(of: songs, shelves: shelves).flatMap(\.albums)
        // Another cover was picked for an album on the Mac, an iPhone or an iPad.
        let picked = CoverPicks.changed(in: all)
        for id in picked { artwork.forget(id) }
        if !picked.isEmpty { coverEdits += 1 }
        arrange()
    }

    // MARK: Recordings

    /// The Mac's recordings, which an older Mac doesn't list. They stay as they were while the Mac doesn't answer.
    private func loadRecordings(_ mac: MacInfo) async {
        do {
            let data = try await get("/api/recordings", mac: mac)
            let list = try JSONDecoder().decode([MacWire.Recording].self, from: data)
            guard !Task.isCancelled, self.mac?.id == mac.id else { return }
            setRecordings(list, of: mac.id)
        } catch let error as URLError where error.code == .badServerResponse {
            guard !Task.isCancelled, self.mac?.id == mac.id else { return }
            setRecordings([], of: mac.id)
        } catch {
            log.error("the recordings didn't load: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The recordings as the songs of the album that the Recordings box holds: each named as on the Mac, with the day it
    /// was recorded in the artist's place, which the rows on the back of the box and Now Playing show under the name.
    func setRecordings(_ list: [MacWire.Recording], of macID: String) {
        let sorted = list.sorted { $0.date > $1.date }
        let count = sorted.count == 1 ? "1 recording" : "\(spacedCount(sorted.count)) recordings"
        var entries: [String: MacWire.Recording] = [:]
        let songs = sorted.enumerated().map { i, recording in
            let date = Date(timeIntervalSince1970: recording.date)
            let song = Song(id: "recording:\(macID):\(recording.id)", source: .mac(macID: macID, songID: recording.id), title: recording.name,
                            artist: SessionSleeveSource.longDate(date), album: "Recordings", trackNumber: i + 1, discNumber: 1,
                            duration: recording.duration, size: 0, key: nil, bpm: nil, melodyLow: nil, melodyHigh: nil, contentHash: nil,
                            untagged: false, albumFromFolder: false, downloadedAlone: false, added: date)
            entries[song.id] = recording
            return song
        }
        recordingEntries = entries
        let album = songs.isEmpty ? nil : Album(id: RecordingsBox.flipID, title: "Recordings", artist: count, songs: songs)
        guard album != recordings else { return }
        recordings = album
        recordingsBox = RecordingsBox(songs.map { song in
            StudioRecording(id: song.id, name: song.title, duration: song.duration, date: song.added ?? .distantPast, unsaved: false,
                            file: nil, peaks: [])
        })
    }

    // MARK: Presets

    /// The Mac's presets, and how its songs sound when that changed since the last answer. Both stay as they were while the
    /// Mac doesn't answer.
    private func loadPresets(_ mac: MacInfo) async {
        do {
            // Once the ones of the last launch are read, which would take the place of the Mac's.
            let version = await presets.version
            // What was said about a song while the Mac was away goes to it now.
            if try presets.take(list: await get("/api/presets", mac: mac), of: mac.id) { await sendPresets(mac) }
            await loadPresetArt(mac)
            // An older Mac has none, and the queues go by the sound of the songs then.
            if let ties = try? await get("/api/presets/ties", mac: mac) { presets.take(ties: ties, of: mac.id) }
            if let names = try? await get("/api/presets/names", mac: mac) { presets.take(names: names, of: mac.id) }
            let query = version.isEmpty ? [] : [URLQueryItem(name: "version", value: version)]
            // The measures of a large library are megabytes, so this answer gets as long as on the iPhone.
            try await presets.take(measures: await get("/api/sounds", query: query, timeout: 60, mac: mac), of: mac.id)
        } catch let error as URLError where error.code == .badServerResponse {
            // An older Mac.
        } catch {
            log.error("the presets didn't load: \(error.localizedDescription, privacy: .public)")
        }
    }

    @ObservationIgnored private var presetsSending = false
    @ObservationIgnored private var presetsAgain = false

    /// Likes or excludes a song of a preset, here and on the Mac, which tells its other devices.
    func judge(_ song: SongPreset.Example, _ kind: SongPreset.Verdict.Kind?, in id: String) {
        presets.judge(song, kind, in: id)
        guard let mac else { return }
        Task { await sendPresets(mac) }
    }

    /// Sends the presets to the Mac, which keeps the newest of everything that was said about each song, and takes its list
    /// back. While the Mac is away, they wait for the next refresh.
    private func sendPresets(_ mac: MacInfo) async {
        guard !TVMockLibrary.enabled else { return }
        guard !presetsSending else {
            presetsAgain = true
            return
        }
        presetsSending = true
        defer { presetsSending = false }
        repeat {
            presetsAgain = false
            guard self.mac?.id == mac.id, let body = try? JSONEncoder().encode(presets.list),
                  let answer = try? await send("/api/presets", body: body, mac: mac) else { return }
            _ = try? presets.take(list: answer, of: mac.id)
        } while presetsAgain
    }

    /// The painted covers of the presets, which stay in the caches. An older Mac has none.
    private func loadPresetArt(_ mac: MacInfo) async {
        for id in Set(presets.list.shown.compactMap { $0.art?.id }) where !PresetArt.has(id) {
            guard let picture = try? await get("/api/presets/art", query: [URLQueryItem(name: "id", value: id)], timeout: 60, mac: mac) else { continue }
            PresetArt.keep(picture, expected: id)
        }
    }

    // MARK: Order

    func setView(_ new: AlbumView) {
        guard new != view else { return }
        view = new
        // Screenshots with `--mock-library` leave the view of the next launch as it was.
        if !TVMockLibrary.enabled { defaults.set(new.rawValue, forKey: "albumView") }
    }

    /// An iPhone sent other shelves or other hidden albums with a song, or the Mac's lists changed.
    func shelvesChanged() { arrange() }

    /// The shelves and the hidden albums: the lists that the Mac shares, or before the Mac or a newer iPhone gave them, the
    /// ones that the iPhone handed over last.
    private var marks: ShelfMarks {
        if TVMockLibrary.enabled { return mockMarks }
        guard let mac else { return ShelfMarks() }
        return macs.marks[mac.id] ?? macs.shelves[mac.id].map(Self.marks(of:)) ?? ShelfMarks()
    }

    /// The lists that an iPhone handed over, as changes: each album of the top shelf at the time it was put there, and the
    /// hidden ones in their order, older than any change.
    private static func marks(of shelves: TVHandoff.Shelves) -> ShelfMarks {
        ShelfMarks.migrated(top: shelves.top, hiddenInOrder: shelves.hidden.reversed().map { (id: $0, title: nil, artist: nil) })
    }

    /// The album stands on the top shelf.
    func isShelved(_ album: Album) -> Bool { marks.topTime(of: album.id) != nil }

    /// The album stands on the bottom shelf.
    func isLowered(_ album: Album) -> Bool { marks.bottomTime(of: album.id) != nil }

    /// Puts an album on a shelf, takes it off or hides it, from a held click on the album: the albums move at once, and the
    /// Mac gets the change, which its iPhones and iPads get from it.
    func change(_ album: Album, _ change: TVShelfChange) {
        let now = Date().timeIntervalSince1970
        let title = album.title, artist = album.untagged ? nil : album.artist
        func apply(_ marks: inout ShelfMarks) {
            switch change {
            case let .top(on): marks.setTop(album.id, on, at: now, title: title, artist: artist)
            case let .bottom(on): marks.setBottom(album.id, on, at: now, title: title, artist: artist)
            case .hide: marks.setHidden(album.id, true, at: now, title: title, artist: artist)
            }
        }
        if TVMockLibrary.enabled {
            apply(&mockMarks)
            return arrange()
        }
        guard let mac else { return }
        var marks = marks
        apply(&marks)
        macs.merge(marks, of: mac.id)
        arrange()
        log.info("\(String(describing: change), privacy: .public) for an album, sent to the Mac")
        Task { await exchangeShelves(mac) }
    }

    /// Sends this TV's lists to the Mac, which keeps the newer change of each album, and takes the Mac's lists back. An
    /// older Mac doesn't share them, and the library goes on with the iPhone's.
    private func exchangeShelves(_ mac: MacInfo) async {
        guard !TVMockLibrary.enabled else { return }
        guard !shelvesSending else {
            shelvesAgain = true
            return
        }
        shelvesSending = true
        defer { shelvesSending = false }
        repeat {
            shelvesAgain = false
            let sent = macs.marks[mac.id] ?? ShelfMarks()
            guard let body = try? JSONEncoder().encode(sent),
                  let data = try? await send("/api/shelves", body: body, mac: mac),
                  let answer = try? JSONDecoder().decode(ShelfMarks.self, from: data),
                  self.mac?.id == mac.id
            else { return }
            macs.merge(answer, of: mac.id)
            arrange()
        } while shelvesAgain
    }

    /// The albums of the top shelf, oldest first.
    var shelfAlbums: ArraySlice<Album> { albums.prefix(shelfCount) }
    /// The albums in the order picked, between the two shelves.
    var orderedAlbums: ArraySlice<Album> { albums[min(shelfCount, albums.count) ..< max(shelfCount, albums.count - bottomCount)] }
    /// The albums of the bottom shelf, newest first.
    var bottomAlbums: ArraySlice<Album> { albums.suffix(bottomCount) }

    func setOrder(_ new: AlbumOrder) {
        guard new != order || new.draws else { return }
        order = new
        defaults.set(new.rawValue, forKey: "albumOrder")
        drawn = []
        arrange()
        draws += 1
    }

    /// The albums of the top shelf in the order that they were put there, the other albums in the order picked, and the
    /// albums of the bottom shelf, newest first. A draw of Smart or Random stays until another order is picked, and the albums that
    /// came after it go at its end, as on the iPhone. The albums of both shelves stay out of the draws, so they only come
    /// up from their shelf.
    private func arrange() {
        let marks = marks, hiddenIDs = marks.hiddenTimes
        var top: [(album: Album, time: Double)] = [], low = top, rest: [Album] = [], hidden: [Album] = []
        for album in all {
            if hiddenIDs[album.id] != nil {
                hidden.append(album)
            } else if let time = marks.topTime(of: album.id) {
                top.append((album, time))
            } else if let time = marks.bottomTime(of: album.id) {
                low.append((album, time))
            } else {
                rest.append(album)
            }
        }
        let shelf = top.sorted { $0.time < $1.time }.map(\.album)
        let bottom = low.sorted { $0.time > $1.time }.map(\.album)
        let ordered: [Album]
        switch order {
        case .alphabetical:
            ordered = rest
        case .added:
            ordered = AlbumOrder.recentlyAdded(rest)
        case .smart, .random:
            if drawn.isEmpty {
                let now = Date()
                drawn = AlbumOrder.draw(rest, order) { [self] in signals(of: $0, now: now) }
            }
            ordered = AlbumOrder.arrange(rest, drawn: drawn)
        }
        shelfCount = shelf.count
        bottomCount = bottom.count
        albums = shelf + ordered + bottom
        presets.use(Dictionary(presetSongs.compactMap { song in entry(of: song).map { (song.id, TVPresets.Listed(entry: $0, bpm: song.bpm)) } },
                               uniquingKeysWith: { first, _ in first }))
        // Before the albums are listed, the hidden ones aren't known by name.
        if let mac, !TVMockLibrary.enabled, !all.isEmpty { TVShelfStore.hide(hidden, of: mac.id) }
    }

    /// What the Smart order knows about an album: its plays on this TV and when its newest song came to the Mac.
    private func signals(of album: Album, now: Date) -> SmartOrder.Signals {
        let time = playTimes[album.id]
        return SmartOrder.Signals(plays: plays[album.id] ?? 0, recentPlays: recentPlays(time, now: now),
                                  lastPlayed: time.flatMap { $0.count == 2 ? Date(timeIntervalSince1970: $0[1]) : nil },
                                  arrived: album.songs.compactMap(\.added).max(), artist: album.artist)
    }

    private func recentPlays(_ time: [Double]?, now: Date) -> Double {
        guard let time, time.count == 2 else { return 0 }
        return SmartOrder.decayed(time[0], since: Date(timeIntervalSince1970: time[1]), now: now)
    }

    /// A song of the album started playing on the TV.
    func countPlay(of albumID: String) {
        // The recordings are no album of the Smart order.
        guard albumID != RecordingsBox.flipID else { return }
        let now = Date()
        plays[albumID, default: 0] += 1
        playTimes[albumID] = [recentPlays(playTimes[albumID], now: now) + 1, now.timeIntervalSince1970]
        defaults.set(plays, forKey: "albumPlays")
        defaults.set(playTimes, forKey: "albumPlayTimes")
    }

    // MARK: Songs

    func album(id: String) -> Album? { id == RecordingsBox.flipID ? recordings : albums.first { $0.id == id } }

    /// Opens the library on the album, over Now Playing.
    func show(_ albumID: String) { shownAlbumID = albumID }

    /// The album that a Top Shelf item opened, once: the flow stands on it.
    func takeShownAlbum() -> String? {
        defer { shownAlbumID = nil }
        return shownAlbumID
    }

    /// The album that lists the song, Singles and Live included.
    func album(of entry: String) -> Album? {
        albums.first { $0.songs.contains { self.entry(of: $0) == entry } }
    }

    /// The Mac's id of the song, which the player plays it by.
    func entry(of song: Song) -> String? {
        if song.macID == TVMockLibrary.macID { return TVPlayer.mockEntry + song.id }
        if let recording = recordingEntries[song.id] { return TVPlayer.recordingEntry + recording.id }
        return entries[song.id]?.id
    }

    /// The song that the Mac has under this id.
    func song(of entry: String) -> Song? {
        albums.lazy.flatMap(\.songs).first { self.entry(of: $0) == entry }
    }

    /// The timing of the lyrics in the tags of the Mac's song with this id.
    func lyricsTiming(of entry: String) -> LyricsTiming? {
        LyricsTiming(text: entries.values.first { $0.id == entry }?.lyricsTiming)
    }

    /// The song as the TV's player takes it, with the Mac's id of the song.
    func handoff(_ song: Song) -> TVHandoff.Song? {
        if song.macID == TVMockLibrary.macID { return TVMockLibrary.handoff(song) }
        if let recording = recordingEntries[song.id] {
            return TVHandoff.Song(entry: TVPlayer.recordingEntry + recording.id, title: song.title, artist: song.artist, album: song.album,
                                  duration: song.duration, ext: recording.ext.isEmpty ? nil : recording.ext, cover: nil, key: nil, bpm: nil)
        }
        guard let entry = entries[song.id] else { return nil }
        let ext = (entry.path as NSString).pathExtension
        return TVHandoff.Song(entry: entry.id, title: song.title, artist: song.artist, album: song.album,
                              duration: song.duration > 0 ? song.duration : entry.duration, ext: ext.isEmpty ? nil : ext, cover: nil,
                              key: song.key.flatMap(MusicKey.init), bpm: song.bpm)
    }

    // MARK: Covers

    /// Goes up when an album gets another cover, so the views ask for their covers again.
    private(set) var coverEdits = 0

    var coverRound: String { "\(coverEdits)|\(answers)" }

    func coverRequest(_ song: Song?) -> String {
        guard let song else { return "" }
        return song.coverID + (answers ? "|answers" : "|away") + (coverEdits == 0 ? "" : "|\(coverEdits)")
    }

    func coverData(for song: Song) async throws -> Data? {
        if TVMockLibrary.enabled { return TVMockLibrary.cover(for: song) }
        guard let mac, song.macID == mac.id, covered.contains(song.albumID) else { return nil }
        if song.coverOfShelf != nil {
            guard let entry = entries[song.id] else { return nil }
            return try await cover("/api/cover/\(entry.id)", query: [URLQueryItem(name: "album", value: "1")], mac: mac)
        }
        if song.ownCover == true, let entry = entries[song.id], entry.cover, let data = try await cover("/api/cover/\(entry.id)", mac: mac) { return data }
        let query = [URLQueryItem(name: "artist", value: song.albumOwner), URLQueryItem(name: "album", value: song.album)]
        return try await cover("/api/albumcover", query: query, mac: mac)
    }

    /// Nil when the Mac answered that there is no cover. Throws when it didn't answer.
    private func cover(_ path: String, query: [URLQueryItem] = [], mac: MacInfo) async throws -> Data? {
        do { return try await get(path, query: query, mac: mac) } catch let error as URLError where error.code == .badServerResponse { return nil }
    }

    func asked(_ song: Song) -> Bool { answers || TVMockLibrary.enabled }
    func shelf(of _: Song) -> AlbumShelf? { nil }
    func pictureData(of _: Song, shelf _: AlbumShelf) async -> Data? { nil }
    var picturesAllowed: Bool { false }

    // MARK: Requests

    private func get(_ path: String, query: [URLQueryItem] = [], timeout: TimeInterval? = nil, mac: MacInfo) async throws -> Data {
        try await send(path, query: query, body: nil, timeout: timeout, mac: mac)
    }

    /// A request to the Mac: a GET, or a POST of `body` as JSON.
    private func send(_ path: String, query: [URLQueryItem] = [], body: Data?, timeout: TimeInterval? = nil, mac: MacInfo) async throws -> Data {
        guard let route = await macs.route(for: mac, hint: nil) else {
            setAnswers(false)
            throw URLError(.cannotConnectToHost)
        }
        var components = URLComponents(url: route.base, resolvingAgainstBaseURL: false)!
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        // URLComponents leaves + as it is, and the Mac reads it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue(mac.key, forHTTPHeaderField: MacReach.keyHeader)
        if let timeout { request.timeoutInterval = timeout }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            setAnswers(true)
            guard status == 200 else { throw URLError(.badServerResponse) }
            return data
        } catch let error as URLError where error.code != .badServerResponse && error.code != .cancelled {
            macs.forgetRoute(of: mac)
            setAnswers(false)
            throw error
        }
    }

    /// The name of this TV on the network, which is its name on the Mac too.
    @ObservationIgnored var tvName: String?

    /// Music starts or stopped on this TV. The Mac switches the TV to the speaker picked for music, and back.
    func tellMusic(playing: Bool) {
        guard let mac, let tvName, let body = try? JSONEncoder().encode(["tv": tvName, "playing": playing ? "true" : "false"]) else { return }
        Task { _ = try? await send("/api/tv/music", body: body, timeout: 20, mac: mac) }
    }

    private func setAnswers(_ now: Bool) {
        guard now != answers else { return }
        answers = now
        // Covers that weren't there while the Mac was away are asked for again.
        if now { artwork.retryMissing() }
    }

    // MARK: Listing on disk

    private static func listingURL(_ id: String) -> URL { cacheURL("listing-", of: id) }

    /// The file of what a Mac answered, in the caches.
    nonisolated static func cacheURL(_ prefix: String, of id: String) -> URL {
        let name = id.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Library/\(prefix)\(name).json")
    }

    private static func keep(_ data: Data, of id: String) {
        let url = listingURL(id)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private static func loadListing(_ id: String) -> MacWire.Library? {
        (try? Data(contentsOf: listingURL(id))).flatMap { try? JSONDecoder().decode(MacWire.Library.self, from: $0) }
    }

    // MARK: Mock

    /// The albums of `--mock-library`, for screenshots without a Mac.
    func mock(albums: [Album], mac: MacInfo) {
        self.mac = mac
        all = albums
        answers = true
        arrange()
        phase = .ready
    }
}

/// A change of an album's place on the TV: on or off a shelf, or hidden. Settings on the iPhone and the Hidden tab on the Mac
/// show a hidden album again.
enum TVShelfChange: Equatable {
    case top(Bool)
    case bottom(Bool)
    case hide
}
