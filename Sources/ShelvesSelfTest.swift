import Foundation

/// `--shelves-selftest`: Singles and Live in the library, grouped from an invented music folder, and Singles and Live
/// picked in the tag table. Nothing is read from disk or written. Exits before the app starts.
enum ShelvesSelfTest {
    @MainActor static func run() -> Int32 {
        let report = TagEditSelfTest.Report()
        rules(report)
        library(report)
        table(report)
        print(report.failures == 0 ? "shelves: every check passed" : "shelves: \(report.failures) checks failed")
        return report.failures == 0 ? 0 : 1
    }

    // MARK: The rules

    private static func entry(_ title: String, album: String?, track: Int = 0, artist: String = "Mira Vale", tagged: Bool = true) -> AlbumShelves.Entry {
        AlbumShelves.Entry(title: title, artist: artist, album: album, track: track, tagged: tagged)
    }

    private static func rules(_ report: TagEditSelfTest.Report) {
        let entries = [
            entry("Paper Lanterns", album: nil),
            entry("Tidewater (Live at the Roundhouse)", album: nil),
            entry("Glass Harbour", album: "Unknown Album", track: 3),
            entry("Night Ferry", album: "Live", track: 7),
            entry("Slow Signal (Live)", album: "Singles", track: 2),
            entry("Low Tide", album: "Harbour EP"),
            entry("Lantern Song", album: "Harbour EP", track: 2),
            entry("Field Recording", album: nil, tagged: false),
        ] + (1 ... 4).map { entry("Open Water \($0)", album: "Open Water") }
        let shelves = AlbumShelves.shelves(of: entries)
        report.check(shelves[0] == .singles, "rules: a song without an album goes in Singles")
        report.check(shelves[1] == .live, "rules: a live title without an album goes in Live")
        report.check(shelves[2] == .singles, "rules: an album named Unknown Album counts as none, whatever the track number")
        report.check(shelves[3] == .live, "rules: an album tag of Live puts a numbered song in Live")
        report.check(shelves[4] == .singles, "rules: an album tag of Singles keeps a live title in Singles")
        report.check(shelves[5] == .singles, "rules: an unnumbered song of an album with fewer than 4 songs goes in Singles")
        report.check(shelves[6] == nil, "rules: a numbered song keeps its album")
        report.check(shelves[7] == nil, "rules: a song without an artist tag stays in its folder")
        report.check(shelves[8 ... 11].allSatisfy { $0 == nil }, "rules: an album with 4 songs stays an album")
        report.check(AlbumShelves.id(artist: "Mira Vale", shelf: .singles) == "mira vale\u{1F}\u{1E}singles", "rules: shelf ids match the iPhone's")
        report.check(AlbumShelf(albumTag: " live ") == .live && AlbumShelf(albumTag: "SINGLES") == .singles && AlbumShelf(albumTag: "Live at Leeds") == nil,
                     "rules: only an album of exactly Singles or Live names a shelf")
        let five = (1 ... 5).map { entry("Song \($0)", album: "Singles") }
        report.check(AlbumShelves.shelves(of: five).allSatisfy { $0 == .singles }, "rules: five songs tagged Singles stay on the shelf")
    }

    // MARK: The library

    /// A song of the invented library: its path under /music, and its tags. Nil tags for a file whose tags were never
    /// read, and an artist of nil for a file without an artist tag.
    private struct Made {
        let path: String
        let title: String?
        let artist: String?
        let album: String?
        let track: Int
    }

    private static let made: [Made] = [
        Made(path: "Mira Vale/Unknown Album/Paper Lanterns.m4a", title: "Paper Lanterns", artist: "Mira Vale", album: nil, track: 0),
        Made(path: "Mira Vale/Unknown Album/Tidewater (Live at the Roundhouse).m4a", title: "Tidewater (Live at the Roundhouse)", artist: "Mira Vale",
             album: nil, track: 0),
        Made(path: "Mira Vale/Unknown Album/03 Glass Harbour.m4a", title: "Glass Harbour", artist: "Mira Vale", album: "Unknown Album", track: 3),
        Made(path: "Mira Vale/Open Water/Open Water 1.m4a", title: "Open Water 1", artist: "Mira Vale", album: "Open Water", track: 0),
        Made(path: "Mira Vale/Open Water/Open Water 2.m4a", title: "Open Water 2", artist: "Mira Vale", album: "Open Water", track: 0),
        Made(path: "Mira Vale/Open Water/Open Water 3.m4a", title: "Open Water 3", artist: "Mira Vale", album: "Open Water", track: 0),
        Made(path: "Mira Vale/Open Water/Open Water 4.m4a", title: "Open Water 4", artist: "Mira Vale", album: "Open Water", track: 0),
        Made(path: "Mira Vale/Live/07 Night Ferry.m4a", title: "Night Ferry", artist: "Mira Vale", album: "Live", track: 7),
        Made(path: "June Harlow/Harbour Lights/01 Slow Signal.m4a", title: "Slow Signal", artist: "June Harlow", album: "Harbour Lights", track: 1),
        Made(path: "June Harlow/Low Tide/Low Tide.m4a", title: "Low Tide", artist: "June Harlow", album: "Low Tide", track: 0),
        Made(path: "2024-05-01/Field Recording.m4a", title: nil, artist: nil, album: nil, track: 0),
    ]

    /// The invented library as the music folders' index and the tags that `WebLibrary` read.
    private static func index() -> (FolderIndex, [WebLibrary.AlbumTags?]) {
        var folders: [FolderIndex.Folder] = [FolderIndex.Folder(path: "/music", id: "f0", name: "music", parent: nil)]
        var byPath = ["/music": 0]
        func folder(_ path: String) -> Int {
            if let known = byPath[path] { return known }
            let parent = folder((path as NSString).deletingLastPathComponent)
            folders.append(FolderIndex.Folder(path: path, id: "f\(folders.count)", name: (path as NSString).lastPathComponent, parent: parent))
            byPath[path] = folders.count - 1
            return folders.count - 1
        }
        var songs: [FolderIndex.Song] = []
        var tags: [WebLibrary.AlbumTags?] = []
        for (i, song) in made.enumerated() {
            let url = URL(fileURLWithPath: "/music/" + song.path)
            let name = url.deletingPathExtension().lastPathComponent
            songs.append(FolderIndex.Song(url: url, id: "s\(i)", name: name, search: name.lowercased(), added: Date(timeIntervalSince1970: Double(i)),
                                          folder: folder(url.deletingLastPathComponent().path)))
            tags.append(WebLibrary.AlbumTags(title: song.title, artist: song.artist, album: song.album, track: song.track, disc: 1, duration: 200))
        }
        let index = FolderIndex(roots: [0], folders: folders, songs: songs, newest: [], songIDs: [:], folderIDs: [:], full: false)
        return (index, tags)
    }

    private static func library(_ report: TagEditSelfTest.Report) {
        let (index, tags) = index()
        let albums = MacAlbums.group(index, tags: tags)
        func shown(_ artist: String) -> [String] { albums.filter { $0.artist == artist }.map(\.title) }
        report.check(!albums.contains { !$0.untagged && $0.title == "Unknown Album" }, "library: no Unknown Album for a song with an artist tag")
        report.check(shown("Mira Vale") == ["Open Water", "Singles", "Live"], "library: Singles and Live come after the albums (\(shown("Mira Vale")))")
        report.check(shown("June Harlow") == ["Harbour Lights", "Singles"], "library: a lone unnumbered song is a single (\(shown("June Harlow")))")
        let singles = albums.first { $0.id == AlbumShelves.id(artist: "Mira Vale", shelf: .singles) }
        report.check(singles?.shelf == .singles && singles?.songs.map(\.title) == ["Glass Harbour", "Paper Lanterns"],
                     "library: Singles holds the songs without an album, by title (\(singles?.songs.map(\.title) ?? []))")
        let live = albums.first { $0.id == AlbumShelves.id(artist: "Mira Vale", shelf: .live) }
        report.check(live?.shelf == .live && live?.songs.map(\.title) == ["Night Ferry", "Tidewater (Live at the Roundhouse)"],
                     "library: Live holds the live title and the song tagged Live (\(live?.songs.map(\.title) ?? []))")
        report.check(albums.first { $0.title == "Open Water" }?.songs.count == 4 && albums.first { $0.title == "Open Water" }?.shelf == nil,
                     "library: an album with 4 songs stays an album")
        report.check(albums.contains { $0.untagged && $0.title == "2024-05-01" }, "library: a folder without tags stays a folder")
        report.check(singles?.source == nil, "library: a shelf has no album link")

        let first = URL(fileURLWithPath: "/music/Mira Vale/Unknown Album/Paper Lanterns.m4a")
        let found = MacAlbums.album(of: first, index: index, tags: tags)
        report.check(found?.id == singles?.id && found?.songs.count == 2, "album of a song: a single finds its artist's Singles with both songs")
        let water = MacAlbums.album(of: URL(fileURLWithPath: "/music/Mira Vale/Open Water/Open Water 2.m4a"), index: index, tags: tags)
        report.check(water?.title == "Open Water" && water?.songs.count == 4, "album of a song: a song of an album finds the album")
        report.check(MacAlbums.album(of: URL(fileURLWithPath: "/elsewhere/Song.m4a"), index: index, tags: tags) == nil,
                     "album of a song: nil for a file outside the music folders")
    }

    // MARK: The tag table

    private static func row(_ title: String, album: String?, track: Int?) -> TagTableModel.Row {
        var tags = TagEdit.Tags()
        tags.title = title
        tags.artist = "Mira Vale"
        tags.album = album
        tags.track = track
        tags.format = "m4a"
        tags.editable = true
        return TagTableModel.Row(id: title, url: URL(fileURLWithPath: "/music/\(title).m4a"), tags: tags)
    }

    @MainActor private static func table(_ report: TagEditSelfTest.Report) {
        let albumCell = { (row: Int) in TagCell(row: row, field: .album) }
        // The songs of a shelf open as songs, never as an album.
        var m = TagTableModel(mode: .songs, rows: [row("Paper Lanterns", album: nil, track: nil), row("Glass Harbour", album: "Unknown Album", track: 3),
                                                   row("Night Ferry", album: "Live", track: 7)])
        report.check(!m.orders, "table: the songs of a shelf can't be dragged into a new order")
        m.click(albumCell(0))
        m.toggleShelf(.live)
        report.check(m.rows[0].value(.album) == "Live" && m.onShelf(.live), "table: Live goes into the album of the selected song")
        let edits = m.edits()
        report.check(edits.count == 1 && edits[0].change.album == "Live" && edits[0].change.track == nil && edits[0].change.trackCount == nil,
                     "table: the save writes the album and no track number")
        m.toggleShelf(.live)
        report.check(m.rows[0].value(.album) == "" && m.edits().isEmpty, "table: Live again takes the song back to no album")
        m.selectAll()
        m.toggleShelf(.singles)
        report.check(m.rows.allSatisfy { $0.value(.album) == "Singles" } && m.edits().allSatisfy { $0.change.track == nil },
                     "table: Singles goes into every selected song, and no track number is written")
        m.click(albumCell(2))
        m.toggleShelf(.singles)
        report.check(m.rows[2].value(.album) == "Live", "table: Singles again takes a song back to the album of its file")
        report.check(m.undo() && m.rows[2].value(.album) == "Singles", "table: ⌘Z takes a shelf back")
        m.click(albumCell(2))
        m.toggleShelf(.live)
        report.check(m.rows[2].value(.album) == "Live" && m.rows[2].changed(.album) == false, "table: Live on a song whose file names Live leaves it unchanged")

        // An album's sheet puts every song on the shelf through the album's field.
        m = TagTableModel(mode: .album, rows: (1 ... 4).map { row("Open Water \($0)", album: "Open Water", track: $0) })
        m.toggleShelf(.live)
        report.check(m.rows.allSatisfy { $0.value(.album) == "Live" } && m.onShelf(.live), "table: Live under an album's fields goes into every song")
        report.check(m.edits().count == 4 && m.edits().allSatisfy { $0.change.album == "Live" && $0.change.track == nil },
                     "table: the album's songs keep their track numbers")

        // The Downloads list has no Album column for the shelves of the sheet's footer.
        let downloads = TagTableModel(mode: .songs, rows: [row("Low Tide", album: nil, track: nil)], columns: [.title, .artist])
        report.check(downloads.shelfRows.isEmpty, "table: no shelves without an Album column")
    }
}
