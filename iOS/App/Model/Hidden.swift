import Foundation

/// A song, an album, an artist or a folder that the songs face and CarPlay leave out on this iPhone. Nothing is
/// deleted, and the sync goes on. Settings lists them under Hidden, where each one can show again.
struct HiddenItem: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case song, album, artist, folder }

    var kind: Kind
    /// A song's id, an album's id, an artist's name, or a folder's place as `HiddenSet.place(of:)` writes it, ending in
    /// a slash: "local:" for the iPhone's Muskey folder, "mac:<Mac id>:Music/" for a folder of a Mac.
    var key: String
    /// A song's content hash, so its copy on the other side of the sync hides with it.
    var hash: String?
    /// What the Hidden list shows: the name, and under it the artist of a song or an album, or the Mac of a folder.
    var name: String
    var detail: String?

    var id: String { "\(kind.rawValue):\(key)" }

    static func song(_ song: Song) -> HiddenItem {
        HiddenItem(kind: .song, key: song.id, hash: song.contentHash, name: song.title, detail: song.artist)
    }

    static func album(_ album: Album) -> HiddenItem {
        HiddenItem(kind: .album, key: album.id, name: album.title, detail: album.untagged ? nil : album.artist)
    }

    static func artist(_ name: String) -> HiddenItem {
        HiddenItem(kind: .artist, key: name, name: name)
    }

    /// A folder by its place, named as its row or its heading names it.
    static func folder(_ place: String, name: String, mac: String?) -> HiddenItem {
        HiddenItem(kind: .folder, key: place, name: name, detail: mac)
    }

    /// The hidden items with the hidden albums of the lists that the Mac shares (`ShelfMarks`): an album shown again on
    /// another device leaves, an album hidden there comes in, named by `album` or by its mark, and the albums stand in
    /// the order that they were hidden, so the bottom shelf has the one hidden last first. Songs, artists and folders
    /// stay where they were, since only this device hides them.
    static func following(_ items: [HiddenItem], _ marks: [String: ShelfMarks.Mark],
                          album: (String) -> (title: String, artist: String?)?) -> [HiddenItem] {
        var result = items.filter { $0.kind != .album || marks[$0.key]?.on != false }
        let present = Set(result.lazy.filter { $0.kind == .album }.map(\.key))
        for (id, mark) in marks where mark.on && !present.contains(id) {
            let named: (title: String, artist: String?)? = album(id) ?? mark.title.map { ($0, mark.artist) }
            let name = named ?? (ShelfMarks.fallbackTitle(of: id), ShelfMarks.fallbackArtist(of: id))
            result.append(HiddenItem(kind: .album, key: id, name: name.title, detail: name.artist))
        }
        let slots = result.indices.filter { result[$0].kind == .album }
        let time = { (item: HiddenItem) in marks[item.key]?.at ?? ShelfMarks.unknownTime }
        let sorted = slots.enumerated().sorted { a, b in
            let (one, two) = (time(result[a.element]), time(result[b.element]))
            return one != two ? one < two : a.offset < b.offset
        }.map { result[$0.element] }
        for (slot, item) in zip(slots, sorted) { result[slot] = item }
        return result
    }
}

/// The hidden items as sets, which every song is checked against each time the albums are built.
struct HiddenSet: Equatable, Sendable {
    private var songIDs: Set<String> = []
    private var hashes: Set<String> = []
    private var albumIDs: Set<String> = []
    /// Artist names without case, as album ids have them.
    private var artists: Set<String> = []
    private var folders: [String] = []
    /// The ids of the hidden albums, newest first, in the order that the bottom shelf stands them.
    private(set) var albumOrder: [String] = []

    init(_ items: [HiddenItem] = []) {
        for item in items {
            switch item.kind {
            case .song:
                songIDs.insert(item.key)
                if let hash = item.hash { hashes.insert(hash) }
            case .album:
                albumIDs.insert(item.key)
                albumOrder.insert(item.key, at: 0)
            case .artist: artists.insert(item.key.lowercased())
            case .folder: folders.append(item.key)
            }
        }
    }

    var isEmpty: Bool { songIDs.isEmpty && albumIDs.isEmpty && artists.isEmpty && folders.isEmpty }

    /// Albums hidden as albums, which the bottom shelf stands after the other albums.
    var hasAlbums: Bool { !albumIDs.isEmpty }

    func hides(album id: String) -> Bool { albumIDs.contains(id) }

    /// The same set without its albums, which still hides the songs of a hidden album that are hidden in another way:
    /// by themselves, by their artist or by their folder. Those stay off the bottom shelf.
    var withoutAlbums: HiddenSet {
        var set = self
        set.albumIDs = []
        set.albumOrder = []
        return set
    }

    /// `shelf` is the id of the Singles or Live that lists the song, which hiding that album hides with it.
    func hides(_ song: Song, shelf: String? = nil) -> Bool {
        guard !isEmpty else { return false }
        if songIDs.contains(song.id) { return true }
        if let hash = song.contentHash, hashes.contains(hash) { return true }
        if !albumIDs.isEmpty, albumIDs.contains(song.albumID) || shelf.map(albumIDs.contains) == true { return true }
        // The artists list names an album's artist, and a hidden artist hides the songs that name it either way.
        if !artists.isEmpty, artists.contains(song.artist.lowercased()) || artists.contains(song.albumOwner.lowercased()) { return true }
        if !folders.isEmpty, let place = Self.place(of: song) { return hides(place: place) }
        return false
    }

    /// A folder is hidden, or one that holds it.
    func hides(folder: FolderRef) -> Bool { hides(place: Self.place(of: folder)) }

    func hides(place: String) -> Bool { folders.contains { place.hasPrefix($0) } }

    /// Where a song's file is, as folders are hidden by: "local:" and the path in the Muskey folder, or "mac:", the
    /// Mac's id and the path in the Mac's listing, which starts with the name of the Mac's folder.
    static func place(of song: Song) -> String? {
        switch song.source {
        case let .local(path): "local:" + path
        case let .mac(macID, path): "mac:\(macID):" + path
        case .macStream: nil
        }
    }

    /// The place of a folder that the songs face lists, or of a folder inside it by its path there.
    static func place(of folder: FolderRef, inside: String? = nil) -> String {
        let base = switch folder {
        case .iPhone: "local:"
        case let .mac(macID, root): "mac:\(macID):\(root)/"
        }
        guard let inside, !inside.isEmpty else { return base }
        return base + inside + "/"
    }
}
