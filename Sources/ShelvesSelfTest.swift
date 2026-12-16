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

    private static func entry(_ title: String, album: String?, track: Int = 0, artist: String = "Mira Vale", tagged: Bool = true,
                              mark: AlbumShelfMark? = nil) -> AlbumShelves.Entry
    {
        AlbumShelves.Entry(title: title, artist: artist, album: album, track: track, tagged: tagged, mark: mark)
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
        report.check(shelves[6] == nil, "rules: a numbered song of an album with two songs keeps its album")
        report.check(shelves[7] == nil, "rules: a song without an artist tag stays in its folder")
        report.check(shelves[8 ... 11].allSatisfy { $0 == nil }, "rules: an album with 4 songs stays an album")
        report.check(AlbumShelves.id(artist: "Mira Vale", shelf: .singles) == "mira vale\u{1F}\u{1E}singles", "rules: shelf ids match the iPhone's")
        report.check(AlbumShelf(albumTag: " live ") == .live && AlbumShelf(albumTag: "SINGLES") == .singles && AlbumShelf(albumTag: "Live at Leeds") == nil,
                     "rules: only an album of exactly Singles or Live names a shelf")
        let five = (1 ... 5).map { entry("Song \($0)", album: "Singles") }
        report.check(AlbumShelves.shelves(of: five).allSatisfy { $0 == .singles }, "rules: five songs tagged Singles stay on the shelf")
        marks(report)
    }

    /// An album of one song, and the marks that Single, Live and Album write.
    private static func marks(_ report: TagEditSelfTest.Report) {
        let entries = [
            entry("Bright Coast", album: "Bright Coast", track: 1),
            entry("Harbour Echo", album: "Harbour Echo (Live at the Roundhouse)", track: 1),
            entry("Kept Song", album: "Kept", track: 1, mark: .album),
            entry("Night Train", album: "Night Train", track: 1, mark: .live),
            entry("EP One", album: "Coast EP", track: 1, mark: .single),
            entry("EP Two", album: "Coast EP", track: 2),
            entry("EP Three", album: "Coast EP", track: 3),
            entry("Wide Open", album: "Wide Open", track: 1, artist: "June Harlow"),
            entry("Wide Open (Radio Edit)", album: "Wide Open", track: 2, artist: "June Harlow"),
            entry("Album Mark Without Album", album: nil, mark: .album),
            entry("Field Song", album: "Field", tagged: false, mark: .single),
        ]
        let shelves = AlbumShelves.shelves(of: entries)
        report.check(shelves[0] == .singles, "marks: the only song of an album goes in Singles, also with track 1")
        report.check(shelves[1] == .live, "marks: the only song of a live album goes in Live")
        report.check(shelves[2] == nil, "marks: Album keeps the only song as an album")
        report.check(shelves[3] == .live, "marks: Live puts a song in Live")
        report.check(shelves[4] == .singles && shelves[5] == nil && shelves[6] == nil,
                     "marks: Single takes one song out of an album, and the album keeps its other numbered songs")
        report.check(shelves[7] == nil && shelves[8] == nil, "marks: two numbered songs of an album keep it")
        report.check(shelves[9] == .singles, "marks: Album on a song without an album leaves it in Singles")
        report.check(shelves[10] == nil, "marks: a song without an artist tag stays in its folder whatever its mark")
        let alone = AlbumShelves.alone(entries)
        report.check(alone == [true, true, true, true, false, false, false, false, false, false, false],
                     "marks: the only songs of their albums are found (\(alone))")
        let first = entries[0]
        report.check(AlbumShelves.lone(first) == .single && AlbumShelves.lone(entries[1]) == .live, "marks: a live album name starts on Live")
        report.check(AlbumShelves.mark(for: .single, first) == nil && AlbumShelves.mark(for: .album, first) == .album
            && AlbumShelves.mark(for: .single, entries[1]) == .single && AlbumShelves.mark(for: .live, entries[1]) == nil,
            "marks: a pick that the song shows as without a mark writes none")
        report.check(AlbumShelfMark(text: " Live ") == .live && AlbumShelfMark(text: "ep") == nil && AlbumShelfMark(text: nil) == nil,
                     "marks: read from the file's text in any case")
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
        var mark: AlbumShelfMark? = nil
        var albumArtist: String? = nil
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
        Made(path: "Fen Ashby/Bright Coast/01 Bright Coast.m4a", title: "Bright Coast", artist: "Fen Ashby", album: "Bright Coast", track: 1,
             mark: .album),
        Made(path: "Fen Ashby/Night Train/01 Night Train.m4a", title: "Night Train", artist: "Fen Ashby", album: "Night Train", track: 1),
        // An album made from a playlist: each song names its own artist, and the album names the playlist's owner.
        Made(path: "Riverton Radio/Road Mix/01 Coast Road.m4a", title: "Coast Road", artist: "Coastal Radio", album: "Road Mix", track: 1,
             albumArtist: "Riverton Radio"),
        Made(path: "Riverton Radio/Road Mix/02 Harbour Run.m4a", title: "Harbour Run", artist: "June Harlow", album: "Road Mix", track: 2,
             albumArtist: "Riverton Radio"),
        Made(path: "Riverton Radio/Road Mix/03 Night Drive.m4a", title: "Night Drive", artist: "Ola Brandt", album: "Road Mix", track: 3,
             albumArtist: "Riverton Radio"),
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
            tags.append(WebLibrary.AlbumTags(title: song.title, artist: song.artist, album: song.album, track: song.track, disc: 1, duration: 200,
                                             shelf: song.mark, albumArtist: song.albumArtist))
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
        report.check(shown("June Harlow") == ["Singles"] && albums.first { $0.id == AlbumShelves.id(artist: "June Harlow", shelf: .singles) }?.songs.count == 2,
                     "library: the only song of an album is a single, numbered or not (\(shown("June Harlow")))")
        report.check(shown("Fen Ashby") == ["Bright Coast", "Singles"], "library: Album keeps a song as an album, and Singles has the other (\(shown("Fen Ashby")))")
        let lone = MacAlbums.alone([URL(fileURLWithPath: "/music/Fen Ashby/Bright Coast/01 Bright Coast.m4a"),
                                    URL(fileURLWithPath: "/music/Mira Vale/Open Water/Open Water 1.m4a")], index: index, tags: tags)
        report.check(lone == ["/music/Fen Ashby/Bright Coast/01 Bright Coast.m4a"], "library: the tag sheet finds the only song of an album (\(lone))")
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
        let mix = albums.first { $0.title == "Road Mix" }
        report.check(shown("Riverton Radio") == ["Road Mix"] && mix?.songs.map(\.title) == ["Coast Road", "Harbour Run", "Night Drive"],
                     "library: an album artist keeps the songs of several artists in one album (\(shown("Riverton Radio")))")
        report.check(shown("Coastal Radio").isEmpty && shown("Ola Brandt").isEmpty,
                     "library: no Singles for an artist that only has songs on an album of an album artist")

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

    /// Single, Live and Album for the only song of an album.
    @MainActor private static func releases(_ report: TagEditSelfTest.Report) {
        // An album that downloads with one song: its row waits for its file.
        var tags = TagEdit.Tags()
        tags.title = "Bright Coast"
        tags.artist = "Fen Ashby"
        tags.album = "Bright Coast"
        tags.track = 1
        tags.editable = true
        var m = TagTableModel(mode: .album, rows: [TagTableModel.Row(id: "job-0", url: nil, tags: tags, download: .queued)])
        report.check(m.releaseRows == [0] && m.isRelease(.single) && !m.hasChanges, "release: an album of one song starts on Single, unchanged")
        m.setRelease(.album)
        report.check(m.isRelease(.album) && m.change(of: 0).shelf == "album" && m.hasChanges, "release: Album writes the mark")
        var arrived = tags
        arrived.format = "m4a"
        m.arrived("job-0", url: URL(fileURLWithPath: "/music/Fen Ashby/Bright Coast/01 Bright Coast.m4a"), tags: arrived)
        report.check(m.isRelease(.album) && m.edits().first?.change.shelf == "album", "release: the pick stays once the file arrives")
        m.setRelease(.single)
        report.check(m.isRelease(.single) && m.change(of: 0).shelf == nil && !m.hasChanges, "release: Single again writes nothing")
        report.check(m.undo() && m.isRelease(.album), "release: ⌘Z takes a pick back")
        m.setRelease(.live)
        report.check(m.change(of: 0).shelf == "live", "release: Live writes the mark")

        tags.title = "Harbour Echo (Live)"
        m = TagTableModel(mode: .album, rows: [TagTableModel.Row(id: "job-1", url: nil, tags: tags)])
        report.check(m.isRelease(.live), "release: a live title starts on Live")
        m.setRelease(.single)
        report.check(m.change(of: 0).shelf == "single", "release: Single on a live title writes the mark")
        for state in [TagTableModel.Download.skipped, .failed] {
            m = TagTableModel(mode: .album, rows: [TagTableModel.Row(id: "job-2", url: nil, tags: tags, download: state)])
            report.check(m.releaseRows.isEmpty, "release: a song that is \(state == .skipped ? "in the library already" : "failed") gets no pick")
        }

        // A file that has the mark already.
        var marked = tags
        marked.title = "Bright Coast"
        marked.shelf = .album
        marked.format = "m4a"
        m = TagTableModel(mode: .songs, rows: [TagTableModel.Row(id: "a", url: URL(fileURLWithPath: "/music/a.m4a"), tags: marked),
                                               row("Open Water 1", album: "Open Water", track: 1)])
        m.alone = ["a"]
        m.click(TagCell(row: 0, field: .title))
        report.check(m.releaseRows == [0] && m.isRelease(.album), "release: the selected only song of an album shows its mark")
        m.setRelease(.single)
        report.check(m.edits().first?.change.shelf == "", "release: Single removes the mark of Album")
        m.click(TagCell(row: 1, field: .title))
        report.check(m.releaseRows.isEmpty, "release: a song of a bigger album gets Singles and Live instead")
        m.selectAll()
        report.check(m.releaseRows.isEmpty, "release: not for a selection with a song of a bigger album")

        var mp3 = marked
        mp3.format = "mp3"
        m = TagTableModel(mode: .songs, rows: [TagTableModel.Row(id: "b", url: URL(fileURLWithPath: "/music/b.mp3"), tags: mp3)])
        m.alone = ["b"]
        report.check(m.releaseRows == [0], "release: an MP3 too, which keeps the mark in a TXXX frame")
        m = TagTableModel(mode: .album, rows: (1 ... 2).map { row("Open Water \($0)", album: "Open Water", track: $0) })
        report.check(m.releaseRows.isEmpty, "release: not for an album of two songs")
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

        releases(report)

        // The Downloads list has no Album column for the shelves of the sheet's footer.
        let downloads = TagTableModel(mode: .songs, rows: [row("Low Tide", album: nil, track: nil)], columns: [.title, .artist])
        report.check(downloads.shelfRows.isEmpty, "table: no shelves without an Album column")
    }
}
