import AVFoundation
@testable import Muskey
import XCTest

/// Take Out of Playlist and Add to Playlist, on real M4A files in a folder of their own: which albums are playlists, the
/// tags that a song taken out gets, the other copy of a song, and the clones that Add to Playlist writes.
final class PlaylistSongsTests: XCTestCase {
    private var folder: URL!
    private let link = "https://www.youtube.com/playlist?list=PLmuskeytests0001"

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "playlist-songs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A short AAC song with `change` written into it.
    private func song(_ path: String, seconds: Double = 2, _ change: TagEdit.Change) async throws -> URL {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings)
            let frames = AVAudioFrameCount(44100 * seconds)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
            buffer.frameLength = frames
            for channel in 0 ..< Int(file.processingFormat.channelCount) {
                for frame in 0 ..< Int(frames) {
                    buffer.floatChannelData?[channel][frame] = Float(sin(Double(frame) * 2 * .pi * 330 / 44100) * 0.3)
                }
            }
            try file.write(from: buffer)
        }
        let result = await TagEdit.apply([TagEdit.Edit(url: url, change: change)], move: false)
        XCTAssertEqual(result.failed.count, 0, "the tags of \(path) are written")
        return url
    }

    func testOnlyAPlaylistLinkMarksAPlaylist() {
        XCTAssertTrue(PlaylistSongs.isPlaylist(link))
        XCTAssertFalse(PlaylistSongs.isPlaylist("https://music.youtube.com/playlist?list=OLAK5uy_album0000000"), "an album of YouTube Music")
        XCTAssertFalse(PlaylistSongs.isPlaylist("https://www.youtube.com/watch?v=abc&list=PLmuskeytests0001"), "a song opened from a playlist")
        XCTAssertFalse(PlaylistSongs.isPlaylist("https://www.youtube.com/playlist?list=RDmix0000000"), "a Mix")
        XCTAssertFalse(PlaylistSongs.isPlaylist(nil))
    }

    func testTakingOutClearsThePlaylistAndKeepsTheFoundAlbum() {
        let bare = PlaylistSongs.takeOut(found: nil)
        XCTAssertEqual(bare.album, "")
        XCTAssertEqual(bare.albumArtist, "")
        XCTAssertEqual(bare.track, 0)
        XCTAssertEqual(bare.albumLink, "")
        XCTAssertEqual(bare.shelf, "", "the library's rule decides between Singles, Live and the album")
        XCTAssertNil(bare.title, "the title stays")
        XCTAssertNil(bare.artist, "the artist stays")
        let found = PlaylistSongs.takeOut(found: TagEdit.Change(artist: "Someone Else", album: "Open Water", track: 3, trackCount: 10))
        XCTAssertEqual(found.album, "Open Water")
        XCTAssertEqual(found.track, 3)
        XCTAssertEqual(found.trackCount, 10)
        XCTAssertNil(found.artist, "only the album comes from the match")
    }

    func testTheOtherCopyIsTheSameSongNotAnotherOne() {
        let song = PlaylistSongs.Copy(url: URL(fileURLWithPath: "/music/Road Mix/03 Harbour.m4a"), title: "Harbour", artist: "Mira Vale", duration: 201,
                                      link: "https://www.youtube.com/watch?v=aaaaaaaaaaa")
        let single = PlaylistSongs.Copy(url: URL(fileURLWithPath: "/music/Mira Vale/Harbour.m4a"), title: "Harbour", artist: "Mira Vale", duration: 201.4)
        let live = PlaylistSongs.Copy(url: URL(fileURLWithPath: "/music/Mira Vale/Harbour (Live).m4a"), title: "Harbour", artist: "Mira Vale", duration: 260)
        let page = PlaylistSongs.Copy(url: URL(fileURLWithPath: "/music/Mira Vale/x.m4a"), title: "Harbour (Official Video)", artist: "MiraVEVO",
                                      duration: 230, link: song.link)
        XCTAssertEqual(PlaylistSongs.twin(of: song, among: [live, single]), single.url, "the same title and artist, within a second")
        XCTAssertNil(PlaylistSongs.twin(of: song, among: [live]), "a version of another length is another song")
        XCTAssertEqual(PlaylistSongs.twin(of: song, among: [page]), page.url, "a download of the same page")
        XCTAssertNil(PlaylistSongs.twin(of: song, among: [song]), "the song itself")
    }

    func testAddWritesAClonePastTheLastTrackAndSkipsASongThatIsThere() async throws {
        let mix = folder.appending(path: "Kite/Road Mix")
        let first = try await song("Kite/Road Mix/01 Open Road.m4a", TagEdit.Change(title: "Open Road", artist: "June Harlow", albumArtist: "Kite",
                                                                                  album: "Road Mix", track: 1, trackCount: 1, albumLink: link))
        let loose = try await song("Mira Vale/Harbour.m4a", seconds: 3, TagEdit.Change(title: "Harbour", artist: "Mira Vale", year: "2019",
                                                                                     link: "https://www.youtube.com/watch?v=bbbbbbbbbbb"))
        let target = PlaylistSongs.Target(title: "Road Mix", artist: "Kite", link: link, folder: mix)
        let has = [PlaylistSongs.Copy(url: first, title: "Open Road", artist: "June Harlow", duration: 2)]
        _ = await TagEdit.apply([TagEdit.Edit(url: loose, change: TagEdit.Change(albumCover: true))])
        let added = await PlaylistSongs.add([loose], to: target, has: has)
        XCTAssertEqual(added.failed, 0)
        let clone = try XCTUnwrap(added.written.first)
        XCTAssertEqual(clone.deletingLastPathComponent().standardizedFileURL.path, mix.standardizedFileURL.path)
        XCTAssertEqual(clone.lastPathComponent, "02 Harbour.m4a")
        let tags = try await TagEdit.read(clone)
        XCTAssertEqual(tags.album, "Road Mix")
        XCTAssertEqual(tags.albumArtist, "Kite")
        XCTAssertEqual(tags.track, 2)
        XCTAssertEqual(tags.albumLink, link, "the playlist's link marks the clone as one of its songs")
        XCTAssertEqual(tags.title, "Harbour")
        XCTAssertEqual(tags.artist, "Mira Vale")
        XCTAssertEqual(tags.link, "https://www.youtube.com/watch?v=bbbbbbbbbbb")
        XCTAssertNil(tags.albumCover, "the mark of the song whose cover an album shows stays with that album")
        let kept = try await TagEdit.read(loose)
        XCTAssertNil(kept.album, "the song stays where it was, with its own tags")
        XCTAssertNil(kept.albumLink)
        let again = await PlaylistSongs.add([loose], to: target, has: has + [PlaylistSongs.Copy(url: clone, title: "Harbour", artist: "Mira Vale",
                                                                                                 duration: tags.duration, link: tags.link)])
        XCTAssertEqual(again.written.count, 0)
        XCTAssertEqual(again.already, 1, "a song that the playlist has is skipped")
        let mac = PlaylistSongs.Target(title: "Low Tide", artist: "Kite", link: link, folder: folder.appending(path: "Kite/Low Tide"))
        let numbered = await PlaylistSongs.add([loose], to: mac, has: [], after: 7)
        XCTAssertEqual(numbered.written.first?.lastPathComponent, "08 Harbour.m4a", "after the songs that only the Mac has")
    }

    func testAddedSongsKeepTheirCoversAndTakeThePlaylistsOnlyWhenTheyHaveNone() async throws {
        let picture = { (name: String) in try XCTUnwrap(TagEdit.cover(from: MockCovers.cover(for: name, side: 300).jpegData(compressionQuality: 0.9)!)) }
        let mixCover = try picture("Day"), ownCover = try picture("Night")
        let first = try await song("Kite/Road Mix/01 Open Road.m4a", TagEdit.Change(title: "Open Road", artist: "June Harlow", albumArtist: "Kite",
                                                                                  album: "Road Mix", track: 1, trackCount: 1, albumLink: link, cover: mixCover))
        let covered = try await song("Mira Vale/Harbour.m4a", seconds: 3, TagEdit.Change(title: "Harbour", artist: "Mira Vale", cover: ownCover))
        let bare = try await song("Mira Vale/Lantern.m4a", seconds: 4, TagEdit.Change(title: "Lantern", artist: "Mira Vale"))
        let target = PlaylistSongs.Target(title: "Road Mix", artist: "Kite", link: link, folder: folder.appending(path: "Kite/Road Mix"))
        let added = await PlaylistSongs.add([covered, bare], to: target, has: [PlaylistSongs.Copy(url: first, title: "Open Road", artist: "June Harlow", duration: 2)])
        XCTAssertEqual(added.written.count, 2)
        let covers = [await TagEdit.cover(of: added.written[0]), await TagEdit.cover(of: added.written[1])]
        XCTAssertEqual(covers[0], ownCover, "a song keeps its cover in the playlist")
        XCTAssertEqual(covers[1], mixCover, "a song without a cover takes the playlist's")
    }

    func testAPlaylistsOwnPictureIsMarkedOnTheSongThatCarriesIt() async throws {
        let source = try await song("Mira Vale/Harbour.m4a", TagEdit.Change(title: "Harbour", artist: "Mira Vale"))
        let tags = AlbumTags(title: "Harbour", artist: "Mira Vale", album: "Road Mix", albumArtist: "Kite", track: 1, tracks: 2, albumCover: true)
        let written = await AlbumNames.write(source, tags: tags, cover: nil, to: folder.appending(path: "Kite/Road Mix/01 Harbour.m4a"))
        let clone = await AlbumNames.clone(source, tags: tags, cover: nil, to: folder.appending(path: "Kite/Road Mix/02 Harbour.m4a"))
        for file in [written, clone] {
            let read = try await TagEdit.read(try XCTUnwrap(file))
            XCTAssertEqual(read.albumCover, true)
        }
        XCTAssertTrue(AlbumNames.isVideoCover("https://i.ytimg.com/vi/aaaaaaaaaaa/hqdefault.jpg?x=1"))
        XCTAssertFalse(AlbumNames.isVideoCover("https://i.ytimg.com/pl_c/PLx/generated_thumbnail.jpg"))
        XCTAssertEqual(AlbumNames.videoCovers(of: "https://music.youtube.com/watch?v=aaaaaaaaaaa").first, "https://i.ytimg.com/vi/aaaaaaaaaaa/maxresdefault.jpg")
    }

    func testTakingOutWritesTheTagsThatPutTheSongBack() async throws {
        let url = try await song("Kite/Road Mix/03 Harbour.m4a", TagEdit.Change(title: "Harbour", artist: "Mira Vale", albumArtist: "Kite",
                                                                                album: "Road Mix", track: 3, trackCount: 15, albumLink: link))
        let result = await TagEdit.apply([TagEdit.Edit(url: url, change: PlaylistSongs.takeOut(found: nil))], move: false)
        XCTAssertEqual(result.failed.count, 0)
        let tags = try await TagEdit.read(try XCTUnwrap(result.done.first?.to))
        XCTAssertNil(tags.album)
        XCTAssertNil(tags.albumArtist)
        XCTAssertNil(tags.albumLink)
        XCTAssertTrue(tags.track == nil || tags.track == 0)
        XCTAssertEqual(tags.title, "Harbour")
        XCTAssertEqual(tags.artist, "Mira Vale")
    }

    func testPillWords() {
        XCTAssertEqual(PlaylistSongs.done(3, name: nil, action: .takeOut, playlist: "Backing tracks"), "Took 3 songs out of “Backing tracks”")
        XCTAssertEqual(PlaylistSongs.done(1, name: "Summer Groove", action: .add, playlist: "Road Trip"), "Added “Summer Groove” to “Road Trip”")
        XCTAssertEqual(PlaylistSongs.working(2, name: nil, playlist: "Backing tracks"), "Taking 2 songs out of “Backing tracks”")
        XCTAssertEqual(PlaylistSongs.failed(1, action: .add, playlist: "Road Trip"), "Couldn't add 1 song to “Road Trip”")
        XCTAssertEqual(PlaylistSongs.done(1, name: "Dark Things", action: .move, playlist: "Backing tracks"), "Moved “Dark Things” to “Backing tracks”")
        XCTAssertEqual(PlaylistSongs.failed(2, action: .move, playlist: "Road Trip"), "Couldn't move 2 songs to “Road Trip”")
    }
}
