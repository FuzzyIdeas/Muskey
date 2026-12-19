import Foundation

/// The albums that collect an artist's songs that are in no album, like the songs that a link downloaded one
/// at a time: Singles, and Live for the songs that were played live. Shared by the Mac's library and the iPhone app.
enum AlbumShelf: String, Codable, Sendable, CaseIterable {
    case singles, live

    var title: String {
        switch self {
        case .singles: "Singles"
        case .live: "Live"
        }
    }

    /// The shelf that an album tag names: exactly "Singles" or "Live", in any case, which the tag editors offer as values
    /// of the Album field.
    init?(albumTag: String?) {
        switch albumTag?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "singles": self = .singles
        case "live": self = .live
        default: return nil
        }
    }
}

/// What a song's file says about its shelf, which the tag editors write for an album of one song: Single and Live put
/// the song on that shelf of its artist, and Album keeps it as an album of its own. Muskey keeps it in an M4A as the
/// freeform iTunes atom `----` with the mean `com.lowtechguys.Muskey` and the name `shelf`, next to the links of
/// `SourceLinks`, so the album's name stays as it is in Music and in other players.
enum AlbumShelfMark: String, Codable, Sendable, CaseIterable {
    case single, live, album

    /// The shelf that the mark puts the song on, nil for Album.
    var shelf: AlbumShelf? {
        switch self {
        case .single: .singles
        case .live: .live
        case .album: nil
        }
    }

    var title: String {
        switch self {
        case .single: "Single"
        case .live: "Live"
        case .album: "Album"
        }
    }

    /// The mark of a file's text, in any case and with spaces at its ends. Nil for anything else.
    init?(text: String?) {
        guard let text, let mark = AlbumShelfMark(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else { return nil }
        self = mark
    }

    // MARK: The Release menu

    /// The order of the Release menu at the end of the tag editors' Album field: the album first, then the shelves.
    static let menu: [AlbumShelfMark] = [.album, .single, .live]

    /// The menu's icon while the songs differ.
    static let mixedSymbol = "square.dashed"

    /// What the Release menu shows for the songs of a playlist, which can't be changed there: a playlist is neither an
    /// album, a single nor a live recording, and its songs leave it through Take Out of Playlist.
    static let playlistSymbol = "music.note.list"
    static let playlistTitle = "Playlist"

    var symbol: String {
        switch self {
        case .album: "square.stack"
        case .single: "music.note"
        case .live: "music.mic"
        }
    }

    /// Single for one song, Singles for several, as the shelf of their artist is named.
    func title(one: Bool) -> String {
        self == .single && !one ? AlbumShelf.singles.title : title
    }
}

/// Which songs go in an artist's Singles and Live instead of an album. The Mac's library and the iPhone
/// app both group their songs with these rules, so a song shows on the same shelf on both.
///
/// - An album tag of exactly "Singles" or "Live" moves the song to that shelf, whatever its track number.
/// - A song marked Single or Live (`AlbumShelfMark`) goes on that shelf, and one marked Album stays in its album.
/// - A song without an album tag, or with a name like "Unknown Album" in its place, goes in Singles, or in Live when its
///   title says it was played live.
/// - The only song of its album in the library goes in Singles, or in Live when its title or its album says so, also
///   with a track number: a single that Spotify or YouTube Music lists as an album of one song.
/// - A song without a track number whose album has fewer than `albumSize` songs in the library goes in Singles, or in
///   Live when its title or its album says so. Once four songs of one album are in the library, they show as that album
///   again. Songs with track numbers keep their album from two songs on, so a short EP that came from a whole download
///   stays as it is.
/// - Songs without an artist tag are grouped under their folder's name and stay there.
///
/// The songs marked Single or Live don't count toward the size of their album, since the album doesn't list them.
enum AlbumShelves {
    /// The fewest songs of an album that show as the album: more than three.
    static let albumSize = 4

    /// What the rules read of a song.
    struct Entry: Sendable {
        var title: String
        var artist: String
        /// The album tag, nil when the file has none.
        var album: String?
        /// 0 for a song without a track number.
        var track: Int
        /// The file has an artist tag.
        var tagged: Bool
        /// What the file says about its shelf, nil for a file without the mark.
        var mark: AlbumShelfMark? = nil
    }

    /// The id of an artist's Singles or Live, which no album of the tags can have.
    static func id(artist: String, shelf: AlbumShelf) -> String {
        "\(artist.lowercased())\u{1F}\u{1E}\(shelf.rawValue)"
    }

    /// The artist and the album in lower case, as the iPhone's `Song.albumID` and `MacAlbum.id` are made.
    static func albumKey(artist: String, album: String) -> String {
        "\(artist.lowercased())\u{1F}\(album.lowercased())"
    }

    /// An album tag that names no album: none, an empty one, or the name that Muskey, Apple Music and other players
    /// write or show for a song without an album.
    static func isPlaceholder(_ album: String?) -> Bool {
        guard let album else { return true }
        return placeholders.contains(album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    private static let placeholders: Set<String> = ["", "unknown album"]

    /// The key of the album that an entry counts toward: nil for a song without an artist tag, without an album, with an
    /// album named Singles or Live, or marked Single or Live.
    private static func counted(_ entry: Entry) -> String? {
        guard entry.tagged, AlbumShelf(albumTag: entry.album) == nil, entry.mark?.shelf == nil, let album = entry.album, !isPlaceholder(album)
        else { return nil }
        return albumKey(artist: entry.artist, album: album)
    }

    private static func sizes(of entries: [Entry]) -> [String: Int] {
        var sizes: [String: Int] = [:]
        for entry in entries {
            if let key = counted(entry) { sizes[key, default: 0] += 1 }
        }
        return sizes
    }

    /// The shelf of each song, in the order of `entries`: nil for a song that its album lists.
    static func shelves(of entries: [Entry]) -> [AlbumShelf?] {
        let sizes = sizes(of: entries)
        return entries.map { entry -> AlbumShelf? in
            guard entry.tagged else { return nil }
            if let named = AlbumShelf(albumTag: entry.album) { return named }
            if let shelf = entry.mark?.shelf { return shelf }
            guard let album = entry.album, !isPlaceholder(album) else { return isLive(entry.title) ? .live : .singles }
            if entry.mark == .album { return nil }
            let size = sizes[albumKey(artist: entry.artist, album: album), default: 0]
            guard size <= 1 || entry.track == 0 && size < albumSize else { return nil }
            return lone(entry).shelf
        }
    }

    /// Each song that is the only one of its album in the library, in the order of `entries`: a song with an artist tag
    /// and an album that no other song counts toward. The tag editors offer Single, Live and Album for such a song.
    static func alone(_ entries: [Entry]) -> [Bool] {
        let sizes = sizes(of: entries)
        return entries.map { entry in
            guard entry.tagged, AlbumShelf(albumTag: entry.album) == nil, let album = entry.album, !isPlaceholder(album) else { return false }
            let others = sizes[albumKey(artist: entry.artist, album: album), default: 0] - (counted(entry) == nil ? 0 : 1)
            return others == 0
        }
    }

    /// Where the only song of an album goes without a mark: Live when its title or its album says it was played live,
    /// Single otherwise.
    static func lone(_ entry: Entry) -> AlbumShelfMark {
        isLive(entry.title) || entry.album.map(isLive) == true ? .live : .single
    }

    /// The mark that a tag editor writes when Single, Live or Album is picked for the only song of an album: none when
    /// the pick is where the song goes without one, so the song joins its album once more of its songs are added.
    static func mark(for pick: AlbumShelfMark, _ entry: Entry) -> AlbumShelfMark? {
        pick == lone(entry) ? nil : pick
    }

    // MARK: Live

    /// A title or an album name that says it was played live: `Song (Live)`, `Song [Live at Wembley]`,
    /// `Song - Live from Paris`, `Live at Leeds`, `Song (Unplugged At CBC)`, `Full Concert`, an album named `Live`.
    /// "Live" as a word of a title, as in `Live Forever`, `Oasis - Live Forever` or `Live in the Moment`, doesn't count.
    static func isLive(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return livePatterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    private static let livePatterns: [NSRegularExpression] = [
        // In brackets: (Live), [Live X Tour], (Live, la TEDx Bucharest), (Unplugged At CBC), (Tiny Desk Concert).
        #"[\(\[][^\)\]]*\b(live|concert|unplugged)\b[^\)\]]*[\)\]]"#,
        // After a dash, as Spotify names live versions: `Song - Live`, `Song - Live at Wembley`, `Song - Live 2003`.
        #"\s[-–—]\s*(live|unplugged)(\s*$|\s*[,(\[]|\s+(at|from|in|on|@|version|session|acoustic|recording)\b|\s+\d)"#,
        // A phrase anywhere: `Live at Leeds`, `Live from Amsterdam`, `Live @ DWMT`, `MTV Unplugged`.
        #"\blive\s+(at|from|@)\s"#,
        #"\b(live session|live concert|full concert|in concert|tiny desk|mtv unplugged)\b"#,
        // An album named only that.
        #"^\s*(live|unplugged)\s*$"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
}
