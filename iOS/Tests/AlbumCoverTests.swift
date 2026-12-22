import UIKit
import XCTest
@testable import Muskey

/// The cover that an album shows among the different covers of its songs: telling the covers apart, the mark in the
/// picked song's file, and the draft of the tag editor.
@MainActor final class AlbumCoverTests: XCTestCase {
    private func picture(_ name: String, side: CGFloat = 600, quality: CGFloat = 0.9) -> Data {
        MockCovers.cover(for: name, side: side).jpegData(compressionQuality: quality)!
    }

    private func song(_ n: Int, marked: Bool? = nil, onShelf: Bool? = nil, picture: String? = nil, album: String = "Road Mix") -> Song {
        Song(id: "s\(n)", source: .local(path: "\(n).m4a"), title: "Song \(n)", artist: "Kite", album: album, trackNumber: n, discNumber: 1,
             duration: 100, size: 0, albumCover: marked, shelfCover: onShelf, albumPicture: picture)
    }

    func testTheSamePictureSavedAgainIsOneCover() async {
        let covers = ["a": picture("Day"), "b": picture("Night"), "c": picture("Day", side: 320, quality: 0.6), "d": Data(), "e": picture("Day")]
        let groups = await CoverPrint.groups(["a", "b", "c", "d", "e"].map { ($0, $0) }) { covers[$0] }
        XCTAssertEqual(groups.map(\.ids), [["a", "c", "e"], ["b"]], "a smaller copy of a picture is the same cover, and a song without one is left out")
        let joined = await CoverPrint.merged([CoverPrint.Group(ids: ["b"], data: covers["b"]!), CoverPrint.Group(ids: ["c"], data: covers["c"]!),
                                              CoverPrint.Group(ids: ["a", "e"], data: covers["a"]!)], order: ["a", "b", "c", "d", "e"])
        XCTAssertEqual(joined.map(\.ids), [["a", "c", "e"], ["b"]], "covers of the iPhone and of the Mac are joined in the album's order")
    }

    func testEveryMockCoverIsToldApart() async {
        let names = ["Low Tide", "Field Notes", "Slow Rivers", "Paper Moons", "Night Drive", "Day", "Night"]
        let groups = await CoverPrint.groups(names.map { ($0, picture($0)) }) { $0 }
        XCTAssertEqual(groups.map(\.ids), names.map { [$0] })
    }

    func testTheAlbumShowsTheMarkedSong() {
        var album = Album(id: "x", title: "Road Mix", artist: "Kite", songs: [song(1), song(2, marked: true), song(3)])
        XCTAssertEqual(album.coverSong?.id, "s2")
        album.shelf = .singles
        XCTAssertEqual(album.coverSong?.id, "s1", "Singles hold songs that were picked for other albums")
        album.songs[2].shelfCover = true
        XCTAssertEqual(album.coverSong?.id, "s3")
        XCTAssertNotEqual(album.coverSong?.coverID, album.songs[2].coverID, "the shelf's cover is kept apart from the song's")
    }

    func testSongsOfMixedAlbumsShowTheirOwnCover() {
        func made(_ id: String, album: String, artist: String = "Kite", owner: String? = nil, link: String? = nil, marked: Bool? = nil) -> Song {
            Song(id: id, source: .local(path: "\(id).m4a"), title: id, artist: artist, album: album, trackNumber: 1, discNumber: 1,
                 duration: 100, size: 0, albumSourceLink: link, albumCover: marked, albumArtist: owner)
        }
        let playlist = "https://www.youtube.com/playlist?list=PLabcdefghijklmnop"
        let songs = [made("a1", album: "Low Tide"), made("a2", album: "Low Tide"),
                     made("p1", album: "Drives", link: playlist), made("p2", album: "Drives", link: playlist),
                     made("m1", album: "Picked", marked: true), made("m2", album: "Picked"),
                     made("v1", album: "Gathered", artist: "Wren", owner: "Various Artists"), made("v2", album: "Gathered", artist: "Lark", owner: "Various Artists"),
                     made("s1", album: "Alone")]
        let own = AlbumGrouping.ownCovers(songs, shelves: ["s1": .singles])
        XCTAssertEqual(own, ["p1", "p2", "m1", "m2", "v1", "v2"], "an album of one artist shares one cover, and a lone song's album is its cover")

        let library = Library(transient: true)
        library.localSongs = songs
        XCTAssertEqual(library.song(id: "a1")?.coverID, library.song(id: "a2")?.coverID)
        XCTAssertNotEqual(library.song(id: "p1")?.coverID, library.song(id: "p2")?.coverID)
        let album = library.song(id: "p1").flatMap(library.album(of:))
        XCTAssertEqual(album?.songs.count, 2)
        XCTAssertEqual(album?.coverSong?.coverID, album?.id, "the sleeve keeps the album's cover")
        XCTAssertNotEqual(album?.songs[0].coverID, album?.songs[1].coverID, "the songs of the album play with their own")
        XCTAssertEqual(library.localSongs.map(\.withAlbumCover), songs, "nothing else of the songs changes")

        library.localSongs = songs.map { song in
            var song = song
            song.albumSourceLink = nil
            return song
        }
        XCTAssertEqual(library.song(id: "p1")?.coverID, library.song(id: "p2")?.coverID, "an album that is no playlist anymore shares its cover again")
    }

    func testTheRowOfTheArtistsAlbumsLeavesPlaylistsOut() {
        func made(_ id: String, album: String, artist: String = "Kite", link: String? = nil) -> Song {
            Song(id: id, source: .local(path: "\(id).m4a"), title: id, artist: artist, album: album, trackNumber: 1, discNumber: 1,
                 duration: 100, size: 0, albumSourceLink: link)
        }
        let playlist = "https://www.youtube.com/playlist?list=PLabcdefghijklmnop"
        let library = Library(transient: true)
        library.localSongs = [made("a1", album: "Low Tide"), made("a2", album: "Low Tide"), made("b1", album: "High Tide"), made("b2", album: "High Tide"),
                              made("p1", album: "Drives", link: playlist), made("p2", album: "Drives", link: playlist),
                              made("w1", album: "Alone", artist: "Wren"), made("w2", album: "Alone", artist: "Wren")]
        func others(_ title: String) -> [String] {
            library.artists.flatMap(\.albums).first { $0.title == title }.map { SongsArtistAlbums.others(of: $0, in: library).map(\.title) } ?? ["no album"]
        }
        XCTAssertEqual(others("Low Tide"), ["High Tide"])
        XCTAssertEqual(others("Drives"), [], "a playlist has no row")
        XCTAssertEqual(others("Alone"), [], "the artist has no other album")
    }

    func testAnotherPictureOfAShelfIsReported() {
        let defaults = UserDefaults(suiteName: "album-cover-tests")!
        defaults.removePersistentDomain(forName: "album-cover-tests")
        func shelf(_ picture: String?) -> Album {
            Album(id: "x", title: "Singles", artist: "Kite", songs: [song(1), song(2, onShelf: true, picture: picture)], shelf: .singles)
        }
        let id = Album.shelfCoverID("x")
        XCTAssertEqual(CoverPicks.changed(in: [shelf(nil)], defaults: defaults), [id])
        XCTAssertEqual(CoverPicks.changed(in: [shelf("a")], defaults: defaults), [id])
        XCTAssertEqual(CoverPicks.changed(in: [shelf("a")], defaults: defaults), [])
        XCTAssertEqual(CoverPicks.changed(in: [shelf("b")], defaults: defaults), [id])
    }

    func testAPictureForAShelfLeavesTheCoversOfItsSongs() {
        func row(_ id: String, marked: Bool = false, picture: String? = nil) -> TagRow {
            var tags = TagEdit.Tags()
            tags.format = "m4a"
            tags.editable = true
            tags.shelfCover = marked ? true : nil
            tags.albumPicture = picture
            return TagRow(id: id, tags: tags).onAShelf()
        }
        var draft = TagDraft(rows: [row("a"), row("b")])
        draft.setPicture(Data([1]))
        XCTAssertEqual(draft.edits.map(\.id), ["a"])
        XCTAssertEqual(draft.edits.first?.change, TagEdit.Change(shelfCover: true, albumPicture: Data([1])))
        draft.setPicture(Data())
        XCTAssertTrue(draft.edits.isEmpty, "removing a picture that wasn't saved leaves nothing to save")

        var saved = TagDraft(rows: [row("a"), row("b", marked: true, picture: "0a")])
        XCTAssertTrue(saved.rows[1].hasPicture)
        saved.pickCover(of: "b")
        XCTAssertEqual(saved.edits.map(\.change), [TagEdit.Change(albumPicture: Data())], "the song's own cover takes the place of the picture")
        saved.undo()
        saved.pickCover(of: "a")
        XCTAssertEqual(saved.edits.map(\.change), [TagEdit.Change(shelfCover: true), TagEdit.Change(shelfCover: false, albumPicture: Data())])
    }

    func testAChangedPickIsReportedOnce() {
        let defaults = UserDefaults(suiteName: "album-cover-tests")!
        defaults.removePersistentDomain(forName: "album-cover-tests")
        let plain = Album(id: "x", title: "Road Mix", artist: "Kite", songs: [song(1), song(2)])
        let picked = Album(id: "x", title: "Road Mix", artist: "Kite", songs: [song(1), song(2, marked: true)])
        XCTAssertEqual(CoverPicks.changed(in: [plain], defaults: defaults), [])
        XCTAssertEqual(CoverPicks.changed(in: [picked], defaults: defaults), ["x"])
        XCTAssertEqual(CoverPicks.changed(in: [picked], defaults: defaults), [])
        XCTAssertEqual(CoverPicks.changed(in: [plain], defaults: defaults), ["x"], "a mark that was undone")
    }

    func testPickingACoverMarksOneSong() {
        func tags(_ marked: Bool) -> TagEdit.Tags {
            var tags = TagEdit.Tags()
            tags.format = "m4a"
            tags.editable = true
            tags.albumCover = marked ? true : nil
            return tags
        }
        var draft = TagDraft(rows: [TagRow(id: "a", tags: tags(true)), TagRow(id: "b", tags: tags(false)), TagRow(id: "c", tags: tags(false))])
        draft.setCover(Data([1]))
        draft.pickCover(of: "c")
        XCTAssertEqual(draft.edits.map(\.id), ["a", "c"])
        XCTAssertEqual(draft.edits.map(\.change), [TagEdit.Change(albumCover: false), TagEdit.Change(albumCover: true)],
                       "the picked cover takes the place of a new image that wasn't saved")
        draft.undo()
        XCTAssertEqual(draft.edits.count, 3)
    }

    func testAnOlderAnswerWithoutTheMarkIsRead() throws {
        let json = #"{"id":"1","path":"Music/a.m4a","title":"A","track":1,"disc":1,"duration":3,"size":1,"modified":0,"cover":true,"stems":false}"#
        let wire = try JSONDecoder().decode(MacWire.LibrarySong.self, from: Data(json.utf8))
        XCTAssertNil(wire.song(macID: "m").albumCover)
    }
}
