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

    /// Fifteen songs and an unavailable video before them: a song added at the end has the 17th place, which the feed
    /// of 15 videos never shows, and only the full listing finds it.
    func testAPlaylistOfAnyLengthIsListedInFullNowAndThen() {
        let now = Date()
        XCTAssertTrue(PlaylistFeed.listingDue(listed: nil, now: now))
        XCTAssertFalse(PlaylistFeed.listingDue(listed: now.timeIntervalSince1970 - PlaylistFeed.listEvery + 60, now: now))
        XCTAssertTrue(PlaylistFeed.listingDue(listed: now.timeIntervalSince1970 - PlaylistFeed.listEvery, now: now))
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

    // MARK: The iPhone's list and the Mac's

    private func playlist(_ name: String, videos: [String] = [], checked: Double? = nil, by: String? = nil, error: String? = nil) -> PlaylistSync {
        var playlist = PlaylistSync(link: "https://www.youtube.com/playlist?list=PL\(name)000000000000", album: name, artist: "Various Artists",
                                    folder: "Various Artists/\(name)")
        playlist.videos = videos
        playlist.checked = checked
        playlist.by = by
        playlist.error = error
        return playlist
    }

    /// Five albums: turned on without a Mac, turned off on the Mac, turned off without a Mac, synced on both, and
    /// turned on on the Mac.
    private func sides() -> (store: PlaylistSyncStore, mac: PlaylistSyncList) {
        let onPhone = playlist("RoadTrip", videos: ["aaaaaaaaaa1"])
        let offOnMac = playlist("Commute")
        let offOnPhone = playlist("Workout")
        let both = playlist("Sunday", videos: ["bbbbbbbbbb2"])
        let onMac = playlist("Dinner")
        var store = PlaylistSyncStore()
        store.playlists = [onPhone, offOnMac, both]
        store.turnedOn = [onPhone.link]
        store.turnedOff = [offOnPhone.link]
        store.unsent = [both.link: ["bbbbbbbbbb2", "cccccccccc3"], onPhone.link: ["aaaaaaaaaa1"]]
        var macBoth = both
        macBoth.videos = ["cccccccccc3", "dddddddddd4"]
        return (store, PlaylistSyncList(playlists: [offOnPhone, macBoth, onMac]))
    }

    func testTheMacsListKeepsWhatOnlyTheIPhoneKnows() {
        let (store, mac) = sides()
        let merged = store.merged(with: mac)
        XCTAssertEqual(merged.playlists.map(\.album), ["Sunday", "Dinner", "RoadTrip"],
                       "Commute was turned off on the Mac, Workout on the iPhone, and RoadTrip waits for the Mac")
        XCTAssertEqual(merged.playlist(mac.playlists[1].link)?.videos, ["cccccccccc3", "dddddddddd4", "bbbbbbbbbb2"], "both sides' videos")
        XCTAssertEqual(merged.turnedOn, store.turnedOn, "the Mac doesn't list RoadTrip yet")
        XCTAssertEqual(merged.turnedOff, store.turnedOff, "the Mac still lists Workout")
        XCTAssertEqual(merged.unsent[mac.playlists[1].link], ["bbbbbbbbbb2"], "the Mac has the other video already")
        XCTAssertEqual(merged.unsent[store.turnedOn[0]], ["aaaaaaaaaa1"])
    }

    func testTheMacIsToldWhatChangedWhileItWasAway() {
        let (store, mac) = sides()
        let requests = store.merged(with: mac).requests(for: mac)
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[0], PlaylistSyncRequest(link: store.turnedOff[0], on: false))
        XCTAssertEqual(requests[1], PlaylistSyncRequest(link: store.turnedOn[0], folder: "Various Artists/RoadTrip", album: "RoadTrip",
                                                        artist: "Various Artists", on: true, videos: ["aaaaaaaaaa1"]))
        XCTAssertEqual(requests[2], PlaylistSyncRequest(link: mac.playlists[1].link, videos: ["bbbbbbbbbb2"]))
    }

    func testChangesWaitOnlyUntilTheMacListsThem() {
        let (store, mac) = sides()
        let onPhone = store.playlists[0]
        var answer = mac
        answer.playlists.removeAll { $0.link == store.turnedOff[0] }
        answer.playlists[0].videos += ["bbbbbbbbbb2"]
        answer.playlists.append(onPhone)
        let merged = store.merged(with: mac).merged(with: answer)
        XCTAssertEqual(merged.turnedOn, [])
        XCTAssertEqual(merged.turnedOff, [])
        XCTAssertEqual(merged.unsent, [:])
        XCTAssertEqual(merged.requests(for: answer), [])
        XCTAssertEqual(Set(merged.playlists.map(\.album)), ["Sunday", "Dinner", "RoadTrip"])
    }

    func testTheNewestCheckWins() {
        let local = playlist("Sunday", checked: 2000, by: PlaylistSyncStore.iPhone, error: "Playlist not found")
        var store = PlaylistSyncStore()
        store.playlists = [local]
        let older = playlist("Sunday", checked: 1000, by: "Studio Mac")
        let merged = store.merged(with: PlaylistSyncList(playlists: [older]))
        XCTAssertEqual(merged.playlists.first?.error, "Playlist not found", "the iPhone checked after the Mac")
        XCTAssertEqual(merged.playlists.first?.checked, 2000)
        let newer = playlist("Sunday", checked: 3000, by: "Studio Mac")
        XCTAssertNil(store.merged(with: PlaylistSyncList(playlists: [newer])).playlists.first?.error, "the Mac checked after the iPhone")
    }

    func testAFailureStaysAwayAfterItsDismissUntilAnotherOne() {
        var store = PlaylistSyncStore()
        store.playlists = [playlist("Sunday", error: "Playlist not found")]
        let link = store.playlists[0].link
        XCTAssertEqual(store.failure(link), "Playlist not found")
        store.dismissed[link] = "Playlist not found"
        XCTAssertNil(store.failure(link))
        store.playlists[0].error = "YouTube answered 500"
        XCTAssertEqual(store.failure(link), "YouTube answered 500")
    }

    func testTurningSyncOffForgetsWhatWaitedForTheMac() {
        var store = PlaylistSyncStore()
        let album = playlist("RoadTrip")
        store.turnOn(album)
        store.added(["aaaaaaaaaa1"], to: album.link)
        XCTAssertEqual(store.unsent[album.link], ["aaaaaaaaaa1"])
        XCTAssertEqual(store.playlist(album.link)?.videos, ["aaaaaaaaaa1"])
        store.turnOff(album.link)
        XCTAssertNil(store.playlist(album.link))
        XCTAssertEqual(store.turnedOn, [])
        XCTAssertEqual(store.turnedOff, [album.link])
        XCTAssertNil(store.unsent[album.link])
        XCTAssertEqual(store.requests(for: PlaylistSyncList(playlists: [album])), [PlaylistSyncRequest(link: album.link, on: false)])
    }

    func testAnAlbumIsFoundByItsPlaylistOrItsFolder() {
        var store = PlaylistSyncStore()
        store.playlists = [playlist("RoadTrip")]
        XCTAssertNotNil(store.playlist(link: "https://music.youtube.com/playlist?list=PLRoadTrip000000000000&si=shared", folder: nil),
                        "the same playlist on YouTube Music, shared")
        XCTAssertNotNil(store.playlist(link: nil, folder: "Various Artists/RoadTrip"))
        XCTAssertNil(store.playlist(link: "https://www.youtube.com/playlist?list=PLOther0000000000000", folder: "Various Artists/Other"))
    }

    // MARK: Add Album in sync mode

    private func entry(_ title: String, _ link: String) -> MacWire.LinkDetails.Entry {
        MacWire.LinkDetails.Entry(title: title, artist: "June Harlow", duration: 200, cover: nil, link: link)
    }

    func testASyncAddsOnlyTheSongsThatTheAlbumLacks() {
        let sync = PlaylistAlbumSync(album: "Road Trip", artist: "Various Artists", folder: "Various Artists/Road Trip",
                                     known: ["aaaaaaaaaa1", "bbbbbbbbbb2"], firstTrack: 8)
        let entries = [
            entry("Open Road", "https://www.youtube.com/watch?v=aaaaaaaaaa1"),
            entry("Rest Stop", "https://www.youtube.com/watch?v=cccccccccc3"),
            entry("Mile Marker", "https://youtu.be/bbbbbbbbbb2"),
            entry("No Video", "https://www.youtube.com/channel/UCexample"),
            entry("Rest Stop", "https://music.youtube.com/watch?v=cccccccccc3&list=PLexample0000000000"),
            entry("County Line", "https://www.youtube.com/watch?v=dddddddddd4"),
        ]
        let new = sync.entries(of: entries)
        XCTAssertEqual(new.map(\.title), ["Rest Stop", "County Line"], "known videos, a page without a video and a repeat are left out")
        XCTAssertEqual(new.indices.map(sync.track), [8, 9], "numbered after the album's last song")
        XCTAssertEqual(sync.tracks(adding: new.count), 9)
        XCTAssertEqual(AlbumNames.fileName(title: new[0].title, track: sync.track(0)), "08 Rest Stop.m4a")
    }

    @MainActor
    func testTheSyncButtonsPillNamesTheAlbum() {
        XCTAssertEqual(PlaylistSyncs.pill(added: 2, album: "Road Trip"), "Added 2 songs to “Road Trip”")
        XCTAssertEqual(PlaylistSyncs.pill(added: 1, album: "Road Trip"), "Added 1 song to “Road Trip”")
        XCTAssertEqual(PlaylistSyncs.pill(added: 0, album: "Road Trip"), "No new songs in “Road Trip”")
    }
}
