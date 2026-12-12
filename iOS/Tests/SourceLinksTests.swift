@testable import Muskey
import XCTest

/// The links that songs were downloaded from, as the Mac's listing and the iPhone's index carry them.
final class SourceLinksTests: XCTestCase {
    func testMacListingCarriesLinks() throws {
        let json = #"""
        {"id":"s1","path":"Music/Mira Vale/Harbour Lights/02 Lantern Song.m4a","title":"Lantern Song","artist":"Mira Vale",
         "album":"Harbour Lights","track":2,"disc":1,"duration":214,"size":4100000,"modified":1,"cover":true,"stems":false,
         "source":"https://music.youtube.com/watch?v=abc123&si=xyz","albumSource":"https://music.youtube.com/playlist?list=OLAK5uy_example"}
        """#
        let song = try JSONDecoder().decode(MacWire.LibrarySong.self, from: Data(json.utf8)).song(macID: "mac")
        XCTAssertEqual(song.sourceLink, "https://music.youtube.com/watch?v=abc123")
        XCTAssertEqual(song.albumSourceLink, "https://music.youtube.com/playlist?list=OLAK5uy_example")
    }

    func testMacListingDropsUnsafeLinks() throws {
        let json = #"""
        {"id":"s1","path":"Music/a.m4a","title":"Lantern Song","track":0,"disc":0,"duration":0,"size":1,"modified":1,"cover":false,
         "stems":false,"source":"javascript:alert(1)"}
        """#
        let song = try JSONDecoder().decode(MacWire.LibrarySong.self, from: Data(json.utf8)).song(macID: "mac")
        XCTAssertNil(song.sourceLink)
        XCTAssertNil(song.albumSourceLink)
    }

    /// A song of an index written before the links were read still decodes, with no links.
    func testOldIndexSongDecodes() throws {
        let json = #"""
        {"size":4100000,"modified":1,"song":{"id":"local:a.m4a","source":{"local":{"path":"a.m4a"}},"title":"Lantern Song",
         "artist":"Mira Vale","album":"Harbour Lights","trackNumber":2,"discNumber":1,"duration":214,"size":4100000}}
        """#
        let file = try JSONDecoder().decode(Library.ScannedFile.self, from: Data(json.utf8))
        XCTAssertEqual(file.song.title, "Lantern Song")
        XCTAssertNil(file.song.sourceLink)
        XCTAssertNil(file.song.albumSourceLink)
    }

    func testAlbumSourceIsTheOneMostSongsShare() {
        func song(_ album: String?) -> Song {
            Song(id: UUID().uuidString, source: .local(path: "a.m4a"), title: "Lantern Song", artist: "Mira Vale", album: "Harbour Lights",
                 trackNumber: 1, discNumber: 1, duration: 200, size: 1, albumSourceLink: album)
        }
        let shared = Album(id: "a", title: "Harbour Lights", artist: "Mira Vale",
                           songs: [song("https://a.example/1"), song("https://a.example/1"), song(nil), song("https://b.example/2")])
        XCTAssertEqual(shared.sourceLink, "https://a.example/1")
        let split = Album(id: "b", title: "Harbour Lights", artist: "Mira Vale", songs: [song("https://a.example/1"), song("https://b.example/2")])
        XCTAssertNil(split.sourceLink)
    }
}
