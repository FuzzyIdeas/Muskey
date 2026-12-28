import Foundation

// The sections and rows of the album grid, which the iPhone, the iPad and the Apple TV lay out the same way.

/// The albums under one heading of the grid: a letter, Untagged, or Albums for a small library.
struct SongsAlbumGroup: Identifiable {
    var title: String
    var indexLabel: String?
    var albums: [Album]
    /// The albums of the top shelf.
    var shelf = false
    /// The Recordings box, at the start of the presets, or of the top shelf without any.
    var box: RecordingsBox?
    /// The presets, the newest first, as the vinyl cabinet stands them from the top shelf on.
    var presets: [SongPreset] = []
    /// The albums of the bottom shelf.
    var bottom = false

    var id: String { shelf ? "top-shelf" : bottom ? "bottom-shelf" : presets.isEmpty ? title : "presets" }

    static let shelfTitle = "Top shelf"
    static let bottomTitle = "Bottom shelf"
    static let presetsTitle = "Blends"
    static let recordingsAndPresetsTitle = "Recordings and blends"

    /// The sections of the grid: the presets, with the Recordings box first while there are recordings, then the top shelf's
    /// albums, newest first, then the other albums under letters in A–Z or under one heading in the
    /// other orders, and the bottom shelf's albums last. `shelf` comes oldest first, as the vinyl cabinet stands it.
    /// Without presets the box starts the top shelf.
    static func sections(shelf: [Album], albums: [Album], bottom: [Album], box: RecordingsBox?, presets: [SongPreset] = [],
                         alphabetical: Bool) -> [SongsAlbumGroup] {
        let first = presets.isEmpty ? [] : [SongsAlbumGroup(title: box == nil ? presetsTitle : recordingsAndPresetsTitle, albums: [], box: box,
                                                            presets: presets.reversed())]
        let box = presets.isEmpty ? box : nil
        let top = first + (shelf.isEmpty && box == nil ? [] : [SongsAlbumGroup(title: shelfTitle, albums: shelf.reversed(), shelf: true, box: box)])
        let last = bottom.isEmpty ? [] : [SongsAlbumGroup(title: bottomTitle, albums: bottom, bottom: true)]
        return top + (alphabetical ? groups(albums) : drawn(albums)) + last
    }

    /// Up to this many albums show under one Albums heading, without letters.
    static let unlettered = 24

    /// The albums in A–Z, under the first letters of their artists once there are more than `unlettered`.
    static func groups(_ albums: [Album]) -> [SongsAlbumGroup] {
        guard albums.count > unlettered else { return albums.isEmpty ? [] : [SongsAlbumGroup(title: "Albums", albums: albums)] }
        // The albums come by artist, so an artist's albums are next to each other.
        var artists: [(name: String, albums: [Album])] = []
        for album in albums {
            if let last = artists.indices.last, artists[last].name == album.artist {
                artists[last].albums.append(album)
            } else {
                artists.append((album.artist, [album]))
            }
        }
        var groups: [SongsAlbumGroup] = []
        for artist in artists {
            let untagged = artist.albums.allSatisfy(\.untagged)
            let title = untagged ? "Untagged" : letter(of: artist.name)
            if let last = groups.indices.last, groups[last].title == title {
                groups[last].albums += artist.albums
            } else {
                groups.append(SongsAlbumGroup(title: title, indexLabel: untagged ? nil : title, albums: artist.albums))
            }
        }
        return groups
    }

    /// The first letter of a name without its accent, as the index shows it: Ș is under S, and digits under #.
    static func letter(of name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespaces).first else { return "#" }
        let letter = String(first).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).uppercased()
        return letter.first?.isLetter == true ? letter : "#"
    }

    /// Recently added, Smart and Random: every album under one heading, in the order of the songs face.
    static func drawn(_ albums: [Album]) -> [SongsAlbumGroup] {
        albums.isEmpty ? [] : [SongsAlbumGroup(title: "Albums", albums: albums)]
    }

    /// The rows of the section. The Recordings box takes the first place of the first row.
    func rows(of columns: Int) -> [SongsSleeveRowItems] {
        if !presets.isEmpty {
            let first = min(max(columns - (box == nil ? 0 : 1), 0), presets.count)
            return [SongsSleeveRowItems(albums: [], box: box, presets: Array(presets[..<first]))]
                + stride(from: first, to: presets.count, by: columns).map {
                    SongsSleeveRowItems(albums: [], presets: Array(presets[$0 ..< min($0 + columns, presets.count)]))
                }
        }
        guard let box else {
            return stride(from: 0, to: albums.count, by: columns).map { SongsSleeveRowItems(albums: Array(albums[$0 ..< min($0 + columns, albums.count)])) }
        }
        let first = min(max(columns - 1, 0), albums.count)
        return [SongsSleeveRowItems(albums: Array(albums[..<first]), box: box)]
            + stride(from: first, to: albums.count, by: columns).map { SongsSleeveRowItems(albums: Array(albums[$0 ..< min($0 + columns, albums.count)])) }
    }
}

/// The albums or the presets of one row of the grid, after the Recordings box on the first row.
struct SongsSleeveRowItems: Identifiable {
    var albums: [Album]
    var box: RecordingsBox?
    var presets: [SongPreset] = []
    var id: String { box != nil ? "recordings-box" : albums.first?.id ?? presets.first?.id ?? "" }

    /// The id that the list scrolls to, for the row whose first album has this id.
    static func scrollID(_ id: String) -> String { "sleeve-row." + id }
    var scrollID: String { Self.scrollID(id) }
}
