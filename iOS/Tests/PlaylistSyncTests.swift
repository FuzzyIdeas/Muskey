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
}
