import Foundation

/// The albums that collect an artist's songs that have no album of their own, like the songs that a link downloaded one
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

/// Which songs go in an artist's Singles and Live instead of an album of their own. The Mac's library and the iPhone
/// app both group their songs with these rules, so a song shows on the same shelf on both.
///
/// - An album tag of exactly "Singles" or "Live" puts the song on that shelf, whatever its track number.
/// - A song without an album tag, or with a name like "Unknown Album" in its place, goes in Singles, or in Live when its
///   title says it was played live.
/// - A song without a track number whose album has fewer than `albumSize` songs in the library goes in Singles, or in
///   Live when its title or its album says so. Once four songs of one album are in the library, they show as that album
///   again. Songs with track numbers keep their album however few they are, so a short EP or a single that came from a
///   whole download stays as it is.
/// - Songs without an artist tag are grouped under their folder's name and stay there.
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

    /// The shelf of each song, in the order of `entries`: nil for a song that its album lists.
    static func shelves(of entries: [Entry]) -> [AlbumShelf?] {
        var sizes: [String: Int] = [:]
        for entry in entries where entry.tagged && AlbumShelf(albumTag: entry.album) == nil {
            guard let album = entry.album, !isPlaceholder(album) else { continue }
            sizes[albumKey(artist: entry.artist, album: album), default: 0] += 1
        }
        return entries.map { entry -> AlbumShelf? in
            guard entry.tagged else { return nil }
            if let named = AlbumShelf(albumTag: entry.album) { return named }
            guard let album = entry.album, !isPlaceholder(album) else { return isLive(entry.title) ? .live : .singles }
            guard entry.track == 0, sizes[albumKey(artist: entry.artist, album: album), default: 0] < albumSize else { return nil }
            return isLive(entry.title) || isLive(album) ? .live : .singles
        }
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
