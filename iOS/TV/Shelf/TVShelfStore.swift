import Foundation
import os
import TVServices

// Compiled into Muskey for Apple TV and into its Top Shelf extension (MuskeyTVTopShelf), which share the App Group.

/// An album or a playlist on the home screen's Top Shelf, which shows above Muskey's icon while the icon is highlighted.
struct TVShelfEntry: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case album
        /// An album that the Mac made from a playlist, which `/api/playlists` lists.
        case playlist
    }

    /// The id of the Mac that has the songs.
    var mac: String
    var kind: Kind
    /// The album's name, which is also the playlist's name for an album made from a playlist.
    var album: String
    /// The artist that the album is listed under: the album artist of a playlist, else the song's artist.
    var artist: String
    /// The playlist's link, for an album made from a playlist.
    var playlist: String?
    /// When a song of it started on this TV last. Nil for a playlist that never played here.
    var played: Date?
    /// The cover's file in `TVShelfStore.coversFolder`, named by its contents. Nil when the Mac has none.
    var cover: String?

    /// The same album of the same Mac, also after it played again.
    var id: String { "\(mac)\u{1F}\(artist.lowercased())\u{1F}\(album.lowercased())" }

    /// What the shelf shows once: a playlist by its name alone, since a song that played from it can name another
    /// artist than the playlist's, and an album by `id`.
    var shelfKey: String { kind == .playlist ? "\(mac)\u{1F}playlist\u{1F}\(album.lowercased())" : id }

    func link(_ action: TVShelfLink.Action) -> TVShelfLink {
        TVShelfLink(action: action, mac: mac, kind: kind, album: album, artist: artist, playlist: playlist)
    }
}

/// What a Top Shelf item opens: `muskey://tv/play?…` plays the album from its first song, `muskey://tv/show?…` opens
/// the app on it.
///
///     muskey://tv/play?mac=<Mac id>&album=Harbour%20Lights&artist=Fen%20Ashby
///     muskey://tv/show?mac=<Mac id>&album=Road%20Trip&artist=Various%20Artists&playlist=<playlist link>
struct TVShelfLink: Equatable, Sendable {
    enum Action: String, Sendable {
        /// The Play/Pause button on an item.
        case play
        /// A click on an item.
        case show
    }

    var action: Action
    var mac: String
    var kind: TVShelfEntry.Kind
    var album: String
    var artist: String
    var playlist: String?

    var url: URL {
        var components = URLComponents()
        components.scheme = "muskey"
        components.host = "tv"
        components.path = "/" + action.rawValue
        var query = [URLQueryItem(name: "mac", value: mac), URLQueryItem(name: "album", value: album), URLQueryItem(name: "artist", value: artist)]
        if kind == .playlist { query.append(URLQueryItem(name: "playlist", value: playlist ?? "")) }
        components.queryItems = query
        // URLComponents leaves + as it is, which a reader of the query can take for a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    init(action: Action, mac: String, kind: TVShelfEntry.Kind, album: String, artist: String, playlist: String? = nil) {
        self.action = action
        self.mac = mac
        self.kind = kind
        self.album = album
        self.artist = artist
        self.playlist = playlist
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == "muskey", url.host()?.lowercased() == "tv",
              let action = Action(rawValue: url.path().trimmingCharacters(in: CharacterSet(charactersIn: "/"))),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let mac = value("mac"), !mac.isEmpty, let album = value("album"), !album.isEmpty else { return nil }
        let playlist = value("playlist")
        self.init(action: action, mac: mac, kind: playlist == nil ? .album : .playlist, album: album, artist: value("artist") ?? "",
                  playlist: playlist?.isEmpty == true ? nil : playlist)
    }
}

/// What the Top Shelf shows, kept in the App Group: the albums and playlists that played on this TV, and the playlists
/// of the Mac that played last. The app writes it and the extension reads it.
struct TVShelfState: Codable, Equatable, Sendable {
    /// Newest first, at most `TVShelfStore.keep`.
    var recent: [TVShelfEntry] = []
    /// The playlists of `playlistsMac`, in the Mac's order.
    var playlists: [TVShelfEntry] = []
    var playlistsMac: String?
    /// When the Mac's playlists were read last.
    var playlistsChecked: Date?
    /// The albums hidden in the library, by the ids that their entries have, which the shelf leaves out until they are shown
    /// again. Missing from a state that an older version saved.
    var hidden: [String]?
}

enum TVShelfStore {
    static let group = "group.com.lowtechguys.Muskey"
    /// The albums and playlists that "Recently played" keeps.
    static let keep = 20
    /// The playlists that "Playlists" shows.
    static let keepPlaylists = 20

    /// The covers' folder, in the caches of the App Group: on an Apple TV, an app can write nowhere else in a shared
    /// container (the simulator lets it write anywhere). tvOS can delete the covers when it runs short of storage, and
    /// an item then shows without its cover until one of its songs plays again.
    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appending(path: "Library/Caches/TopShelf", directoryHint: .isDirectory)
    }

    static var coversFolder: URL? { folder?.appending(path: "Covers", directoryHint: .isDirectory) }
    /// The state, in the App Group's defaults, which tvOS keeps.
    private static let defaults = UserDefaults(suiteName: group)
    private static let key = "topShelf"
    private static let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVShelf")

    static func load() -> TVShelfState {
        guard let data = defaults?.data(forKey: key), let state = try? JSONDecoder().decode(TVShelfState.self, from: data) else {
            return TVShelfState()
        }
        return state
    }

    static func save(_ state: TVShelfState) {
        guard let defaults, let data = try? JSONEncoder().encode(state) else {
            log.error("shelf: no App Group defaults to save to")
            return
        }
        defaults.set(data, forKey: key)
    }

    static func coverURL(_ name: String?) -> URL? {
        guard let name, let url = coversFolder?.appending(path: name), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    // MARK: What the extension shows

    /// The sections that the Top Shelf shows, by their titles, without the empty ones. The extension shows them, and
    /// `--shelf-dump` prints them.
    static func sections(of state: TVShelfState) -> [(title: String, entries: [TVShelfEntry])] {
        // Each album or playlist shows once on the shelf: a playlist that played lately is under "Recently played" only,
        // and the rest of the Mac's playlists follow in the Mac's order.
        // An album that played before the Mac's playlists were read is kept as an album, and counts as the playlist of
        // the same name.
        let hidden = Set(state.hidden ?? [])
        let playlistKeys = Set((state.playlists + state.recent).filter { $0.kind == .playlist }.map(\.shelfKey))
        func key(_ entry: TVShelfEntry) -> String {
            var asPlaylist = entry
            asPlaylist.kind = .playlist
            return playlistKeys.contains(asPlaylist.shelfKey) ? asPlaylist.shelfKey : entry.shelfKey
        }
        var seen = Set<String>()
        let recent = state.recent.filter { !hidden.contains($0.id) && seen.insert(key($0)).inserted }.prefix(keep)
        let playlists = state.playlists.filter { !hidden.contains($0.id) && seen.insert(key($0)).inserted }.prefix(keepPlaylists)
        return [
            (String(localized: "Recently played"), Array(recent)),
            (String(localized: "Playlists"), Array(playlists)),
        ].filter { !$0.entries.isEmpty }
    }

    /// The Top Shelf's content, or nil before anything played, which shows the static Top Shelf image.
    static func content(of state: TVShelfState = load()) -> TVTopShelfContent? {
        let sections = sections(of: state).enumerated().map { index, section in
            let collection = TVTopShelfItemCollection(items: section.entries.map { item($0, section: index) })
            collection.title = section.title
            return collection
        }
        return sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections)
    }

    /// An item of a section, identified by its section too, so a section can change without the other one reloading.
    static func item(_ entry: TVShelfEntry, section: Int) -> TVTopShelfSectionedItem {
        let item = TVTopShelfSectionedItem(identifier: "\(section)|\(entry.id)")
        item.title = entry.album
        item.imageShape = .square
        if let cover = coverURL(entry.cover) {
            item.setImageURL(cover, for: .screenScale1x)
            item.setImageURL(cover, for: .screenScale2x)
        }
        item.playAction = TVTopShelfAction(url: entry.link(.play).url)
        item.displayAction = TVTopShelfAction(url: entry.link(.show).url)
        return item
    }
}
