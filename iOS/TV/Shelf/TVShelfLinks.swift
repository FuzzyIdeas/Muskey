import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVShelf")

/// The links that the items of the home screen's Top Shelf open (TVShelfLink). The app hands each one to `onPlay` or
/// `onShow`, which the screen that plays or shows albums sets.
@MainActor
enum TVShelfLinks {
    /// The Play/Pause button on an item: plays the album or the playlist from its first song, or goes on with it when it
    /// is the one that is open.
    static var onPlay: ((TVShelfLink) -> Void)?
    /// A click on an item: opens the app on the album or the playlist. Nil leaves the app on the screen that it shows.
    static var onShow: ((TVShelfLink) -> Void)?

    /// Hands a `muskey://tv/…` link to `onPlay` or `onShow`. Nil for any other link.
    @discardableResult
    static func handle(url: URL) -> TVShelfLink? {
        guard let link = TVShelfLink(url: url) else { return nil }
        log.notice("top shelf: \(link.action.rawValue, privacy: .public) \(link.kind.rawValue, privacy: .public)")
        switch link.action {
        case .play: onPlay?(link)
        case .show: onShow?(link)
        }
        return link
    }
}

/// Plays the first song of a Top Shelf item's album through the player, as an iPhone's hand-over does, when the album
/// isn't one of the library's: a Mac other than the one that the library shows, or an album that the Mac doesn't list
/// yet. TVLibraryLinks plays the library's albums with their next songs.
@MainActor
enum TVShelfPlay {
    private static var task: Task<Void, Never>?

    static func play(_ link: TVShelfLink, on player: TVPlayer) {
        if let song = player.song, song.album.lowercased() == link.album.lowercased(), player.phase == .ready || player.phase == .loading {
            player.control(.play)
            return
        }
        task?.cancel()
        task = Task { await start(link, on: player) }
    }

    /// The fields of `/api/library` that a hand-over needs.
    private struct Listing: Decodable {
        struct Song: Decodable {
            var id: String
            var path: String
            var title: String
            var artist: String?
            var album: String?
            var albumArtist: String?
            var track: Int
            var disc: Int
            var duration: Double
            var cover: Bool
            var key: String?
            var bpm: Double?
        }

        var songs: [Song]
    }

    private static func start(_ link: TVShelfLink, on player: TVPlayer) async {
        let macs = TVMacs()
        guard let mac = macs.macs.first(where: { $0.id == link.mac }) else {
            log.error("top shelf: the Mac isn't paired with this TV any more")
            return
        }
        guard let route = await macs.route(for: mac, hint: nil) else {
            log.error("top shelf: the Mac didn't answer")
            return
        }
        guard let data = await get(route.base, path: "/api/library", key: mac.key),
              let listing = try? JSONDecoder().decode(Listing.self, from: data), !Task.isCancelled
        else { return }
        let songs = songs(of: link, in: listing.songs)
        guard let first = songs.first else {
            log.error("top shelf: the album isn't on the Mac any more")
            return
        }
        let cover = first.cover ? await get(route.base, path: "/api/cover/" + first.id, key: mac.key) : nil
        guard !Task.isCancelled else { return }
        let ext = (first.path as NSString).pathExtension
        let song = TVHandoff.Song(entry: first.id, title: first.title, artist: first.artist ?? "", album: first.album ?? link.album,
                                  duration: first.duration, ext: ext.isEmpty ? nil : ext, cover: cover, key: first.key.flatMap(MusicKey.init),
                                  bpm: first.bpm.flatMap { $0 > 0 ? $0 : nil })
        player.play(TVHandoff.Play(mac: mac, base: route.base.absoluteString, song: song, position: 0, playing: true, changes: nil))
    }

    /// The album's songs in their order. The link names the song's artist or the album's, so the songs of the album
    /// that has either one as its artist count, with the other songs of an album that lists them under its artist.
    private static func songs(of link: TVShelfLink, in songs: [Listing.Song]) -> [Listing.Song] {
        let album = link.album.lowercased(), artist = link.artist.lowercased()
        let inAlbum = songs.filter { $0.album?.lowercased() == album }
        func owner(_ song: Listing.Song) -> String { (song.albumArtist ?? song.artist ?? "").lowercased() }
        let owners = Set(inAlbum.filter { owner($0) == artist || $0.artist?.lowercased() == artist }.map(owner))
        return inAlbum.filter { owners.contains(owner($0)) }.sorted { a, b in
            a.disc != b.disc ? a.disc < b.disc : a.track != b.track ? a.track < b.track : a.title < b.title
        }
    }

    private static func get(_ base: URL, path: String, key: String) async -> Data? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        components.path = path
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: MacReach.keyHeader)
        request.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
