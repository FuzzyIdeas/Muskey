@testable import Muskey
import XCTest

/// Singles and Live, which collect an artist's songs that were downloaded one at a time, and Full Album, which finds
/// the whole album of an album made of such songs.
@MainActor
final class AlbumShelvesTests: XCTestCase {
    private func song(_ path: String, title: String? = nil, artist: String = "Ada Vale", album: String = "Low Tide", track: Int = 0,
                      disc: Int = 1, mac: String? = nil, albumFromFolder: Bool? = false, untagged: Bool? = false, alone: Bool? = nil,
                      mark: AlbumShelfMark? = nil) -> Song {
        let name = title ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let source: SongSource = mac.map { .mac(macID: $0, songID: path) } ?? .local(path: path)
        let id = mac.map { "mac:\($0):\(path)" } ?? "local:\(path)"
        return Song(id: id, source: source, title: name, artist: artist, album: album, trackNumber: track, discNumber: disc, duration: 200,
                    size: 1000, untagged: untagged, albumFromFolder: albumFromFolder, downloadedAlone: alone, shelfMark: mark)
    }

    // MARK: Live

    func testLiveTitles() {
        for title in ["Aproape (Live, la TEDx Bucharest)", "Soarele Tau [Live X Tour- Official]", "Beverly (Unplugged At CBC)",
                      "Papercut (Live at BBC1)", "Yellow - Live at Glastonbury", "Yellow - Live", "Yellow - Live 2003",
                      "Live at the Roundhouse, London", "Dor de Mare [Live @ Club]", "Tiny Desk Concert",
                      "Coyotes (live)", "Full Concert", "Song - Live Version"] {
            XCTAssertTrue(AlbumShelves.isLive(title), title)
        }
        for title in ["Live Forever", "Oasis - Live Forever", "Live and Let Die", "Live in the Moment", "Alive", "Deliver",
                      "Live Your Life", "Olivia", "Lively (feat. X)", "Song - Liverpool Mix"] {
            XCTAssertFalse(AlbumShelves.isLive(title), title)
        }
    }

    func testLiveAlbumNames() {
        XCTAssertTrue(AlbumShelves.isLive("Live"))
        XCTAssertTrue(AlbumShelves.isLive("Live at Leeds"))
        XCTAssertTrue(AlbumShelves.isLive("MTV Unplugged in New York"))
        XCTAssertFalse(AlbumShelves.isLive("Live Through This"))
    }

    // MARK: Which songs go on a shelf

    func testLooseSongsOfSmallAlbumsGoInSingles() {
        let songs = [
            song("a.m4a", album: "One"),
            song("b.m4a", album: "Two"), song("c.m4a", album: "Two"), song("d.m4a", album: "Two"),
            song("e.m4a", title: "Paper Lanterns (Live)", album: "Three"),
        ]
        let shelves = AlbumShelves.shelves(of: songs)
        XCTAssertEqual(shelves["local:a.m4a"], .singles)
        XCTAssertEqual(shelves["local:d.m4a"], .singles, "three songs of an album are still singles")
        XCTAssertEqual(shelves["local:e.m4a"], .live)
    }

    func testFourSongsOfAnAlbumShowAsTheAlbum() {
        let songs = (1 ... 4).map { song("\($0).m4a", album: "Four") }
        XCTAssertTrue(AlbumShelves.shelves(of: songs).isEmpty)
    }

    func testSongsWithTrackNumbersKeepTheirAlbum() {
        // A two-song EP from a whole download.
        let songs = [song("ep/1.m4a", album: "EP", track: 1), song("ep/2.m4a", album: "EP", track: 2)]
        XCTAssertTrue(AlbumShelves.shelves(of: songs).isEmpty)
    }

    func testTheOnlySongOfAnAlbumIsASingleWithItsTrackNumber() {
        // Spotify and YouTube Music list a single as an album of one song, numbered 1.
        let songs = [song("Fen Ashby/New Day/01 New Day.m4a", artist: "Fen Ashby", album: "New Day", track: 1),
                     song("s/1.m4a", title: "Song (Live)", album: "Single", track: 1)]
        let shelves = AlbumShelves.shelves(of: songs)
        XCTAssertEqual(shelves["local:Fen Ashby/New Day/01 New Day.m4a"], .singles)
        XCTAssertEqual(shelves["local:s/1.m4a"], .live)
    }

    func testMarksPickTheShelfOrKeepTheAlbum() {
        let songs = [song("a.m4a", album: "Kept", track: 1, mark: .album),
                     song("b.m4a", album: "Night Train", track: 1, mark: .live),
                     song("ep/1.m4a", album: "EP", track: 1, mark: .single), song("ep/2.m4a", album: "EP", track: 2),
                     song("ep/3.m4a", album: "EP", track: 3)]
        let shelves = AlbumShelves.shelves(of: songs)
        XCTAssertNil(shelves["local:a.m4a"], "Album keeps the only song as an album")
        XCTAssertEqual(shelves["local:b.m4a"], .live)
        XCTAssertEqual(shelves["local:ep/1.m4a"], .singles, "Single takes a song out of its album")
        XCTAssertNil(shelves["local:ep/2.m4a"], "the album keeps its other numbered songs")
        let library = Library()
        library.localSongs = songs
        XCTAssertEqual(library.aloneIDs, ["local:a.m4a", "local:b.m4a"])
        XCTAssertEqual(library.album(of: songs[0])?.title, "Kept")
        XCTAssertEqual(library.album(of: songs[1])?.title, "Live")
    }

    func testTheEditorOffersSingleLiveOrAlbum() {
        var tags = TagEdit.Tags()
        tags.title = "New Day"
        tags.artist = "Fen Ashby"
        tags.album = "New Day"
        tags.track = 1
        tags.format = "m4a"
        tags.editable = true
        var draft = TagDraft(rows: [TagRow(id: "a", tags: tags)])
        XCTAssertTrue(draft.isRelease(.single, rows: ["a"]), "Single by default")
        XCTAssertFalse(draft.changed)
        draft.setRelease(.album, rows: ["a"])
        XCTAssertTrue(draft.isRelease(.album, rows: ["a"]))
        XCTAssertEqual(draft.rows[0].change.shelf, "album")
        draft.setRelease(.single, rows: ["a"])
        XCTAssertNil(draft.rows[0].change.shelf, "the default writes no mark")
        XCTAssertFalse(draft.changed)
        draft.undo()
        XCTAssertTrue(draft.isRelease(.album, rows: ["a"]))
        tags.shelf = .live
        draft = TagDraft(rows: [TagRow(id: "b", tags: tags)])
        XCTAssertTrue(draft.isRelease(.live, rows: ["b"]), "the file's mark")
        draft.setRelease(.single, rows: ["b"])
        XCTAssertEqual(draft.rows[0].change.shelf, "", "Single removes a mark of Live")
        tags.shelf = nil
        tags.title = "New Day (Live at the Pier)"
        draft = TagDraft(rows: [TagRow(id: "c", tags: tags)])
        XCTAssertTrue(draft.isRelease(.live, rows: ["c"]), "a live title starts on Live")
        draft.setRelease(.single, rows: ["c"])
        XCTAssertEqual(draft.rows[0].change.shelf, "single")
    }

    /// The Release menu at the end of the Album field names where the library shows the songs, and a pick writes what
    /// the Singles, Live and Release pills wrote.
    func testTheReleaseMenuNamesTheShelfAndPicksIt() {
        func tags(_ title: String, album: String?, track: Int) -> TagEdit.Tags {
            var tags = TagEdit.Tags()
            tags.title = title
            tags.artist = "Fen Ashby"
            tags.album = album
            tags.track = track
            tags.format = "m4a"
            tags.editable = true
            return tags
        }
        var album = TagDraft(rows: [TagRow(id: "a", tags: tags("One", album: "Harbour", track: 1)), TagRow(id: "b", tags: tags("Two", album: "Harbour", track: 2))])
        XCTAssertEqual(album.release(alone: [], from: nil), .album)
        XCTAssertNil(album.pickRelease(.single, alone: [], from: nil))
        XCTAssertEqual(album.rows.map { $0[.album] }, ["Singles", "Singles"])
        XCTAssertEqual(album.release(alone: [], from: nil), .single)
        XCTAssertNil(album.pickRelease(.album, alone: [], from: nil))
        XCTAssertEqual(album.rows.map { $0[.album] }, ["Harbour", "Harbour"], "Album gives the songs their album back")
        album.undo()
        XCTAssertEqual(album.rows.map { $0[.album] }, ["Singles", "Singles"], "one Undo takes back Album")
        album.rows[1][.album] = "Harbour"
        XCTAssertNil(album.release(alone: [], from: nil), "Singles beside an album shows Mixed")

        // A file named Singles has no album to go back to, so Album asks for a name and the menu keeps Single.
        var named = TagDraft(rows: [TagRow(id: "c", tags: tags("Three", album: "Singles", track: 0))])
        XCTAssertEqual(named.release(rows: ["c"], alone: [], from: nil), .single)
        XCTAssertEqual(named.pickRelease(.album, rows: ["c"], alone: [], from: nil), "c")
        XCTAssertEqual(named.rows[0][.album], "")
        XCTAssertEqual(named.release(rows: ["c"], alone: [], from: nil), .single)

        // A live song without an album shows on Live, as the library groups it.
        let loose = TagDraft(rows: [TagRow(id: "d", tags: tags("Four (Live at the Pier)", album: nil, track: 0))])
        XCTAssertEqual(loose.release(rows: ["d"], alone: [], from: nil), .live)

        // The only song of an album takes the marks.
        var alone = TagDraft(rows: [TagRow(id: "e", tags: tags("Five", album: "Five", track: 1))])
        XCTAssertEqual(alone.release(alone: ["e"], from: nil), .single)
        XCTAssertNil(alone.pickRelease(.album, alone: ["e"], from: nil))
        XCTAssertEqual(alone.release(alone: ["e"], from: nil), .album)
        XCTAssertEqual(alone.rows[0].change.shelf, "album")
        XCTAssertEqual(alone.rows[0][.album], "Five")
    }

    func testFoldersWithoutTagsStayFolders() {
        let songs = [song("2024-05-01/a.m4a", artist: "2024-05-01", album: "2024-05-01", untagged: true)]
        XCTAssertTrue(AlbumShelves.shelves(of: songs).isEmpty)
    }

    func testSongsWithoutAnAlbumAlwaysGoOnAShelf() {
        // Five loose songs at the top of the Muskey folder would otherwise make an album named iPhone.
        let songs = (1 ... 5).map { song("Ada Vale - \($0).m4a", album: "iPhone", albumFromFolder: true) }
        let shelves = AlbumShelves.shelves(of: songs)
        XCTAssertEqual(shelves.count, 5)
        XCTAssertTrue(shelves.values.allSatisfy { $0 == .singles })
    }

    func testOlderIndexSongsAtTheTopCountAsWithoutAnAlbum() {
        let old = song("Ada Vale - Song.m4a", album: "iPhone", albumFromFolder: nil)
        XCTAssertTrue(old.albumless)
        XCTAssertFalse(song("Ada Vale/iPhone/Song.m4a", album: "iPhone", albumFromFolder: nil).albumless)
        XCTAssertNotEqual(old.coverID, song("Ada Vale - Other.m4a", album: "iPhone", albumFromFolder: nil).coverID,
                          "songs without an album keep their own covers")
    }

    func testAnAlbumTagOfSinglesOrLivePicksTheShelf() {
        let songs = [song("a.m4a", album: "Live", track: 3), song("b.m4a", title: "B (Live)", album: "Singles", track: 1),
                     song("c.m4a", album: "Unknown Album", track: 2), song("Ada Vale/Low Tide/d.m4a", album: "Low Tide", track: 4, albumFromFolder: true)]
        let shelves = AlbumShelves.shelves(of: songs)
        XCTAssertEqual(shelves["local:a.m4a"], .live, "a numbered song tagged Live")
        XCTAssertEqual(shelves["local:b.m4a"], .singles, "a live title tagged Singles")
        XCTAssertEqual(shelves["local:c.m4a"], .singles, "Unknown Album names no album")
        XCTAssertEqual(shelves["local:Ada Vale/Low Tide/d.m4a"], .singles, "a numbered song without an album tag")
    }

    func testTheEditorPutsSongsOnAShelfAndTakesThemOff() {
        var tags = TagEdit.Tags()
        tags.album = "Harbour EP"
        tags.editable = true
        var draft = TagDraft(rows: [TagRow(id: "a", tags: tags), TagRow(id: "b", tags: tags)])
        draft.toggleShelf(.live, rows: ["a"])
        XCTAssertEqual(draft.rows[0][.album], "Live")
        XCTAssertEqual(draft.rows[1][.album], "Harbour EP")
        XCTAssertTrue(draft.onShelf(.live, rows: ["a"]))
        XCTAssertNil(draft.rows[0].change.track, "no track number for a shelf")
        draft.toggleShelf(.live, rows: ["a"])
        XCTAssertEqual(draft.rows[0][.album], "Harbour EP", "back to the album of the file")
        draft.toggleShelf(.singles)
        XCTAssertTrue(draft.onShelf(.singles))
    }

    func testTheSheetOfAShelfShowsItsSongsOnIt() {
        func row(_ id: String, album: String, format: String = "m4a") -> TagRow {
            var tags = TagEdit.Tags()
            tags.album = album
            tags.format = format
            tags.editable = true
            return TagRow(id: id, tags: tags)
        }
        var draft = TagDraft(rows: [row("a", album: "Paper Kite"), row("b", album: "Salt Road", format: "mp3")])
        XCTAssertFalse(draft.onShelf(.singles), "no album tag names Singles")
        XCTAssertTrue(draft.onShelf(.singles, from: .singles), "songs alone in their albums, opened from Singles")
        XCTAssertFalse(draft.onShelf(.live, from: .singles))

        draft.toggleShelf(.singles, from: .singles)
        XCTAssertEqual(draft.rows.map(\.shelf), [.album, .album], "taken off with the Album mark, in an MP3 too")
        XCTAssertEqual(draft.rows.map { $0[.album] }, ["Paper Kite", "Salt Road"], "the album tags stay")
        XCTAssertFalse(draft.onShelf(.singles, from: .singles))

        draft.toggleShelf(.live, from: .singles)
        XCTAssertTrue(draft.onShelf(.live, from: .singles))
        XCTAssertFalse(draft.onShelf(.singles, from: .singles))

        var typed = TagDraft(rows: [row("a", album: "Paper Kite")])
        typed.set("Lantern Days", row: "a", field: .album)
        XCTAssertFalse(typed.onShelf(.singles, from: .singles), "a new album is no longer the shelf's")
    }

    func testAnAlbumNamedLiveGoesInLive() {
        let songs = [song("a.m4a", title: "Intro", album: "Live at Leeds")]
        XCTAssertEqual(AlbumShelves.shelves(of: songs)["local:a.m4a"], .live)
    }

    // MARK: The library

    func testShelvesComeAfterTheAlbumsOfTheArtist() {
        let songs = (1 ... 4).map { song("full/\($0).m4a", album: "Zebra") } + [song("x.m4a", album: "One"),
                                                                             song("y.m4a", title: "Y (Live)", album: "Two")]
        let shelves = AlbumShelves.shelves(of: songs)
        let artists = Library.artists(of: songs, shelves: shelves)
        XCTAssertEqual(artists.count, 1)
        XCTAssertEqual(artists[0].albums.map(\.title), ["Zebra", "Singles", "Live"])
        XCTAssertEqual(artists[0].albums[1].shelf, .singles)
        XCTAssertEqual(artists[0].albums[1].id, AlbumShelves.id(artist: "Ada Vale", shelf: .singles))
    }

    func testLibraryFindsTheShelfOfASongAndHidesIt() throws {
        let library = Library()
        let single = song("x.m4a", album: "One")
        let other = song("full/1.m4a", album: "Full", track: 1)
        library.localSongs = [single, other, song("full/2.m4a", album: "Full", track: 2)]
        let shelfID = AlbumShelves.id(artist: "Ada Vale", shelf: .singles)
        XCTAssertEqual(library.albumID(of: single), shelfID)
        XCTAssertEqual(library.album(of: single)?.title, "Singles")
        XCTAssertEqual(library.albumID(of: other), other.albumID)
        let shelf = try XCTUnwrap(library.album(id: shelfID))
        library.hidden = HiddenSet([.album(shelf)])
        XCTAssertTrue(library.hides(single))
        XCTAssertFalse(library.hides(other))
        // The hidden Singles leaves the artists for the bottom shelf, with its song.
        XCTAssertFalse(library.artists.flatMap(\.albums).contains { $0.id == shelfID })
        XCTAssertEqual(library.hiddenAlbums.map(\.id), [shelfID])
        XCTAssertEqual(library.album(id: shelfID)?.songs.map(\.id), [single.id])
    }

    /// The songs of an album with an album artist stay one album under that artist, as on a compilation or an album made
    /// from a playlist, though each song names its own artist. None of them goes on its artist's Singles.
    func testAnAlbumArtistKeepsAnAlbumOfSeveralArtistsTogether() throws {
        let artists = ["June Harlow", "Ferris Lane", "Ola Brandt", "June Harlow", "Coastal Radio"]
        let songs = (1 ... 15).map { n in
            var song = song("Riverton Radio/Road Mix/\(n).m4a", title: "Track \(n)", artist: artists[n % artists.count], album: "Road Mix", track: n)
            song.albumArtist = "Riverton Radio"
            return song
        } + [song("June Harlow/Open Road/1.m4a", title: "Open Road", artist: "June Harlow", album: "Open Road", track: 1)]
        let shelves = AlbumShelves.shelves(of: songs)
        XCTAssertTrue(shelves.keys.allSatisfy { $0.hasPrefix("local:June Harlow/") }, "only the song of an album of its own")
        let library = Library.artists(of: songs, shelves: shelves)
        let radio = try XCTUnwrap(library.first { $0.name == "Riverton Radio" })
        XCTAssertEqual(radio.albums.map(\.title), ["Road Mix"])
        XCTAssertEqual(radio.albums[0].songs.count, 15)
        XCTAssertEqual(radio.albums[0].songs.map(\.trackNumber), Array(1 ... 15))
        XCTAssertTrue(radio.albums[0].severalArtists)
        XCTAssertEqual(radio.albums[0].otherArtist(of: radio.albums[0].songs[0]), "Ferris Lane")
        XCTAssertNil(library.first { $0.name == "Ferris Lane" }, "no shelf for an artist that only has songs on the album")
        XCTAssertEqual(library.first { $0.name == "June Harlow" }?.albums.map(\.title), ["Singles"])
    }

    /// A song without an album artist is listed under its own artist, as before.
    func testASongWithoutAnAlbumArtistKeepsItsArtist() {
        let plain = song("a.m4a", album: "Low Tide", track: 1)
        XCTAssertEqual(plain.albumOwner, "Ada Vale")
        XCTAssertEqual(plain.albumID, "ada vale\u{1F}low tide")
    }

    func testHintsOrderSinglesInTheirAlbum() {
        let songs = (["Second", "Fourth", "First", "Third"]).map { song("\($0).m4a", title: $0, album: "Four") }
        let key = { AlbumNames.matchKey($0, artist: "Ada Vale") }
        let hints = [songs[0].albumID: [key("First"): 1, key("Second"): 2, key("Third"): 3, key("Fourth"): 4]]
        let artists = Library.artists(of: songs, hints: hints)
        XCTAssertEqual(artists[0].albums[0].songs.map(\.title), ["First", "Second", "Third", "Fourth"])
    }

    // MARK: Full Album

    func testFullAlbumShowsOnAlbumsOfSongsDownloadedAlone() {
        let whole = Album(id: "a", title: "Low Tide", artist: "Ada Vale", songs: (1 ... 4).map { song("Ada Vale/Low Tide/\($0).m4a", track: $0) })
        XCTAssertFalse(FullAlbums.misses(whole, hints: [:]))
        let gap = Album(id: "a", title: "Low Tide", artist: "Ada Vale", songs: [1, 2, 4, 5].map { song("Ada Vale/Low Tide/\($0).m4a", track: $0) })
        XCTAssertFalse(FullAlbums.misses(gap, hints: [:]), "tracks left out on purpose")
        let unnumbered = Album(id: "a", title: "Low Tide", artist: "Ada Vale", songs: (1 ... 9).map { song("Ada Vale/Low Tide/\($0).m4a") })
        XCTAssertFalse(FullAlbums.misses(unnumbered, hints: [:]), "a whole album whose files have no track numbers")
        let loose = Album(id: "a", title: "Low Tide", artist: "Ada Vale", songs: (1 ... 4).map { song("Ada Vale - \($0).m4a") })
        XCTAssertTrue(FullAlbums.misses(loose, hints: [:]))
        let mixed = Album(id: "a", title: "Low Tide", artist: "Ada Vale",
                          songs: [song("Ada Vale/Low Tide/01 One.m4a", track: 1), song("Ada Vale - Two.m4a", title: "Two")])
        XCTAssertTrue(FullAlbums.misses(mixed, hints: [:]), "an album with one song downloaded alone")
        let moved = Album(id: "a", title: "Low Tide", artist: "Ada Vale",
                          songs: [song("Ada Vale/Low Tide/01 One.m4a", track: 1), song("Ada Vale/Low Tide/Two.m4a", title: "Two", alone: true)])
        XCTAssertTrue(FullAlbums.misses(moved, hints: [:]), "a song downloaded alone that a Mac moved into its album's folder")
        let unmarked = Album(id: "a", title: "Low Tide", artist: "Ada Vale",
                             songs: [song("Ada Vale/Low Tide/01 One.m4a", track: 1), song("Ada Vale/Low Tide/Two.m4a", title: "Two", alone: false)])
        XCTAssertFalse(FullAlbums.misses(unmarked, hints: [:]), "an unnumbered song in an album's folder that Muskey didn't download alone")
        let mac = Album(id: "a", title: "Low Tide", artist: "Ada Vale", songs: (1 ... 4).map { song("Ada Vale - \($0).m4a", mac: "m") })
        XCTAssertFalse(FullAlbums.misses(mac, hints: [:]), "the Mac's files")
        var shelf = loose
        shelf.shelf = .singles
        XCTAssertFalse(FullAlbums.misses(shelf, hints: [:]), "never on Singles or Live")
    }

    func testFullAlbumHidesOnceHintsNumberTheLooseSongs() {
        let songs = [song("Ada Vale/Low Tide/1.m4a", track: 1), song("Ada Vale/Low Tide/2.m4a", track: 2), song("Ada Vale - Third.m4a", title: "Third")]
        let album = Album(id: "a", title: "Low Tide", artist: "Ada Vale", songs: songs)
        XCTAssertTrue(FullAlbums.misses(album, hints: [:]))
        XCTAssertFalse(FullAlbums.misses(album, hints: [AlbumNames.matchKey("Third", artist: "Ada Vale"): 3]))
    }

    func testAFoundAlbumMatchesBySongs() {
        let album = Album(id: "a", title: "Live & Ember Sessions", artist: "Lena Moor",
                          songs: ["Saffron Gold", "Catch A Ride", "Walking The Pier", "The Overpass: Reworked"]
                              .map { song("\($0).m4a", title: $0, artist: "Lena Moor") })
        func found(_ title: String, _ songs: [String]) -> MacWire.LinkDetails {
            MacWire.LinkDetails(kind: .list, site: "YouTube Music", title: title, artist: nil, count: songs.count,
                                entries: songs.enumerated().map { MacWire.LinkDetails.Entry(title: $1, artist: "lena moor", link: "https://x/\($0)") })
        }
        XCTAssertFalse(FullAlbums.matches(found("Album - The Ember Journey", ["Intro", "The Ride", "The Overpass", "Saffron"]), album: album),
                       "another album of the artist with similar titles")
        XCTAssertTrue(FullAlbums.matches(found("Album - Live & Ember Sessions", ["Intro", "Catch A Ride", "Saffron Gold"]), album: album))
        XCTAssertTrue(FullAlbums.matches(found("Album - Live & Ember Sessions", ["Catch A Ride"]), album: album), "one song and the title")
        XCTAssertFalse(FullAlbums.matches(found("Album - Other", ["Catch A Ride"]), album: album), "one song without the title")
    }

    #if !APPSTORE
    /// YouTube Music's album search with the app's own yt-dlp, over the network, for two well-known albums.
    func testLiveAlbumSearchFindsTheWholeAlbum() async throws {
        guard ProcessInfo.processInfo.environment["MUSKEY_LIVE_LINKS"] == "1" else { throw XCTSkip("set TEST_RUNNER_MUSKEY_LIVE_LINKS=1") }
        func album(_ title: String, _ artist: String, _ songs: [String]) -> Album {
            Album(id: "x", title: title, artist: artist, songs: songs.map { song("\($0).m4a", title: $0, artist: artist, album: title) })
        }
        let cases = [
            album("Random Access Memories", "Daft Punk", ["Get Lucky (feat. Pharrell Williams and Nile Rodgers)", "Instant Crush (feat. Julian Casablancas)",
                                                          "Contact", "Within"]),
            album("MTV Unplugged in New York", "Nirvana", ["About a Girl", "Come as You Are", "The Man Who Sold the World",
                                                           "Where Did You Sleep Last Night"]),
        ]
        for album in cases {
            let started = Date()
            let links = try await YTDLP.shared.albumLinks(searching: "\(album.artist) \(album.title)", limit: FullAlbums.candidates)
            print("album search: \(album.title): \(links.count) albums in \(String(format: "%.2f", Date().timeIntervalSince(started))) s")
            XCTAssertFalse(links.isEmpty, album.title)
            var matched: MacWire.LinkDetails?
            for link in links {
                let details = try await YTDLP.shared.details(of: link).details
                let fits = FullAlbums.matches(details, album: album)
                print("album search:   \(details.title) by \(details.artist ?? "?"), \(details.entries?.count ?? 0) songs, match \(fits)")
                if fits { matched = details; break }
            }
            XCTAssertNotNil(matched, album.title)
            if let matched {
                let hints = FullAlbums.hints(matched)
                let numbered = album.songs.filter { hints[AlbumNames.matchKey($0.title, artist: $0.artist)] != nil }.count
                print("album search:   \(numbered) of \(album.songs.count) songs get a track number")
            }
        }
    }

    func testAlbumSearchLinks() {
        let url = YTDLPParse.albumSearch("Daft Punk Random Access Memories")
        XCTAssertEqual(url?.host, "music.youtube.com")
        XCTAssertEqual(url?.fragment, "albums")
        let page = YTDLPPage(entries: [YTDLPPage(url: "https://music.youtube.com/browse/MPREb_K8qWMWVqXGi"),
                                       YTDLPPage(url: "https://www.youtube.com/watch?v=x"),
                                       YTDLPPage(url: "https://music.youtube.com/browse/MPREb_OgeEnoHTsCm")])
        XCTAssertEqual(YTDLPParse.albumLinks(page, limit: 3).map(\.absoluteString),
                       ["https://music.youtube.com/browse/MPREb_K8qWMWVqXGi", "https://music.youtube.com/browse/MPREb_OgeEnoHTsCm"])
    }
    #endif

    func testArtistPicturesComeOnlyForTheArtistAsked() throws {
        // Noiseblend's answers: the artist asked for, another artist of a similar name, and a channel with no genres.
        let answer = #"{"artists":[{"name":"Mira Vale","genres":["indie folk"],"followers":52000,"image":"https://pictures.example.com/mira"},"#
            + #"{"name":"Mira Valentine","genres":["pop"],"followers":900000,"image":"https://pictures.example.com/valentine"},"#
            + #"{"name":"Harbour Radio","genres":[],"followers":800,"image":"https://pictures.example.com/radio"}]}"#
        let parsed = try XCTUnwrap(ArtistGenres.parse(Data(answer.utf8), names: ["Mira Vale", "Mira Vael", "Harbour Radio"], at: Date()))
        XCTAssertEqual(parsed.entries["mira vale"]?.pictures, ["https://pictures.example.com/mira"])
        XCTAssertEqual(parsed.entries["mira vael"]?.pictures, [], "a picture of someone else is never shown")
        XCTAssertEqual(parsed.entries["harbour radio"]?.pictures, [], "a channel has no artist picture")
        XCTAssertEqual(parsed.entries["mira vale"]?.pictured, true)
        // An address that isn't https is left out.
        XCTAssertEqual(ArtistGenres.picture("http://pictures.example.com/mira", of: "Mira Vale", genres: ["folk"], followers: 1, asked: "Mira Vale"), [])
    }
}
