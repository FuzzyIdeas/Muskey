import AppKit
import Carbon.HIToolbox

/// The turn of the riffle's front cover over to its album's songs, checked without a window: the motion that the
/// iPhone shares, what a press or a swipe does from where it starts, and the keys and the moves that turn the cover
/// back, and the column of songs beside the grid of Albums. `--cabinet-selftest` runs these alone, and `--selftest` runs
/// them with the rest.
enum CabinetTurnSelfTest {
    @MainActor static func run(report: (Bool, String) -> Void) {
        // Every model of these checks reads the shelves and the hidden albums, from lists of their own, so that the
        // Mac's lists are never read or written by a check.
        let kept = AlbumMarks.defaults
        let suite = "com.lowtechguys.Muskey.cabinet-selftest"
        AlbumMarks.defaults = UserDefaults(suiteName: suite) ?? kept
        AlbumMarks.defaults.removePersistentDomain(forName: suite)
        defer {
            AlbumMarks.defaults.removePersistentDomain(forName: suite)
            AlbumMarks.defaults = kept
        }
        motion(report: report)
        gestures(report: report)
        model(report: report)
        upright(report: report)
        songsColumn(report: report)
        pickedSongs(report: report)
        gridReveal(report: report)
        saved(report: report)
        hidden(report: report)
        merge(report: report)
        topShelf(report: report)
        shuffled(report: report)
    }

    /// The shelves and the hidden albums that the Mac shares with its iPhones, iPads and Apple TVs: each album keeps
    /// its newest change, so a device that was away doesn't undo a change made since, and the lists kept before they
    /// were shared all come over.
    @MainActor private static func merge(report: (Bool, String) -> Void) {
        typealias Mark = ShelfMarks.Mark
        var mac = ShelfMarks()
        mac.setTop("a", true, at: 100)
        mac.setHidden("b", true, at: 100, title: "B", artist: "Kite")
        // An iPad that was away put "a" on the shelf earlier and took it off before the Mac's change, and showed "b"
        // again after it.
        var away = ShelfMarks()
        away.setTop("a", false, at: 50)
        away.setHidden("b", false, at: 150)
        away.setTop("c", true, at: 60)
        var merged = mac
        report(merged.merge(away), "merge: a device's lists change the Mac's")
        report(merged.top["a"] == Mark(on: true, at: 100) && merged.topTimes["c"] == 60,
               "merge: an older change from a device that was away doesn't undo a newer one, and its new album comes over")
        report(merged.hidden["b"]?.on == false && merged.hidden["b"]?.title == "B" && merged.hiddenOrder.isEmpty,
               "merge: a newer Unhide Album wins over an older Hide Album, and the album keeps its name")
        var back = away
        back.merge(mac)
        report(back == merged, "merge: both sides end with the same lists, whichever merges first")
        report(!merged.merge(away) && !merged.merge(mac), "merge: merging the same changes again changes nothing")
        var tie = ShelfMarks(top: ["d": Mark(on: false, at: 70)])
        tie.merge(ShelfMarks(top: ["d": Mark(on: true, at: 70)]))
        report(tie.top["d"]?.on == true, "merge: of two changes at the same moment, the album stays on the shelf")

        let old = ShelfMarks.migrated(top: ["e": 300, "f": 0], hidden: ["g": 400], hiddenInOrder: [("h", "H", nil), ("i", "I", nil)])
        report(old.topTimes == ["e": 300] && old.top["f"]?.on == false && old.hiddenOrder == ["g", "i", "h"],
               "merge: the lists kept before they were shared come over, the last hidden album first (\(old.hiddenOrder))")
        var shown = old
        shown.merge(ShelfMarks(hidden: ["h": Mark(on: false, at: 10)]))
        report(shown.hiddenOrder == ["g", "i"], "merge: an album hidden before the lists were shared shows again after any Unhide Album")

        var moved = merged
        moved.carry(from: "a", to: "a2", at: 500)
        report(moved.topTimes["a2"] == 100 && moved.top["a"] == Mark(on: false, at: 500),
               "merge: a tag edit moves the album's place on the shelf to its new id, and takes the old id off")

        // A version without the bottom shelf keeps and sends lists without it.
        let plain = try? JSONDecoder().decode(ShelfMarks.self, from: Data(#"{"top":{"a":{"on":true,"at":5}},"hidden":{"b":{"on":true,"at":6}}}"#.utf8))
        report(plain?.topTimes == ["a": 5] && plain?.hiddenTimes == ["b": 6] && plain?.bottom.isEmpty == true,
               "merge: lists without a bottom shelf are read")
        var low = ShelfMarks()
        low.setTop("a", true, at: 10)
        low.setBottom("a", true, at: 20)
        report(low.topTimes.isEmpty && low.bottomTimes == ["a": 20], "merge: the bottom shelf takes an album off the top shelf")
        var high = ShelfMarks()
        high.setBottom("a", true, at: 15)
        high.setTop("a", true, at: 30)
        report(high.bottomTimes.isEmpty && high.topTimes == ["a": 30], "merge: the top shelf takes an album off the bottom shelf")
        // An older version doesn't take the album off the bottom shelf when it puts it on the top one.
        low.merge(ShelfMarks(top: ["a": Mark(on: true, at: 40)]))
        report(low.topTimes == ["a": 40] && low.bottomTimes.isEmpty, "merge: an album that two devices put on both shelves stands on the newer one")
        if let sent = try? JSONEncoder().encode(low), let read = try? JSONDecoder().decode(ShelfMarks.self, from: sent) {
            report(read == low, "merge: the bottom shelf is kept")
        } else {
            report(false, "merge: the bottom shelf is kept")
        }
    }

    /// Add to top shelf puts an album before the first album of Albums, behind a soft stop, newest next to the albums,
    /// and out of the draws; Remove from top shelf brings it back among them. A change from another device shows too.
    @MainActor private static func topShelf(report: (Bool, String) -> Void) {
        let kept = AlbumMarks.defaults
        let suite = "com.lowtechguys.Muskey.shelf-selftest"
        AlbumMarks.defaults = UserDefaults(suiteName: suite) ?? kept
        AlbumMarks.defaults.removePersistentDomain(forName: suite)
        defer {
            AlbumMarks.defaults.removePersistentDomain(forName: suite)
            AlbumMarks.defaults = kept
        }
        // The hidden albums that the Mac kept before the lists were shared stay hidden.
        AlbumMarks.defaults.set([MacAlbum.id(artist: "Lune", album: "Album 2"): 1_000.0], forKey: "hiddenAlbums")
        let albums = made(by: "Kite", 4) + made(by: "Lune", 3)
        let model = AlbumCabinetModel()
        model.previewView(.albums)
        model.layout = .riffle
        model.preview(albums: albums, status: .ready)
        model.setOrder(.artist)
        report(model.hiddenAlbums.map(\.id) == [albums[6].id], "top shelf: the Mac's hidden albums of before stay hidden")

        model.flow.jump(to: 3)
        model.setShelved(albums[3], true)
        report(model.shown.first?.id == albums[3].id && model.shelfCount == 1 && model.flow.motion.softStart == 1,
               "top shelf: Add to top shelf puts the album before the first album, behind a soft stop")
        report(model.flow.motion.target == 0, "top shelf: the riffle goes to the album where it went (\(model.flow.motion.target))")
        model.flow.jump(to: 4)
        model.setShelved(albums[1], true)
        report(model.shown.prefix(2).map(\.id) == [albums[3].id, albums[1].id], "top shelf: the album put there last stands next to the albums")
        model.setOrder(.random)
        report(model.shown.prefix(2).map(\.id) == [albums[3].id, albums[1].id] && model.flow.front == 2,
               "top shelf: a draw leaves the shelf out and starts on the first album after it (\(model.flow.front))")
        model.setOrder(.artist)
        model.setShelved(albums[3], false)
        report(model.shown.first?.id == albums[1].id && model.shelfCount == 1 && model.shown.firstIndex { $0.id == albums[3].id } == 3,
               "top shelf: Remove from top shelf brings the album back among the albums")

        // The bottom shelf stands after the last album in the same way.
        model.flow.jump(to: 1)
        model.setLowered(albums[2], true)
        report(model.shown.last?.id == albums[2].id && model.flow.motion.softEnd == 1 && model.flow.motion.target == Double(model.shown.count - 1),
               "bottom shelf: Add to bottom shelf puts the album after the last album, behind a soft stop, and the riffle goes there")
        model.setLowered(albums[4], true)
        report(model.shown.suffix(2).map(\.id) == [albums[4].id, albums[2].id], "bottom shelf: the album put there last stands next to the albums")
        report(model.artists.flatMap(\.albums).contains { $0.id == albums[2].id } && model.albums.count == 6, "bottom shelf: its albums stay in Artists and in the count")
        model.setOrder(.random)
        report(model.shown.suffix(2).map(\.id) == [albums[4].id, albums[2].id], "bottom shelf: a draw leaves the shelf out")
        model.setOrder(.artist)
        model.setShelved(albums[4], true)
        report(model.shown.prefix(2).map(\.id) == [albums[1].id, albums[4].id] && model.flow.motion.softEnd == 1 && !model.isLowered(albums[4]),
               "bottom shelf: Add to top shelf takes the album from one shelf to the other")
        model.setHidden(albums[2], true)
        report(!model.shown.contains { $0.id == albums[2].id } && model.flow.motion.softEnd == 0, "bottom shelf: Hide Album takes the album off the shelf")
        model.setHidden(albums[2], false)
        report(model.shown.last?.id == albums[2].id, "bottom shelf: Unhide Album puts it back there")
        model.setLowered(albums[2], false)
        model.setShelved(albums[4], false)
        report(model.flow.motion.softEnd == 0 && model.shown.firstIndex { $0.id == albums[2].id } == 2,
               "bottom shelf: Remove from bottom shelf brings the album back among the albums")

        // An iPhone took the last album off the shelf and put another one there, and showed the hidden album again.
        _ = AlbumMarks.merge(ShelfMarks(top: [albums[1].id: .init(on: false, at: Date().timeIntervalSince1970 + 5),
                                              albums[5].id: .init(on: true, at: Date().timeIntervalSince1970 + 5)],
                                        hidden: [albums[6].id: .init(on: false, at: Date().timeIntervalSince1970 + 5)]))
        model.marksChanged()
        report(model.shown.first?.id == albums[5].id && model.shelfCount == 1 && model.hiddenAlbums.isEmpty,
               "top shelf: the changes of another device show in Albums and Hidden")
        let stored = AlbumMarks.defaults.data(forKey: "shelfMarks").flatMap { try? JSONDecoder().decode(ShelfMarks.self, from: $0) }
        report(stored?.topTimes.keys.sorted() == [albums[5].id] && stored?.hidden[albums[6].id]?.on == false,
               "top shelf: the Mac keeps the lists after a device changed them")
        model.closed()
    }

    /// Shuffle on the back of a turned cover: while Muskey Player plays the songs of an album in another order, the
    /// back lists them in that order and ↓ follows it, Shuffle in the heading takes its click through the view over the
    /// riffle, and Save order is offered only for an album of the tags. Save order numbers the songs 1…n, on one disc.
    @MainActor private static func shuffled(report: (Bool, String) -> Void) {
        let albums = made(by: "Kite", 3)
        let album = albums[1]
        let paths = album.songs.map { $0.url.standardizedFileURL.path }
        let order = [2, 0, 3, 1]
        report(AlbumCabinetModel.order(of: album.urls, playing: order.map { paths[$0] }) == order,
               "shuffle: the queue's files give the album's songs in the order they play")
        report(AlbumCabinetModel.order(of: album.urls, playing: order.map { paths[$0] } + ["https://example.com/song"]) == nil
            && AlbumCabinetModel.order(of: album.urls, playing: [paths[0], paths[0], paths[1], paths[2]]) == nil
            && AlbumCabinetModel.order(of: album.urls, playing: Array(paths.prefix(3))) == nil,
            "shuffle: a queue with another song, a song twice or a song missing gives no order of the album")

        let model = AlbumCabinetModel()
        model.previewView(.albums)
        model.layout = .riffle
        model.preview(albums: albums, status: .ready)
        model.setOrder(.artist)
        guard let front = model.shown.firstIndex(where: { $0.id == album.id }) else { return report(false, "shuffle: the album shows") }
        model.flow.jump(to: front)
        var shuffledTitle: String?, inOrderTitle: String?
        model.shuffle = { shuffledTitle = $0.title }
        model.playInOrder = { inOrderTitle = $0.title }

        model.playOrder = paths
        report(model.playOrder(of: album) == [0, 1, 2, 3] && model.shuffledOrder(of: album) == nil && model.orderSave(album) == nil,
               "shuffle: an album that plays in its own order lists its songs so, without Save order")
        model.playOrder = order.map { paths[$0] }
        report(model.shuffledOrder(of: album) == order && model.orderSave(album) == .offered,
               "shuffle: an album that plays shuffled lists its songs in that order, with Save order (\(model.shuffledOrder(of: album) ?? []))")
        var singles = album
        singles.shelf = .singles
        report(model.orderSave(singles) == nil, "shuffle: Singles offer no Save order, since their songs belong to different albums")

        model.toggleBack()
        let keys = [kVK_DownArrow, kVK_DownArrow, kVK_DownArrow].map { code -> Int? in
            _ = model.handleBackKey(code)
            return model.backSelection
        }
        report(keys == [2, 0, 3], "shuffle: ↓ ↓ ↓ on the back highlight the first three songs in the order that plays (\(keys))")

        let layout = CabinetLayout(width: AlbumsGlass.width)
        model.flow.backHeading = 50
        let button = CGRect(x: layout.side - 36, y: 16, width: 20, height: 20)
        model.flow.backButtons["shuffle"] = button
        let onButton = CGPoint(x: layout.front.minX + button.midX, y: layout.front.minY + button.midY)
        let onHeading = CGPoint(x: layout.front.minX + 30, y: layout.front.minY + 20)
        report(model.zone(at: onButton, in: layout) == .back && model.zone(at: onHeading, in: layout) == .backHeading,
               "shuffle: Shuffle takes its own clicks, and the rest of the heading still turns the cover back")
        model.flow.backButtons = [:]

        model.shuffleSongs(of: album)
        model.playSongsInOrder(of: album)
        report(shuffledTitle == album.title && inOrderTitle == album.title, "shuffle: Shuffle and Play in order act on the album on the back")
        model.playOrder = paths
        inOrderTitle = nil
        model.playSongsInOrder(of: album)
        report(inOrderTitle == nil, "shuffle: Play in order does nothing while the album plays in its own order")

        let edits = TagEdit.order(album.urls, oneDisc: true)
        report(edits.map(\.change.track) == [1, 2, 3, 4] && edits.allSatisfy { $0.change.trackCount == 4 && $0.change.disc == 1 && $0.change.discCount == 1 }
            && TagEdit.order(album.urls).allSatisfy { $0.change.disc == nil && $0.change.discCount == nil },
            "shuffle: Save order numbers the songs 1 to 4, all on disc 1 of 1 for an album of several discs")
        model.closed()
    }

    /// Hide Album moves an album from Albums and Artists to the Hidden tab, newest first, which shows as a tab only while
    /// an album is hidden. Unhiding the last one brings it to the front of Albums.
    @MainActor private static func hidden(report: (Bool, String) -> Void) {
        let kept = HiddenAlbums.defaults
        let suite = "com.lowtechguys.Muskey.hidden-selftest"
        HiddenAlbums.defaults = UserDefaults(suiteName: suite) ?? kept
        HiddenAlbums.defaults.removePersistentDomain(forName: suite)
        defer {
            HiddenAlbums.defaults.removePersistentDomain(forName: suite)
            HiddenAlbums.defaults = kept
        }
        let albums = made(by: "Kite", 4) + made(by: "Lune", 3)
        let model = AlbumCabinetModel()
        model.previewView(.albums)
        model.layout = .riffle
        model.preview(albums: albums, status: .ready)
        model.setOrder(.artist)
        model.flow.jump(to: 1)
        report(!model.tabs.contains(.hidden), "hidden: no Hidden tab while nothing is hidden")

        model.setHidden(albums[1], true)
        report(model.albums.count == 6 && model.hiddenAlbums.map(\.id) == [albums[1].id] && model.tabs.contains(.hidden),
               "hidden: Hide Album moves the album to Hidden and shows its tab (\(model.albums.count) albums, \(model.hiddenAlbums.count) hidden)")
        report(model.frontAlbum?.id == albums[2].id, "hidden: the next album comes to the front (\(model.frontAlbum?.title ?? "none"))")
        report(!model.artists.flatMap(\.albums).contains { $0.id == albums[1].id }, "hidden: Artists leaves the hidden album out")
        model.setHidden(albums[4], true)
        report(model.hiddenAlbums.map(\.id) == [albums[4].id, albums[1].id], "hidden: the album hidden last comes first")

        model.view = .hidden
        report(model.shown.map(\.id) == model.hiddenAlbums.map(\.id) && model.frontAlbum?.id == albums[4].id,
               "hidden: Hidden opens on the album hidden last (\(model.frontAlbum?.title ?? "none"))")
        report(LibraryView.recordings.next(1, in: model.tabs) == .hidden && LibraryView.hidden.next(1, in: model.tabs) == .presets
            && LibraryView.albums.next(-1, in: model.tabs) == .presets, "hidden: Tab goes from Recordings through Hidden to Presets, and Shift-Tab back")
        model.setHidden(albums[4], false)
        report(model.view == .hidden && model.shown.map(\.id) == [albums[1].id], "hidden: Unhide Album leaves Hidden open on the other hidden album")
        model.setHidden(albums[1], false)
        report(model.view == .albums && model.frontAlbum?.id == albums[1].id && !model.tabs.contains(.hidden),
               "hidden: unhiding the last album brings it to the front of Albums and takes the tab away (\(model.view.title), \(model.frontAlbum?.title ?? "none"))")

        model.setHidden(albums[5], true)
        model.flow.jump(to: 0)
        model.reveal(albums[5].urls[0])
        report(model.view == .hidden && model.frontAlbum?.id == albums[5].id,
               "hidden: Show in Library of a song of a hidden album opens Hidden on it (\(model.view.title), \(model.frontAlbum?.title ?? "none"))")
        model.closed()
    }

    /// Jump to, Show in Library and a song played elsewhere pick the album or the artist in the grids, and count a
    /// reveal each time, which scrolls the grid to it, also when it was picked already.
    @MainActor private static func gridReveal(report: (Bool, String) -> Void) {
        let albums = made(by: "Kite", 4) + made(by: "Lune", 3)
        let model = AlbumCabinetModel()
        model.previewView(.albums)
        model.layout = .grid
        model.preview(albums: albums, status: .ready)
        model.setOrder(.artist)
        model.flow.jump(to: 0)
        var count = model.revealed
        // Whether the step since the last call counted a reveal.
        func revealed() -> Bool {
            defer { count = model.revealed }
            return model.revealed > count
        }

        model.follow(albums[5].songs[1].url)
        var bumped = revealed()
        report(model.flow.front == 5 && bumped, "grid: a song played from Jump to picks its album and asks the grid to scroll to it (album \(model.flow.front + 1))")
        model.follow(albums[5].songs[0].url)
        bumped = revealed()
        report(model.flow.front == 5 && bumped, "grid: a song of the album picked already asks the grid to scroll to it again")
        model.reveal(albums[2].urls[0])
        bumped = revealed()
        report(model.flow.front == 2 && bumped, "grid: Show in Library picks the album and asks the grid to scroll to it (album \(model.flow.front + 1))")
        model.follow(URL(fileURLWithPath: "/music/Elsewhere/1.m4a"))
        bumped = revealed()
        report(model.flow.front == 2 && !bumped, "grid: a song of no album in the grid leaves it where it was")

        model.view = .artists
        model.followArtist("lune")
        bumped = revealed()
        report(model.artist == "lune" && bumped && model.shown.first?.artist == "Lune",
               "grid: Jump to an artist picks them in the grid of Artists and asks it to scroll to them (\(model.artist ?? "none"))")
        model.followArtist("lune")
        bumped = revealed()
        report(model.artist == "lune" && bumped, "grid: Jump to the artist picked already asks the grid to scroll to them again")
        model.revealArtist("kite")
        bumped = revealed()
        report(model.artist == "kite" && bumped, "grid: Show in Library of an artist picks them and asks the grid to scroll to them")
        let luneAlbum = albums[5]
        model.follow(luneAlbum.songs[0].url)
        bumped = revealed()
        report(model.artist == "lune" && bumped && model.shown.indices.contains(model.flow.front) && model.shown[model.flow.front].id == luneAlbum.id,
               "grid: a song of another artist played from Jump to picks that artist in Artists and their album (\(model.artist ?? "none"))")
        model.selectArtist("kite")
        model.view = .albums
        let front = model.flow.front
        model.followArtist("lune")
        bumped = revealed()
        report(model.view == .albums && model.flow.front == front && !bumped, "grid: Jump to an artist leaves Albums where it was")
    }

    /// The column beside the grid of Albums lists the songs of the album picked: ⌥↓ and ⌥↑ move the highlight, Return
    /// plays the album from it, Escape takes it away, and another album starts without one.
    @MainActor private static func songsColumn(report: (Bool, String) -> Void) {
        let albums = made(by: "Kite", 6)
        let model = AlbumCabinetModel()
        model.previewView(.albums)
        model.layout = .grid
        model.preview(albums: albums, status: .ready)
        model.setOrder(.artist)
        model.gridClick(3)
        var played: (String, Int)?
        model.playSong = { album, index in played = (album.title, index) }
        report(model.listsSongs && model.songsAlbum?.id == albums[3].id && !model.turns,
               "songs column: a click on album 4 in the grid lists its songs beside the grid (\(model.songsAlbum?.title ?? "none"))")
        report(!model.handleBackKey(kVK_Return) && !model.handleBackKey(kVK_Escape),
               "songs column: without a highlight, Return and Escape are left to the grid")
        model.stepSong(1)
        model.stepSong(1)
        model.stepSong(-1)
        model.stepSong(1)
        let highlighted = model.backSelection
        let returned = model.handleBackKey(kVK_Return)
        let from = played.map { "\($0.0), song \($0.1 + 1)" } ?? "nothing"
        report(highlighted == 1 && returned && played?.0 == "Album 3" && played?.1 == 1,
               "songs column: ⌥↓ ⌥↓ ⌥↑ ⌥↓ highlight song 2, and Return plays the album from it (\(from))")
        report(model.handleBackKey(kVK_Escape) && model.backSelection == nil, "songs column: Escape takes the highlight away")
        model.stepSong(-1)
        let last = model.backSelection
        model.gridStep(1)
        report(last == 3 && model.backSelection == nil && model.songsAlbum?.id == albums[4].id,
               "songs column: ⌥↑ starts from the last song, and → lists the next album with no song highlighted")
        model.layout = .riffle
        model.stepSong(1)
        report(!model.listsSongs && model.backSelection == nil, "songs column: the riffle has no column of songs")
    }

    /// ⌘-click, ⇧-click and ⇧ with the arrows pick songs without playing them, a plain ⌥↓ picks only the highlighted
    /// song, and the menu acts on the songs picked, or on the song right-clicked when it isn't one of them. Albums made
    /// from a YouTube playlist are the ones that Add to Playlist offers.
    @MainActor private static func pickedSongs(report: (Bool, String) -> Void) {
        var albums = made(by: "Kite", 3)
        let mix = albums[1]
        albums[1] = MacAlbum(id: MacAlbum.id(artist: "Kite", album: "Road Mix"), title: "Road Mix", artist: "Kite", songs: mix.songs, untagged: false,
                             added: mix.added, source: "https://www.youtube.com/playlist?list=PLmuskeyselftest01")
        let model = AlbumCabinetModel()
        model.previewView(.albums)
        model.layout = .grid
        model.preview(albums: albums, status: .ready)
        model.setOrder(.artist)
        guard let first = model.shown.firstIndex(where: { $0.id == albums[0].id }) else { return report(false, "picked songs: album 1 shows") }
        model.gridClick(first)
        var played = false
        model.playSong = { _, _ in played = true }
        model.pickSong(1, toggle: true, range: false)
        model.pickSong(3, toggle: true, range: false)
        report(model.pickedSongs == [1, 3] && !played, "picked songs: ⌘-click picks songs 2 and 4 without playing (\(model.pickedSongs.sorted()))")
        model.pickSong(0, toggle: false, range: true)
        report(model.pickedSongs == [0, 1, 2, 3], "picked songs: ⇧-click on song 1 picks songs 1 to 4 (\(model.pickedSongs.sorted()))")
        model.pickSong(2, toggle: true, range: false)
        report(model.songsFor(menuAt: 1) == [0, 1, 3] && model.songsFor(menuAt: 2) == [2],
               "picked songs: the menu acts on the songs picked, or on a song right-clicked outside them")
        model.stepSong(1)
        report(model.pickedSongs == [3], "picked songs: ⌥↓ without ⇧ picks only the highlighted song (\(model.pickedSongs.sorted()))")
        model.stepSong(-1, extend: true)
        model.stepSong(-1, extend: true)
        report(model.pickedSongs == [1, 2, 3], "picked songs: ⌥⇧↑ twice picks songs 2 to 4 (\(model.pickedSongs.sorted()))")
        report(model.handleBackKey(kVK_Escape) && model.pickedSongs.isEmpty, "picked songs: Escape takes every pick away")
        let targets = model.playlists(except: albums[0]).map(\.title)
        report(targets == ["Road Mix"] && model.playlists(except: albums[1]).isEmpty,
               "picked songs: Add to Playlist offers the album made from a playlist, but not on its own songs (\(targets))")
        var moved: (files: [URL], to: String?)?
        model.onMoveSongs = { files, _, _, to, _ in moved = (files, to?.title) }
        model.moveSongs([0, 2], of: albums[0], to: albums[1], action: .add)
        report(moved?.files == [albums[0].songs[0].url, albums[0].songs[2].url] && moved?.to == "Road Mix",
               "picked songs: Add to Playlist sends the files of the songs picked (\(moved?.files.count ?? 0))")
        report(SongListMenu(model: model, album: albums[1]).playlist && !SongListMenu(model: model, album: albums[0]).playlist,
               "picked songs: only the album made from a playlist offers Take Out of Playlist")
        model.layout = .riffle
    }

    /// Albums of `artist` with four songs each, by title.
    private static func made(by artist: String, _ count: Int) -> [MacAlbum] {
        (0 ..< count).map { i in
            let songs = (1 ... 4).map {
                MacAlbum.Song(url: URL(fileURLWithPath: "/music/\(artist)/\(i)/\($0).m4a"), title: "Song \($0)", track: $0, disc: 1, duration: 200)
            }
            return MacAlbum(id: MacAlbum.id(artist: artist, album: "Album \(i)"), title: "Album \(i)", artist: artist, songs: songs, untagged: false,
                            added: Date(timeIntervalSince1970: 1_700_000_000 + Double(i)))
        }
    }

    /// The upright riffle beside the grid of Artists, driven through the view that takes the pointer over it: a drag
    /// left or right across the front cover turns it over to its songs, one across the heading of its back turns it
    /// back, and a drag up or down riffles.
    @MainActor private static func upright(report: (Bool, String) -> Void) {
        let albums = made(by: "Kite", 6)
        let model = AlbumCabinetModel()
        model.previewView(.artists)
        model.layout = .grid
        model.preview(albums: albums, status: .ready)
        model.flow.jump(to: 2)
        var played: (String, Int)?
        model.playSong = { album, index in played = (album.title, index) }
        let layout = CabinetLayout(column: CGSize(width: AlbumsGlass.gridColumn, height: CabinetLayout.height))
        report(model.turns && layout.vertical && layout.across(dx: 20, dy: 4) && !layout.across(dx: 4, dy: 20),
               "upright riffle: its covers turn, and left and right go across it")
        let centre = CGPoint(x: layout.front.midX, y: layout.front.midY)
        report(model.zone(at: centre, in: layout) == .front && model.zone(at: CGPoint(x: centre.x, y: 4), in: layout) == .outside,
               "upright riffle: a press on the front cover can turn it, one on the stacks riffles")

        let view = CabinetInputView.detached(model: model, layout: layout)
        view.drag(from: centre, by: CGSize(width: layout.side * 0.6, height: 0))
        report(model.turned && model.flow.backReady && model.flippedAlbum?.title == "Album 2" && model.flow.front == 2,
               String(format: "upright riffle: a drag to the right over 60%% of the cover turns it over to its songs (%.0f°)", model.flow.turn))
        _ = model.handleBackKey(kVK_DownArrow)
        _ = model.handleBackKey(kVK_DownArrow)
        let returned = model.handleBackKey(kVK_Return)
        report(returned && played?.0 == "Album 2" && played?.1 == 1, "upright riffle: ↓ ↓ and Return on the back play the album from song 2")
        // No view lays the heading out here, so it gets the height of a heading of one line.
        model.flow.backHeading = 50
        view.drag(from: CGPoint(x: centre.x, y: layout.front.minY + 20), by: CGSize(width: -layout.side * 0.6, height: 0))
        report(!model.turned && model.flow.flippedID == nil, "upright riffle: a drag to the left across the heading of the back turns it back")
        view.drag(from: centre, by: CGSize(width: 0, height: 110))
        report(!model.turned && model.flow.front < 2, "upright riffle: a drag down the front cover riffles to earlier albums (album \(model.flow.front + 1))")
        model.toggleBack()
        let turnedByKey = model.turned
        model.step(1)
        report(turnedByKey && !model.turned, "upright riffle: T turns the cover over, and ⌥↓ turns it back while the riffle moves on")
    }

    /// Fingers that move `share` of the cover's side across it in `duration` seconds, in events at 120 Hz, and lift
    /// after resting for `rest` seconds, then the spring until it stands still.
    private static func turned(by share: Double, in duration: Double, rest: Double = 0, from angle: Double = 0) -> CoverFlipMotion {
        var m = CoverFlipMotion()
        m.set(angle)
        var t = 10.0
        m.begin(at: t)
        let steps = max(1, Int(duration * 120))
        for i in 1 ... steps {
            t += duration / Double(steps)
            m.drag(share * Double(i) / Double(steps), at: t)
        }
        t += rest
        m.release(at: t)
        for _ in 0 ..< 1200 where m.moving { m.step(1.0 / 120) }
        return m
    }

    private static func motion(report: (Bool, String) -> Void) {
        let slow = turned(by: 0.6, in: 1.2, rest: 0.2)
        report(slow.angle == 180 && slow.restsOnBack,
               String(format: "cover turn: a slow swipe over 60%% of the side lands on the back (%.0f°)", slow.angle))
        let short = turned(by: -0.3, in: 1, rest: 0.2)
        report(short.angle == 0 && short.restsOnFront,
               String(format: "cover turn: a slow swipe over 30%% springs back to the front (%.0f°)", short.angle))
        let flick = turned(by: -0.2, in: 0.06)
        report(flick.angle == -180, String(format: "cover turn: a flick over 20%% turns it over the way it went (%.0f°)", flick.angle))
        let back = [0.7, -0.7].map { turned(by: $0, in: 0.8, rest: 0.2, from: 180).angle }
        report(back == [0, 0], "cover turn: the back turns to the front either way (\(back))")
        var held = CoverFlipMotion()
        held.begin(at: 0)
        held.drag(3, at: 0.5)
        let up = held.angle
        held.drag(-3, at: 1)
        report(up == 180 && held.angle == -180, "cover turn: a swipe turns it at most half way round (\(up)°, \(held.angle)°)")
        var key = CoverFlipMotion()
        key.turn(toBack: true)
        for _ in 0 ..< 1200 where key.moving { key.step(1.0 / 120) }
        let over = key.restsOnBack
        key.turn(toBack: false)
        for _ in 0 ..< 1200 where key.moving { key.step(1.0 / 120) }
        report(over && key.restsOnFront, "cover turn: T turns it over and back")
    }

    private static func gestures(report: (Bool, String) -> Void) {
        let table: [(SleeveFlowZone, Bool, CabinetGesture)] = [
            (.front, true, .turn), (.front, false, .riffle), (.backHeading, true, .turn), (.backHeading, false, .none),
            (.back, true, .none), (.back, false, .none), (.outside, true, .riffle), (.outside, false, .riffle),
        ]
        let wrong = table.filter { $0.0.gesture(across: $0.1) != $0.2 }
        report(wrong.isEmpty, "cover turn: across the front or the heading turns, along the front riffles, the stacks always riffle"
            + (wrong.isEmpty ? "" : " (wrong: \(wrong.map { "\($0.0) \($0.1 ? "across" : "along")" }))"))
        report(SleeveFlowZone.front.catchesFlow && SleeveFlowZone.outside.catchesFlow && !SleeveFlowZone.backHeading.catchesFlow
            && !SleeveFlowZone.back.catchesFlow, "cover turn: fingers on a turned cover don't catch the flow")
    }

    /// Save in the tag sheet of an album that downloaded shows the album in the view that is open.
    @MainActor private static func saved(report: (Bool, String) -> Void) {
        func album(_ artist: String, _ i: Int) -> MacAlbum {
            let songs = (1 ... 3).map {
                MacAlbum.Song(url: URL(fileURLWithPath: "/music/\(artist)/\(i)/\($0).m4a"), title: "\(artist) song \(i).\($0)", track: $0, disc: 1, duration: 200)
            }
            return MacAlbum(id: MacAlbum.id(artist: artist, album: "Album \(i)"), title: "Album \(i)", artist: artist, songs: songs, untagged: false,
                            added: Date(timeIntervalSince1970: 1_700_000_000 + Double(i)))
        }
        let albums = [album("Ada Vale", 0), album("Ada Vale", 1), album("Fen Ashby", 2), album("Fen Ashby", 3)]
        let model = AlbumCabinetModel()
        model.previewView(.albums)
        model.layout = .riffle
        model.preview(albums: albums, status: .ready)
        model.setOrder(.artist)
        model.flow.jump(to: 0)
        model.showSaved(albums[2].songs[0].url, album: "Album 2", artist: "Fen Ashby", titles: [])
        report(model.view == .albums && model.frontAlbum?.title == "Album 2", "save: Albums brings the saved album to the front (\(model.frontAlbum?.title ?? "none"))")
        model.layout = .grid
        model.showSaved(albums[1].songs[1].url, album: "Album 1", artist: "Ada Vale", titles: [])
        report(model.frontAlbum?.title == "Album 1", "save: the grid picks the saved album (\(model.frontAlbum?.title ?? "none"))")
        model.layout = .riffle
        model.previewView(.artists)
        model.showSaved(albums[3].songs[0].url, album: "Album 3", artist: "Fen Ashby", titles: [])
        report(model.view == .artists && model.artist == "fen ashby" && model.frontAlbum?.title == "Album 3",
               "save: Artists picks the album's artist and brings the album to the front (\(model.artist ?? "none"), \(model.frontAlbum?.title ?? "none"))")
        model.previewView(.recents)
        model.showSaved(nil, album: "album 1", artist: "ADA VALE", titles: [])
        report(model.view == .albums && model.frontAlbum?.title == "Album 1",
               "save: Recents switches to Albums, which finds an album that the library had by its name (\(model.frontAlbum?.title ?? "none"))")
        model.showSaved(nil, album: "Album 1 (Deluxe)", artist: "Ada Vale", titles: ["Fen Ashby song 3.2", "Another song"])
        report(model.frontAlbum?.title == "Album 3", "save: an album that the library has under another name is found by its songs (\(model.frontAlbum?.title ?? "none"))")
        model.showSaved(nil, album: "Album 9", artist: "Ada Vale", titles: ["Ada Vale song 0.1", "Northern Line", "Saltwater"])
        report(model.frontAlbum?.title == "Album 3", "save: one song in common isn't enough to show another album (\(model.frontAlbum?.title ?? "none"))")
        model.closed()
    }

    @MainActor private static func model(report: (Bool, String) -> Void) {
        let albums = (0 ..< 6).map { i in
            let songs = (1 ... 4).map {
                MacAlbum.Song(url: URL(fileURLWithPath: "/music/A/\(i)/\($0).m4a"), title: "Song \($0)", track: $0, disc: 1, duration: 200)
            }
            return MacAlbum(id: MacAlbum.id(artist: "A", album: "Album \(i)"), title: "Album \(i)", artist: "A", songs: songs, untagged: false,
                            added: Date(timeIntervalSince1970: 1_700_000_000 + Double(i)))
        }
        let model = AlbumCabinetModel()
        model.previewView(.albums)
        model.layout = .riffle
        model.preview(albums: albums, status: .ready)
        // The order saved for the app could be Smart or Random, which a preview isn't kept for.
        model.setOrder(.artist)
        model.flow.jump(to: 2)
        var played: (String, Int)?
        model.playSong = { album, index in played = (album.title, index) }

        // Without a window there are no frames, so every turn lands at once.
        let turnedOver = model.toggleBack()
        report(turnedOver && model.turned && model.flow.backReady && model.flippedAlbum?.title == "Album 2",
               "cover turn: T turns the front cover over to its songs (turned \(model.turned), ready \(model.flow.backReady))")
        let keys = [kVK_DownArrow, kVK_DownArrow, kVK_UpArrow].map { code -> Int? in
            _ = model.handleBackKey(code)
            return model.backSelection
        }
        report(keys == [0, 1, 0], "cover turn: ↓ ↓ ↑ on the back highlight songs 1, 2 and 1 (\(keys))")
        let returned = model.handleBackKey(kVK_Return)
        let from = played.map { "\($0.0), song \($0.1 + 1)" } ?? "nothing"
        report(returned && played?.0 == "Album 2" && played?.1 == 0, "cover turn: Return plays the album from the highlighted song (\(from))")
        let escaped = model.handleBackKey(kVK_Escape)
        report(escaped && !model.turned && model.flow.flippedID == nil, "cover turn: Escape turns it back to its cover")
        report(!model.handleBackKey(kVK_Escape) && !model.handleBackKey(kVK_DownArrow),
               "cover turn: on the cover, Escape and ↓ are left to the library")

        model.toggleBack()
        model.step(1)
        report(!model.turned && model.flow.front == 3,
               "cover turn: → turns the cover back and moves on to the next album (album \(model.flow.front + 1))")
        model.toggleBack()
        model.bringToFront(5)
        report(!model.turned && model.flow.front == 5,
               "cover turn: a click on another sleeve turns the cover back and brings that sleeve to the front")
        model.toggleBack()
        model.toggleBack()
        report(!model.turned, "cover turn: T on the back turns it back")

        // Jump to plays a song of another album: the turned cover turns back and that album comes to the front.
        model.flow.jump(to: 2)
        model.toggleBack()
        model.follow(albums[4].songs[1].url)
        report(!model.turned && model.flow.front == 4, "jump to: a song of album 5 brings it to the front (album \(model.flow.front + 1))")
        model.toggleBack()
        model.follow(albums[4].songs[2].url)
        report(model.turned && model.flow.front == 4, "jump to: a song of the turned album leaves its songs showing")
        model.toggleBack()
        model.follow(URL(fileURLWithPath: "/music/B/elsewhere.m4a"))
        report(model.flow.front == 4 && model.view == .albums, "jump to: a song that the view doesn't show leaves the library where it was")

        model.flow.jump(to: 5)
        model.flow.holdFlip(id: albums[5].id, at: 0.4)
        report(model.turned && !model.flow.backReady && abs(model.flow.turn - 72) < 1e-9,
               String(format: "cover turn: --cover-flipped 0.4 holds it at %.0f°, with its list still closed", model.flow.turn))
        model.view = .artists
        report(!model.turned, "cover turn: another view shows the cover again")
        model.view = .albums
        model.layout = .grid
        report(!model.toggleBack() && !model.turns, "cover turn: the grid of Albums has no cover to turn")
        model.follow(albums[1].songs[0].url)
        report(model.flow.front == 1, "jump to: the grid picks the album of the song (album \(model.flow.front + 1))")
        model.layout = .riffle
        model.toggleBack()
        model.closed()
        report(!model.turned, "cover turn: closing the library shows the cover again")
    }
}
