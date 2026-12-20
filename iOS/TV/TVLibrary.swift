import Foundation
import Observation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVLibrary")

/// The library of the Mac that an iPhone shared with this TV: its songs as the Mac lists them at `/api/library`, grouped
/// into albums as the iPhone groups them (AlbumGrouping), in the order picked under the flow, Smart by default. The
/// covers come from the Mac too, and the artwork store keeps, trims and styles them as on the iPhone. The listing is
/// kept in the caches, so the albums show at launch before the Mac answers.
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
    /// The albums in the order that the flow shows them.
    private(set) var albums: [Album] = []
    private(set) var order: AlbumOrder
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
        plays = defaults.dictionary(forKey: "albumPlays") as? [String: Int] ?? [:]
        playTimes = defaults.dictionary(forKey: "albumPlayTimes") as? [String: [Double]] ?? [:]
        artwork.sources = self
        if TVMockLibrary.enabled {
            TVMockLibrary.fill(self)
            return
        }
        if let mac = macs.macs.first, let listing = Self.loadListing(mac.id) {
            self.mac = mac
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
            drawn = []
            entries = [:]
            draws += 1
        }
        if albums.isEmpty { phase = .loading }
        refreshing?.cancel()
        refreshing = Task { [weak self] in await self?.load(mac) }
    }

    private func load(_ mac: MacInfo) async {
        do {
            let data = try await get("/api/library", mac: mac)
            let listing = try JSONDecoder().decode(MacWire.Library.self, from: data)
            guard !Task.isCancelled, self.mac?.id == mac.id else { return }
            take(listing, of: mac)
            phase = .ready
            Self.keep(data, of: mac.id)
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
            if entry.cover { covered.insert(song.albumID) }
        }
        self.entries = entries
        self.covered = covered
        all = AlbumGrouping.artists(of: songs, shelves: AlbumShelves.shelves(of: songs)).flatMap(\.albums)
        arrange()
    }

    // MARK: Order

    func setOrder(_ new: AlbumOrder) {
        guard new != order || new.draws else { return }
        order = new
        defaults.set(new.rawValue, forKey: "albumOrder")
        drawn = []
        arrange()
        draws += 1
    }

    /// The albums in the order picked. A draw of Smart or Random stays until another order is picked, and the albums
    /// that came after it go at its end, as on the iPhone.
    private func arrange() {
        switch order {
        case .alphabetical:
            albums = all
        case .added:
            albums = AlbumOrder.recentlyAdded(all)
        case .smart, .random:
            if drawn.isEmpty {
                let now = Date()
                drawn = AlbumOrder.draw(all, order) { [self] in signals(of: $0, now: now) }
            }
            albums = AlbumOrder.arrange(all, drawn: drawn)
        }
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
        let now = Date()
        plays[albumID, default: 0] += 1
        playTimes[albumID] = [recentPlays(playTimes[albumID], now: now) + 1, now.timeIntervalSince1970]
        defaults.set(plays, forKey: "albumPlays")
        defaults.set(playTimes, forKey: "albumPlayTimes")
    }

    // MARK: Songs

    func album(id: String) -> Album? { albums.first { $0.id == id } }

    /// Opens the library on the album, over Now Playing.
    func show(_ albumID: String) { shownAlbumID = albumID }

    /// The album that a Top Shelf item opened, once: the flow stands on it.
    func takeShownAlbum() -> String? {
        defer { shownAlbumID = nil }
        return shownAlbumID
    }

    func album(at index: Int) -> Album? { albums.indices.contains(index) ? albums[index] : nil }

    /// The album that lists the song, Singles and Live included.
    func album(of entry: String) -> Album? {
        albums.first { $0.songs.contains { self.entry(of: $0) == entry } }
    }

    /// The Mac's id of the song, which the player plays it by.
    func entry(of song: Song) -> String? {
        song.macID == TVMockLibrary.macID ? TVPlayer.mockEntry + song.id : entries[song.id]?.id
    }

    /// The song as the TV's player takes it, with the Mac's id of the song.
    func handoff(_ song: Song) -> TVHandoff.Song? {
        if song.macID == TVMockLibrary.macID { return TVMockLibrary.handoff(song) }
        guard let entry = entries[song.id] else { return nil }
        let ext = (entry.path as NSString).pathExtension
        return TVHandoff.Song(entry: entry.id, title: song.title, artist: song.artist, album: song.album,
                              duration: song.duration > 0 ? song.duration : entry.duration, ext: ext.isEmpty ? nil : ext, cover: nil,
                              key: song.key.flatMap(MusicKey.init), bpm: song.bpm)
    }

    // MARK: Covers

    func coverRequest(_ song: Song?) -> String {
        guard let song else { return "" }
        return song.coverID + (answers ? "|answers" : "|away")
    }

    func coverData(for song: Song) async -> Data? {
        if TVMockLibrary.enabled { return TVMockLibrary.cover(for: song) }
        guard let mac, song.macID == mac.id, covered.contains(song.albumID) else { return nil }
        let query = [URLQueryItem(name: "artist", value: song.albumOwner), URLQueryItem(name: "album", value: song.album)]
        return try? await get("/api/albumcover", query: query, mac: mac)
    }

    func asked(_ song: Song) -> Bool { answers || TVMockLibrary.enabled }
    func shelf(of _: Song) -> AlbumShelf? { nil }
    func pictureData(of _: Song, shelf _: AlbumShelf) async -> Data? { nil }
    var picturesAllowed: Bool { false }

    // MARK: Requests

    private func get(_ path: String, query: [URLQueryItem] = [], mac: MacInfo) async throws -> Data {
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

    private func setAnswers(_ now: Bool) {
        guard now != answers else { return }
        answers = now
        // Covers that weren't there while the Mac was away are asked for again.
        if now { artwork.retryMissing() }
    }

    // MARK: Listing on disk

    private static func listingURL(_ id: String) -> URL {
        let name = id.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Library/listing-\(name).json")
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
