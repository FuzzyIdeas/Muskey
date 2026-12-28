@testable import Muskey
import XCTest

/// Hide, the Synced folder's single row in Folders, and the words of the Delete and Remove dialogs.
@MainActor
final class HiddenTests: XCTestCase {
    private func song(_ path: String, artist: String = "Ada Vale", album: String = "Low Tide", mac: String? = nil, size: Int64 = 1000,
                      hash: String? = nil) -> Song {
        let title = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let source: SongSource = mac.map { .mac(macID: $0, songID: path) } ?? .local(path: path)
        let id = mac.map { "mac:\($0):\(path)" } ?? "local:\(path)"
        return Song(id: id, source: source, title: title, artist: artist, album: album, trackNumber: 0, discNumber: 1, duration: 200,
                    size: size, contentHash: hash)
    }

    // MARK: What hides what

    func testSongHidesItsCopyByHash() {
        let local = song("Low Tide/Paper Lanterns.m4a", hash: "aa")
        let copy = song("Music/Low Tide/Paper Lanterns.m4a", mac: "m", hash: "aa")
        let other = song("Low Tide/Northbound.m4a", hash: "bb")
        let hidden = HiddenSet([.song(local)])
        XCTAssertTrue(hidden.hides(local))
        XCTAssertTrue(hidden.hides(copy))
        XCTAssertFalse(hidden.hides(other))
    }

    func testAlbumAndArtistIgnoreCase() {
        let a = song("x/1.m4a", artist: "Ada Vale", album: "Low Tide")
        let b = song("x/2.m4a", artist: "ada vale", album: "Other")
        let c = song("x/3.m4a", artist: "Mira Os", album: "Low Tide")
        let album = Album(id: a.albumID, title: "Low Tide", artist: "Ada Vale", songs: [a])
        XCTAssertTrue(HiddenSet([.album(album)]).hides(a))
        XCTAssertFalse(HiddenSet([.album(album)]).hides(c), "another artist's album of the same name")
        let artist = HiddenSet([.artist("Ada Vale")])
        XCTAssertTrue(artist.hides(a))
        XCTAssertTrue(artist.hides(b))
        XCTAssertFalse(artist.hides(c))
    }

    func testFoldersHideEverythingInside() {
        let root = song("Song.m4a")
        let inside = song("Ada Vale/Low Tide/1.m4a")
        let deeper = song("Ada Vale/Low Tide/Bonus/2.m4a")
        let neighbour = song("Ada Vale/Low Tides/3.m4a")
        let onMac = song("Music/Ada Vale/Low Tide/1.m4a", mac: "m")
        let lowTide = HiddenSet([.folder("local:Ada Vale/Low Tide/", name: "Ada Vale › Low Tide", mac: "iPhone")])
        XCTAssertTrue(lowTide.hides(inside))
        XCTAssertTrue(lowTide.hides(deeper))
        XCTAssertFalse(lowTide.hides(neighbour), "a folder whose name starts the same")
        XCTAssertFalse(lowTide.hides(root))
        XCTAssertFalse(lowTide.hides(onMac))
        let iPhone = HiddenSet([.folder(HiddenSet.place(of: .iPhone), name: "iPhone", mac: nil)])
        XCTAssertTrue(iPhone.hides(root))
        XCTAssertTrue(iPhone.hides(deeper))
        XCTAssertFalse(iPhone.hides(onMac))
        XCTAssertTrue(iPhone.hides(folder: .iPhone))
        let music = HiddenSet([.folder(HiddenSet.place(of: .mac(macID: "m", root: "Music")), name: "Music", mac: "Studio Mac")])
        XCTAssertTrue(music.hides(onMac))
        XCTAssertFalse(music.hides(song("Music 2/Ada Vale/1.m4a", mac: "m")), "Music 2 isn't inside Music")
        XCTAssertFalse(music.hides(inside))
    }

    // MARK: The library

    func testLibraryLeavesHiddenSongsOut() {
        let library = Library()
        let kept = song("Ada Vale/Low Tide/1.m4a")
        let gone = song("Mira Os/Quiet Engines/1.m4a", artist: "Mira Os", album: "Quiet Engines")
        let macSong = song("Music/The Wending/Field Notes/1 Copper Sky.m4a", artist: "The Wending", album: "Field Notes", mac: "m")
        library.localSongs = [kept, gone]
        library.macSongs = [macSong]
        library.recentIDs = [gone.id, kept.id]
        library.queueIDs = [gone.id]
        library.hidden = HiddenSet([.artist("Mira Os"), .folder("mac:m:Music/", name: "Music", mac: "Studio Mac")])
        XCTAssertEqual(library.artists.map(\.name), ["Ada Vale"])
        XCTAssertEqual(library.recents.map(\.id), [kept.id])
        XCTAssertEqual(library.visibleLocalSongs.map(\.id), [kept.id])
        XCTAssertEqual(library.search("quiet").count, 0)
        XCTAssertTrue(library.jump("quiet").isEmpty, "Jump to leaves out a hidden artist's albums and songs")
        XCTAssertTrue(library.jump("mira").isEmpty, "Jump to leaves out a hidden artist")
        XCTAssertEqual(library.songs(in: .iPhone).map(\.id), [kept.id])
        XCTAssertTrue(library.macFolders(macID: "m").isEmpty, "a folder whose songs are all hidden has no row")
        XCTAssertEqual(library.queue.map(\.id), [gone.id], "the Queue still finds a hidden song by its id")
        library.hidden = HiddenSet()
        XCTAssertEqual(library.artists.count, 3)
        XCTAssertEqual(library.jump("mira os").first?.id, "artist:Mira Os", "the artist comes before their album and songs")
        XCTAssertEqual(library.recents.count, 2)
    }

    /// Hiding the iPhone's copy of a synced song hides the Mac's copy too, since the albums show only one of them.
    func testHidingTheIPhoneCopyHidesTheMacCopy() {
        let library = Library()
        let local = song("Ada Vale/Low Tide/1 Paper Lanterns.m4a", size: 6400)
        let copy = song("Music 2/Ada Vale/Low Tide/1 Paper Lanterns.m4a", mac: "m", size: 6400)
        library.localSongs = [local]
        library.macSongs = [copy]
        XCTAssertEqual(library.artists.flatMap { $0.albums.flatMap(\.songs) }.map(\.id), [local.id])
        library.hidden = HiddenSet([.song(local)])
        XCTAssertTrue(library.artists.isEmpty)
    }

    func testSyncedFolderHasNoRow() {
        let library = Library()
        library.macSongs = [song("Music/a.m4a", mac: "m"), song("Music 2/b.m4a", mac: "m"), song("Music 2/c.m4a", mac: "m")]
        XCTAssertEqual(library.macFolders(macID: "m").map(\.root), ["Music", "Music 2"])
        XCTAssertEqual(library.macFolders(macID: "m", synced: "Music 2").map(\.root), ["Music"])
    }

    /// A Mac too old to name its Synced folder: of Music and Music 2, the one whose songs have copies on the iPhone.
    func testSyncedFolderOfAnOlderMac() {
        let locals = (1 ... 5).map { song("Ada Vale/\($0).m4a", size: Int64(1000 + $0)) }
        let copies = locals.map { song("Music 2/\($0.source.path!)", mac: "m", size: $0.size) }
        let others = (1 ... 3).map { song("Music/Other/\($0).m4a", mac: "m", size: Int64(5000 + $0)) }
        XCTAssertEqual(Library.syncedRoot(named: "Music", macSongs: others + copies, localSongs: locals), "Music 2")
        XCTAssertNil(Library.syncedRoot(named: "Music", macSongs: others, localSongs: locals), "no folder has the copies")
        XCTAssertNil(Library.syncedRoot(named: "Songs", macSongs: others + copies, localSongs: locals), "no folder has that name")
    }

    func testSyncedCopiesArePathsInTheSyncedFolder() {
        let library = Library()
        let local = song("Ada Vale/1.m4a")
        let copy = song("Music 2/Ada Vale/1.m4a", mac: "m")
        let sameName = song("Music/Ada Vale/1.m4a", mac: "m")
        library.macSongs = [copy, sameName]
        XCTAssertEqual(library.syncedCopies(of: [local], macID: "m", synced: "Music 2").map(\.id), [copy.id])
    }

    func testMacNamesItsSyncedFolder() {
        let model = MockServices.model(scenario: "idle")
        let mac = model.mac as! MockMac
        XCTAssertNil(model.syncedRoot(macID: "mock"), "the Mac said it has none")
        mac.synced = "Music 2"
        XCTAssertEqual(model.syncedRoot(macID: "mock"), "Music 2")
    }

    func testListingOfAnOlderMacDecodes() throws {
        let old = #"{"mac":"Studio","id":"x","folders":["Music"],"songs":[],"pending":0,"full":false}"#
        XCTAssertNil(try JSONDecoder().decode(MacWire.Library.self, from: Data(old.utf8)).synced)
        let new = #"{"mac":"Studio","id":"x","folders":["Music","Music 2"],"songs":[],"pending":0,"full":false,"synced":"Music 2"}"#
        XCTAssertEqual(try JSONDecoder().decode(MacWire.Library.self, from: Data(new.utf8)).synced, "Music 2")
    }

    // MARK: Settings

    func testHiddenItemsAreKeptInSettings() {
        let defaults = UserDefaults(suiteName: "hidden-tests")!
        defaults.removePersistentDomain(forName: "hidden-tests")
        let settings = AppSettings(defaults: defaults)
        settings.hidden = [.artist("Mira Os"), .folder("mac:m:Music/", name: "Music", mac: "Studio Mac")]
        XCTAssertEqual(AppSettings(defaults: defaults).hidden, settings.hidden)
    }

    func testHideAndUnhide() {
        let model = MockServices.model(scenario: "idle")
        let album = model.library.album(id: MockServices.songs[7].albumID)!
        model.hide(.album(album))
        model.hide(.album(album))
        XCTAssertEqual(model.settings.hidden.count, 1, "hiding twice keeps one item")
        // The album leaves the songs face, and a song of it that plays still finds it.
        XCTAssertFalse(model.library.artists.flatMap(\.albums).contains { $0.id == album.id })
        XCTAssertEqual(model.library.hiddenAlbums.map(\.id), [album.id])
        XCTAssertEqual(model.library.album(id: album.id)?.songs.map(\.id), album.songs.map(\.id))
        XCTAssertTrue(model.library.isHidden(album))
        let state = SongsState(model: model)
        XCTAssertFalse(state.orderedAlbums().contains { $0.id == album.id }, "a hidden album stands on no shelf")
        XCTAssertFalse(SongsAlbumGrid.groups(state: state, model: model).contains { $0.albums.contains { $0.id == album.id } })
        XCTAssertTrue(model.libraryPlaces(of: album.songs[0]).isEmpty, "Open in library has nowhere to go")
        model.unhide(.album(album))
        XCTAssertTrue(model.library.artists.flatMap(\.albums).contains { $0.id == album.id })
        XCTAssertTrue(model.library.hiddenAlbums.isEmpty)
        XCTAssertTrue(model.settings.hidden.isEmpty)
    }

    /// The bottom shelf stands after the other albums, the album put there last first, and its songs stay in the library.
    func testBottomShelfStandsLast() {
        let model = MockServices.model(scenario: "idle")
        let state = SongsState(model: model), library = model.library
        let marks = library.shelfMarks
        defer { library.shelfMarks = marks }
        let albums = library.artists.flatMap(\.albums)
        XCTAssertGreaterThan(albums.count, 2)
        library.setLowered(albums[0], true)
        library.shelfMarks.setBottom(albums[2].id, true, at: Date().timeIntervalSince1970 + 1)
        XCTAssertEqual(state.orderedAlbums().suffix(2).map(\.id), [albums[2].id, albums[0].id])
        let last = SongsAlbumGrid.groups(state: state, model: model).last
        XCTAssertEqual(last?.title, "Bottom shelf")
        XCTAssertEqual(last?.albums.map(\.id), [albums[2].id, albums[0].id])
        XCTAssertFalse(library.isHidden(albums[0]))
        XCTAssertTrue(library.visibleSongs.contains { $0.id == albums[0].songs[0].id })
        XCTAssertFalse(library.jump(albums[0].title).isEmpty, "search still finds the album")

        // An album stands on one shelf, and on none while it is hidden.
        library.setShelved(albums[0], true)
        XCTAssertNil(library.lowered(albums[0]))
        library.setLowered(albums[0], true)
        XCTAssertNil(library.shelved(albums[0]))
        model.hide(.album(albums[0]))
        XCTAssertFalse(state.orderedAlbums().contains { $0.id == albums[0].id })
        model.unhide(.album(albums[0]))
        XCTAssertEqual(state.orderedAlbums().suffix(2).map(\.id).sorted(), [albums[0].id, albums[2].id].sorted(), "it goes back to its shelf")
        library.setLowered(albums[0], false)
        XCTAssertEqual(state.orderedAlbums().last?.id, albums[2].id)
    }

    func testHiddenAlbumsAreNewestFirst() {
        let model = MockServices.model(scenario: "idle")
        let albums = model.library.artists.flatMap(\.albums)
        XCTAssertGreaterThan(albums.count, 2)
        model.hide(.album(albums[0]))
        model.hide(.album(albums[2]))
        XCTAssertEqual(model.library.hiddenAlbums.map(\.id), [albums[2].id, albums[0].id])
    }

    /// An album that is hidden through its artist too isn't listed as a hidden album, as the artist's other albums aren't.
    func testAlbumOfAHiddenArtistIsNoHiddenAlbum() {
        let model = MockServices.model(scenario: "idle")
        let album = model.library.artists.flatMap(\.albums).first { !$0.untagged }!
        model.hide(.album(album))
        model.hide(.artist(album.artist))
        XCTAssertTrue(model.library.hiddenAlbums.isEmpty)
        XCTAssertNil(model.library.album(id: album.id))
        model.unhide(.artist(album.artist))
        XCTAssertEqual(model.library.hiddenAlbums.map(\.id), [album.id])
    }

    // MARK: Dialogs

    func testDeleteDialogWords() {
        XCTAssertEqual(SongsState.deleteButton(count: 1), "Delete Song")
        XCTAssertEqual(SongsState.deleteButton(count: 12), "Delete 12 Songs")
        XCTAssertEqual(SongsState.deleteButton(count: 12000), "Delete 12\u{202F}000 Songs")
        XCTAssertEqual(SongsState.deleteMessage(count: 4, iPhone: true, mac: nil), "4 songs on iPhone.")
        XCTAssertEqual(SongsState.deleteMessage(count: 1, iPhone: false, mac: "Studio Mac"), "1 song on Studio Mac. Studio Mac moves it to the Trash.")
        XCTAssertEqual(SongsState.deleteMessage(count: 12, iPhone: true, mac: "Studio Mac"),
                       "12 songs on iPhone and Studio Mac. Studio Mac moves its copies to the Trash.")
        XCTAssertEqual(SongsState.deleteMessage(count: 3, iPhone: true, macs: ["Laptop", "Studio Mac"]),
                       "3 songs on iPhone, Laptop and Studio Mac. The Macs move their copies to the Trash.")
        XCTAssertEqual(SongsState.deleteMessage(count: 3, iPhone: true, macs: ["Studio Mac"]),
                       "3 songs on iPhone and Studio Mac. Studio Mac moves its copies to the Trash.")
        XCTAssertEqual(SongsState.unshareMessage(count: 19, mac: "Studio Mac"), "Studio Mac stops sharing this folder. Its 19 songs stay on Studio Mac.")
        XCTAssertEqual(SongsState.unshareMessage(count: 1, mac: "Studio Mac"), "Studio Mac stops sharing this folder. Its 1 song stays on Studio Mac.")
    }

    /// A song of the kept copies' tests, `id` also naming its file.
    private func file(_ id: String, _ title: String, album: String, length: Double = 200, link: String? = nil, hash: String? = nil) -> Song {
        var song = MockServices.songs[0]
        song.id = id
        song.source = .local(path: "Ada Vale/\(album)/\(id).m4a")
        song.title = title
        song.album = album
        song.duration = length
        song.sourceLink = link
        song.contentHash = hash
        return song
    }

    private func kept(_ songs: [Song], _ others: [Song]) -> String? {
        KeptCopies(of: songs, among: others) { copy, _ in .album(copy.album) }.message
    }

    func testDeleteSaysWhichAlbumsKeepACopy() {
        let live = (1 ... 5).map { file("l\($0)", "Song \($0)", album: "Live", length: 200 + Double($0) * 10, link: "https://a.example/\($0)") }
        func copy(_ i: Int, _ album: String) -> Song {
            file("\(album)\(i)", "Song \(i) (at the Harbour Hall)", album: album, length: 200.4 + Double(i) * 10, link: "https://a.example/\(i)")
        }
        XCTAssertNil(kept(live, []))
        XCTAssertEqual(kept([live[0]], [copy(1, "Mix")]), "Another copy stays in “Mix”.")
        XCTAssertEqual(kept(Array(live.prefix(2)), [copy(1, "Mix"), copy(2, "Mix")]), "Copies of both stay in “Mix”.")
        XCTAssertEqual(kept(live, (1 ... 5).map { copy($0, "Mix") }), "Copies of all 5 stay in “Mix”.")
        XCTAssertEqual(kept(live, (1 ... 4).map { copy($0, "Mix") }), "Copies of 4 songs stay in “Mix”. “Song 5” has no other copy.")
        XCTAssertEqual(kept(live, (1 ... 3).map { copy($0, "Mix") }), "Copies of 3 songs stay in “Mix”. “Song 4” and “Song 5” have no other copy.")
        XCTAssertEqual(kept(live, [copy(2, "Mix")]), "A copy of 1 song stays in “Mix”. The other 4 songs have no other copy.")
        // An album that holds nothing that the first one lacks isn't named.
        XCTAssertEqual(kept(live, (1 ... 5).map { copy($0, "Mix") } + [copy(1, "Best")]), "Copies of all 5 stay in “Mix”.")
        XCTAssertEqual(kept(live, (1 ... 4).map { copy($0, "Mix") } + [copy(5, "Best")]), "Copies of all 5 stay in “Mix” and “Best”.")
        XCTAssertEqual(kept(live, [copy(1, "Mix"), copy(2, "Mix"), copy(3, "Best"), copy(4, "Best"), copy(5, "Road")]),
                       "Copies of all 5 stay in “Best” and 2 other albums.")
    }

    /// A longer upload of the same live song is named as another version, since the other album lists that song too.
    func testDeleteNamesOtherVersions() {
        let live = [file("l1", "Up (live)", album: "Live", length: 274), file("l2", "Butterfly (live)", album: "Live", length: 325, link: "https://a.example/2"),
                    file("l3", "Coyotes (live)", album: "Live", length: 258), file("l4", "Unfold", album: "Live", length: 508)]
        let up = file("m1", "Up (Live)", album: "Mix", length: 274.3)
        let butterfly = file("m2", "Butterfly (Live in the city)", album: "Mix", length: 369, link: "https://a.example/2")
        let coyotes = file("m3", "Coyotes (Live)", album: "Mix", length: 250)
        XCTAssertEqual(kept(Array(live.prefix(3)), [up, butterfly, coyotes]),
                       "A copy of 1 song stays in “Mix”. “Mix” has other versions of “Butterfly (live)” and “Coyotes (live)”.")
        XCTAssertEqual(kept(live, [up, butterfly]),
                       "A copy of 1 song stays in “Mix”. “Mix” has another version of “Butterfly (live)”. “Coyotes (live)” and “Unfold” have no other copy.")
        XCTAssertNil(kept([live[1]], [butterfly]), "only another version stays")
    }

    /// The dialog promises a copy only for the same recording.
    func testAnotherVersionIsNoCopy() {
        let song = file("a", "Butterfly (live)", album: "Live", length: 325, link: "https://a.example/1", hash: "x")
        func same(_ other: Song) -> Bool { KeptCopies.sameRecording(song, other) }
        XCTAssertTrue(same(file("b", "Other name", album: "Mix", length: 325, hash: "x")))
        XCTAssertFalse(same(file("b", "Butterfly (Live in the city)", album: "Mix", length: 369, link: "https://a.example/2")))
        XCTAssertFalse(same(file("b", "Butterfly (live)", album: "Mix", length: 325, link: "https://a.example/2")), "a download of another page")
        XCTAssertFalse(same(file("b", "Part two", album: "Mix", length: 180, link: "https://a.example/1")), "another part of the same video")
        XCTAssertTrue(same(file("b", "Butterfly", album: "Mix", length: 325.6)), "a file without a page")
        XCTAssertFalse(same(file("b", "Butterfly", album: "Mix", length: 330)))
        XCTAssertFalse(same(file("b", "Dragonfly", album: "Mix", length: 325)))
        // A download that kept the title of its video, and no page.
        let video = file("v", "Take Away Show 03 Collapsible Plans", album: "Live", length: 376.21)
        XCTAssertTrue(KeptCopies.sameRecording(video, file("b", "Collapsible Plans", album: "Mix", length: 376.2, link: "https://a.example/3")))
        XCTAssertFalse(KeptCopies.sameRecording(video, file("b", "Collapsible Plans", album: "Mix", length: 376.6)))
        XCTAssertFalse(KeptCopies.sameRecording(video, file("b", "The Boy's Gone (Live Show)", album: "Mix", length: 376.21)))
        XCTAssertFalse(KeptCopies.sameRecording(file("a", "Glad Rags (Remastered 1998)", album: "Hours", length: 160.41),
                                                file("b", "Blue Mood (Remastered 1998)", album: "Mix", length: 160.41)), "only the version is the same")
    }

    /// The Mac's copies of the iPhone songs go to its Trash with them, so they don't count as copies that stay, and they
    /// do while no Mac syncs.
    func testKeptCopiesLeaveOutWhatTheMacDeletes() {
        let model = MockServices.model(scenario: "idle")
        let state = SongsState(model: model)
        MockServices.syncedFolder(model)
        let songs = Array(model.library.localSongs.prefix(2))
        XCTAssertNil(state.keptCopies(of: songs).message)
        model.settings.syncedFolder = nil
        XCTAssertEqual(state.keptCopies(of: songs).message, "Copies of both stay on Studio Mac.")
    }

    /// iPhone songs go through the Mac only while it syncs its Synced folder with the iPhone, and through the Mac that
    /// syncs when another Mac is browsed.
    func testDeletePlaces() {
        let model = MockServices.model(scenario: "idle")
        let state = SongsState(model: model)
        let local = MockServices.songs[0], onMac = MockServices.songs[4]
        model.settings.syncedFolder = nil
        XCTAssertTrue(state.places(of: [local]).iPhone)
        XCTAssertEqual(state.places(of: [local]).macs, [])
        XCTAssertFalse(state.places(of: [onMac]).iPhone)
        XCTAssertEqual(state.places(of: [onMac]).macs, ["Studio Mac"])
        model.settings.syncedFolder = "Music"
        XCTAssertEqual(state.places(of: [local]).macs, ["Studio Mac"])
        XCTAssertEqual(state.places(of: [local, onMac]).macs, ["Studio Mac"])
        model.mac?.current = model.mac?.macs.last
        XCTAssertEqual(state.places(of: [local]).macs, ["Studio Mac"])
        XCTAssertEqual(state.places(of: [onMac, local]).macs, ["Laptop", "Studio Mac"])
        model.mac?.setSyncMac(nil)
        XCTAssertEqual(state.places(of: [local]).macs, [])
    }
}
