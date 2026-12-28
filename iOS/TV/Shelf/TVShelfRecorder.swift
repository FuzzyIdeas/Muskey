import CryptoKit
import os
import TVServices
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVShelf")

extension TVShelfStore {
    /// A song started on the TV, handed over by an iPhone or chosen on the TV: its album goes first in "Recently
    /// played", with the song's cover, and the Mac's playlists are read again when they were read over half an hour ago.
    @MainActor
    static func played(_ request: TVHandoff.Play) {
        // A recording is no album or playlist that the Top Shelf could play again.
        guard !TVPlayer.isRecording(request.song.entry) else { return }
        TVShelfRecorder.shared.played(request.song, mac: request.mac, base: request.base)
    }

    /// The cover of a song that the TV's library played, which the library loads after the song starts: it takes the
    /// place of the cover that was drawn for the album meanwhile.
    @MainActor
    static func coverLoaded(_ image: UIImage, of song: TVHandoff.Song, mac: MacInfo) {
        guard !TVPlayer.isRecording(song.entry) else { return }
        TVShelfRecorder.shared.coverLoaded(image, of: song, mac: mac)
    }

    /// The hidden albums of a Mac's library, which the Top Shelf leaves out. An entry names the artist of the song that
    /// played, so an album has an id for each artist on it.
    @MainActor
    static func hide(_ albums: [Album], of mac: String) {
        let ids = Set(albums.flatMap { album in
            [TVShelfEntry(mac: mac, kind: .album, album: album.title, artist: album.artist).id]
                + album.songs.map { TVShelfEntry(mac: mac, kind: .album, album: $0.album, artist: $0.artist).id }
        })
        TVShelfRecorder.shared.change { state in
            let others = (state.hidden ?? []).filter { !$0.hasPrefix(mac + "\u{1F}") }
            let all = (others + ids).sorted()
            if all != state.hidden ?? [] { state.hidden = all }
        }
    }
}

/// Writes the albums and playlists of the Top Shelf, which the extension reads, and has tvOS read them again after
/// each change. Every change of the state is made on the main actor, and only the covers are written off it.
@MainActor
final class TVShelfRecorder {
    static let shared = TVShelfRecorder()

    /// Covers that are written now, which aren't in the state yet and stay when unused covers are deleted.
    private var writing: Set<String> = []
    /// Albums that turned out to be playlists, by their old ids, so that a cover written for the album reaches them.
    private var renamed: [String: String] = [:]
    private var readingPlaylists = false
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    /// The shelf's entry for the album of `song`: an album that the Mac made from a playlist goes on the shelf as the
    /// playlist, under the playlist's artist.
    private func entry(of song: TVHandoff.Song, mac: MacInfo, in state: TVShelfState) -> TVShelfEntry? {
        let album = song.album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !album.isEmpty else { return nil }
        let playlist = state.playlistsMac == mac.id ? state.playlists.first { $0.album.lowercased() == album.lowercased() } : nil
        return playlist ?? TVShelfEntry(mac: mac.id, kind: .album, album: album, artist: song.artist)
    }

    func played(_ song: TVHandoff.Song, mac: MacInfo, base: String?) {
        let state = TVShelfStore.load()
        guard var entry = entry(of: song, mac: mac, in: state) else { return }
        entry.played = Date()
        if let old = state.recent.first(where: { $0.id == entry.id }), TVShelfStore.coverURL(old.cover) != nil { entry.cover = old.cover }
        record(entry)
        // A playlist keeps the cover that it has, rather than the cover of each song that it plays, unless the cover was
        // drawn because the Mac had none.
        if let cover = song.cover, entry.kind == .album || entry.cover.map(Self.isDrawn) ?? true {
            write(cover, for: entry.id)
        } else if entry.cover == nil {
            write(TVShelfArt.drawn(for: entry.album), for: entry.id, drawn: true)
        }
        refreshPlaylists(of: mac, base: base)
    }

    /// A song from the TV's library comes without its cover, which the library loads after the song starts. A playlist
    /// keeps a cover that wasn't drawn, as it does in `played`.
    func coverLoaded(_ image: UIImage, of song: TVHandoff.Song, mac: MacInfo) {
        let state = TVShelfStore.load()
        guard let id = entry(of: song, mac: mac, in: state)?.id, let shown = state.recent.first(where: { $0.id == id }) else { return }
        if shown.kind == .playlist, let old = shown.cover, !Self.isDrawn(old), TVShelfStore.coverURL(old) != nil { return }
        guard let data = image.jpegData(compressionQuality: 0.9) else { return }
        write(data, for: id)
    }

    /// Puts the entry first in "Recently played", in place of the same album, and keeps the newest `TVShelfStore.keep`.
    func record(_ entry: TVShelfEntry) {
        change { state in
            state.recent.removeAll { $0.id == entry.id }
            state.recent.insert(entry, at: 0)
            state.recent = Array(state.recent.prefix(TVShelfStore.keep))
        }
    }

    /// Changes the state, saves it, deletes the covers that nothing uses any more, and has tvOS read the shelf again.
    func change(_ apply: (inout TVShelfState) -> Void) {
        var state = TVShelfStore.load()
        let before = state
        apply(&state)
        guard state != before else { return }
        TVShelfStore.save(state)
        deleteUnusedCovers(state)
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    // MARK: Covers

    /// The side of a cover in pixels: the Top Shelf's square at 2x, as a 4K TV shows it.
    static let coverSide: CGFloat = {
        let size = TVTopShelfSectionedContent.imageSize(for: .square)
        return min(1000, max(400, max(size.width, size.height) * 2))
    }()

    /// Writes the cover in the shape that the Top Shelf shows, then gives it to the entries of `id`. A drawn cover
    /// gives way to a song's cover later.
    func write(_ data: Data, for id: String, drawn: Bool = false) {
        let name = (drawn ? Self.drawnPrefix : "") + Self.coverName(data)
        if TVShelfStore.coverURL(name) != nil {
            let target = renamed[id] ?? id
            change { state in Self.setCover(name, of: target, in: &state) }
            return
        }
        writing.insert(name)
        let side = Self.coverSide
        Task {
            let written = await Task.detached(priority: .utility) { Self.writeCover(data, name: name, side: side) }.value
            writing.remove(name)
            guard written else { return }
            let target = renamed[id] ?? id
            change { state in Self.setCover(name, of: target, in: &state) }
        }
    }

    /// A drawn cover never takes the place of a real one, which can arrive first.
    private static func setCover(_ name: String, of id: String, in state: inout TVShelfState) {
        func update(_ entry: inout TVShelfEntry) {
            guard entry.id == id else { return }
            if isDrawn(name), let old = entry.cover, !isDrawn(old), TVShelfStore.coverURL(old) != nil { return }
            entry.cover = name
        }
        for i in state.recent.indices { update(&state.recent[i]) }
        for i in state.playlists.indices { update(&state.playlists[i]) }
    }

    nonisolated static let drawnPrefix = "drawn-"
    nonisolated static func isDrawn(_ name: String) -> Bool { name.hasPrefix(drawnPrefix) }

    /// Goes up when covers are drawn differently, so that they get new names.
    nonisolated static let coverVersion = 2

    /// Named by the cover's bytes and the way that it is drawn, so that a new cover gets a new URL, which tvOS doesn't
    /// take from its cache.
    nonisolated static func coverName(_ data: Data) -> String {
        var hash = SHA256()
        hash.update(data: data)
        hash.update(data: Data("\(coverVersion)".utf8))
        return hash.finalize().prefix(10).map { String(format: "%02x", $0) }.joined() + ".jpg"
    }

    /// The cover drawn as a square of `side` pixels, without the black bars of a video thumbnail and cropped to its
    /// middle when it isn't square.
    nonisolated static func writeCover(_ data: Data, name: String, side: CGFloat) -> Bool {
        guard let folder = TVShelfStore.coversFolder, let decoded = UIImage(data: data) else { return false }
        let image = decoded.cgImage.flatMap(CoverTrim.filled).map { UIImage(cgImage: $0) } ?? decoded
        guard image.size.width > 0, image.size.height > 0 else { return false }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).jpegData(withCompressionQuality: 0.85) { _ in
            let scale = side / min(image.size.width, image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try jpeg.write(to: folder.appending(path: name), options: .atomic)
            return true
        } catch {
            log.error("cover: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func deleteUnusedCovers(_ state: TVShelfState) {
        guard let folder = TVShelfStore.coversFolder,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        let used = Set((state.recent + state.playlists).compactMap(\.cover)).union(writing)
        for name in names where !used.contains(name) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    // MARK: The Mac's playlists

    /// Reads the playlist albums of the Mac that played last, and the covers of the ones that have none yet, at most
    /// once every half an hour for the same Mac.
    func refreshPlaylists(of mac: MacInfo, base: String?) {
        let state = TVShelfStore.load()
        if state.playlistsMac == mac.id, let checked = state.playlistsChecked, Date().timeIntervalSince(checked) < 30 * 60 { return }
        guard !readingPlaylists else { return }
        readingPlaylists = true
        Task {
            await readPlaylists(of: mac, base: base)
            readingPlaylists = false
        }
    }

    private func readPlaylists(of mac: MacInfo, base: String?) async {
        guard let route = await TVMacs().route(for: mac, hint: base) else {
            log.notice("playlists: the Mac didn't answer")
            return
        }
        guard let data = await get(route.base, path: "/api/playlists", key: mac.key),
              let list = try? JSONDecoder().decode(PlaylistSyncList.self, from: data)
        else {
            log.error("playlists: no list from the Mac")
            return
        }
        let old = TVShelfStore.load()
        let known = Dictionary((old.recent + old.playlists).filter { TVShelfStore.coverURL($0.cover) != nil }.map { ($0.id, $0.cover) },
                               uniquingKeysWith: { first, _ in first })
        let playlists = list.playlists.prefix(TVShelfStore.keepPlaylists).map { playlist in
            var entry = TVShelfEntry(mac: mac.id, kind: .playlist, album: playlist.album, artist: playlist.artist, playlist: playlist.link)
            entry.cover = known[entry.id] ?? nil
            return entry
        }
        change { state in
            state.playlists = playlists
            state.playlistsMac = mac.id
            state.playlistsChecked = Date()
            // An album that played before its playlist was known turns into the playlist, with the album's cover.
            for i in state.recent.indices where state.recent[i].mac == mac.id && state.recent[i].kind == .album {
                guard let playlist = playlists.first(where: { $0.album.lowercased() == state.recent[i].album.lowercased() }) else { continue }
                var entry = playlist
                entry.played = state.recent[i].played
                entry.cover = state.recent[i].cover ?? playlist.cover
                renamed[state.recent[i].id] = entry.id
                state.recent[i] = entry
            }
            var seen: Set<String> = []
            state.recent = state.recent.filter { seen.insert($0.id).inserted }
            for i in state.playlists.indices where state.playlists[i].cover == nil {
                state.playlists[i].cover = state.recent.first { $0.id == state.playlists[i].id }?.cover
            }
        }
        // The playlists without a cover, and the albums of "Recently played" whose cover was drawn or deleted, which an
        // earlier play from the TV's library could leave behind.
        let state = TVShelfStore.load()
        let missing = state.playlists.filter { $0.mac == mac.id && TVShelfStore.coverURL($0.cover) == nil }
            + state.recent.filter { $0.mac == mac.id && $0.kind == .album && (TVShelfStore.coverURL($0.cover) == nil || $0.cover.map(Self.isDrawn) == true) }
        log.notice("playlists: \(playlists.count) from the Mac, \(missing.count) covers to read")
        for entry in missing {
            let cover = await get(route.base, path: "/api/albumcover", query: ["artist": entry.artist, "album": entry.album], key: mac.key)
            if let cover {
                write(cover, for: entry.id)
            } else {
                write(TVShelfArt.drawn(for: entry.album), for: entry.id, drawn: true)
            }
        }
    }

    private func get(_ base: URL, path: String, query: [String: String] = [:], key: String) async -> Data? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        components.path = path
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            // URLComponents leaves + as it is, and the Mac reads it as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: MacReach.keyHeader)
        guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
