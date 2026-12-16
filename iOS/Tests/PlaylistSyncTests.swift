@testable import Muskey
import XCTest

/// Synced playlist albums: the playlist's feed, and which of its songs an album doesn't have yet.
final class PlaylistSyncTests: XCTestCase {
    private func feed(_ videos: [(id: String, title: String, author: String)]) -> Data {
        let entries = videos.map { video in
            """
             <entry>
              <id>yt:video:\(video.id)</id>
              <yt:videoId>\(video.id)</yt:videoId>
              <title>\(video.title)</title>
              <author><name>\(video.author)</name><uri>https://www.youtube.com/channel/UCexample</uri></author>
              <media:group><media:title>\(video.title)</media:title></media:group>
             </entry>
            """
        }.joined(separator: "\n")
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/" xmlns="http://www.w3.org/2005/Atom">
         <yt:playlistId>PLexample0000000000</yt:playlistId>
         <title>Road Trip</title>
         <author><name>Ada Vale</name></author>
        \(entries)
        </feed>
        """.utf8)
    }

    func testTheFeedListsItsVideosInOrder() throws {
        let data = feed([("aaaaaaaaaa1", "Harbour Song", "Mira Vale"), ("bbbbbbbbbb2", "Low Tide &amp; Rain", "June Harlow")])
        let entries = try XCTUnwrap(PlaylistFeed.parse(data))
        XCTAssertEqual(entries.map(\.id), ["aaaaaaaaaa1", "bbbbbbbbbb2"])
        XCTAssertEqual(entries.map(\.title), ["Harbour Song", "Low Tide & Rain"], "the feed's title, not the playlist's")
        XCTAssertEqual(entries.map(\.author), ["Mira Vale", "June Harlow"], "each video's author, not the feed's")
        XCTAssertNil(PlaylistFeed.parse(Data("<html><body>Not found</body></html>".utf8)))
    }

    func testOnlySongsThatTheAlbumLacksAreNew() throws {
        let entries = try XCTUnwrap(PlaylistFeed.parse(feed([("aaaaaaaaaa1", "One", "A"), ("bbbbbbbbbb2", "Two", "B"),
                                                             ("aaaaaaaaaa1", "One", "A"), ("ccccccccc_3", "Three", "C")])))
        XCTAssertEqual(PlaylistFeed.newVideos(entries, known: ["aaaaaaaaaa1"]).map(\.id), ["bbbbbbbbbb2", "ccccccccc_3"],
                       "a video that the playlist has twice is downloaded once")
    }

    func testOnlyPlaylistsThatChangeCanBeSynced() {
        XCTAssertEqual(PlaylistFeed.playlistID(of: "https://music.youtube.com/playlist?list=PLexample0000000000"), "PLexample0000000000")
        XCTAssertEqual(PlaylistFeed.playlistID(of: "youtube.com/playlist?list=PLexample0000000000&si=abc"), "PLexample0000000000")
        XCTAssertNil(PlaylistFeed.playlistID(of: "https://music.youtube.com/playlist?list=OLAK5uy_example00000000000"), "an album doesn't change")
        XCTAssertNil(PlaylistFeed.playlistID(of: "https://www.youtube.com/watch?v=aaaaaaaaaa1&list=PLexample0000000000"), "a song of a playlist")
        XCTAssertNil(PlaylistFeed.playlistID(of: "https://www.youtube.com/playlist?list=RDexample00000"), "a Mix has no end")
        XCTAssertEqual(PlaylistFeed.url("PLexample0000000000")?.absoluteString,
                       "https://www.youtube.com/feeds/videos.xml?playlist_id=PLexample0000000000")
    }

    func testTheVideoOfASongLinkIsKnown() {
        XCTAssertEqual(PlaylistFeed.videoID(of: "https://www.youtube.com/watch?v=aaaaaaaaaa1&list=PLexample0000000000"), "aaaaaaaaaa1")
        XCTAssertEqual(PlaylistFeed.videoID(of: "https://music.youtube.com/watch?v=bbbbbbbbbb2"), "bbbbbbbbbb2")
        XCTAssertEqual(PlaylistFeed.videoID(of: "https://youtu.be/ccccccccc_3?si=abc"), "ccccccccc_3")
        XCTAssertEqual(PlaylistFeed.videoID(of: "https://www.youtube.com/shorts/ddddddddd-4"), "ddddddddd-4")
        XCTAssertNil(PlaylistFeed.videoID(of: "https://www.youtube.com/playlist?list=PLexample0000000000"), "a playlist isn't a song")
        XCTAssertNil(PlaylistFeed.videoID(of: "https://example.com/watch?v=aaaaaaaaaa1"), "only YouTube links name a video")
        XCTAssertNil(PlaylistFeed.videoID(of: nil))
    }

    func testNewSongsAreNumberedAfterTheAlbumsLastSong() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "playlist-tracks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(AlbumNames.lastTrack(in: folder), 0, "an empty album")
        for name in ["01 One.m4a", "02 Two.mp3", "07 Seven.m4a", "cover.jpg", ".hidden 09 Nine.m4a"] {
            try Data().write(to: folder.appending(path: name))
        }
        XCTAssertEqual(AlbumNames.lastTrack(in: folder), 7, "the highest number, with gaps left by deleted songs")
        try Data().write(to: folder.appending(path: "2-12 Twelve.m4a"))
        XCTAssertEqual(AlbumNames.lastTrack(in: folder), 12, "a number after a disc")
        let loose = folder.appending(path: "loose")
        try FileManager.default.createDirectory(at: loose, withIntermediateDirectories: true)
        for name in ["Song A.m4a", "Song B.m4a"] { try Data().write(to: loose.appending(path: name)) }
        XCTAssertEqual(AlbumNames.lastTrack(in: loose), 2, "songs without numbers count as the album's tracks")
    }
}
