@testable import Muskey
import XCTest

/// Send downloads to Mac: which songs wait, where they go in the Mac's folder, and the playlists that take a song of the
/// iPhone or iPad.
final class DownloadSenderTests: XCTestCase {
    private let playlist = "https://www.youtube.com/playlist?list=PLmuskeytests0001"

    private func video(_ name: String) -> String { "https://www.youtube.com/watch?v=\(name)" }

    private func song(_ title: String, mac: String? = nil, link: String? = nil, album: String? = nil, folder: String = "Singles",
                      hash: String? = nil, size: Int64 = 1000) -> Song
    {
        let path = "\(folder)/\(title).m4a"
        var song = Song(id: "\(mac ?? "local"):\(path)", source: mac.map { .mac(macID: $0, songID: path) } ?? .local(path: path), title: title,
                        artist: "Ada Vale", album: folder, trackNumber: 1, discNumber: 1, duration: 200, size: size, untagged: false,
                        albumFromFolder: false, downloadedAlone: nil, shelfMark: nil)
        song.sourceLink = link
        song.albumSourceLink = album
        song.contentHash = hash
        return song
    }

    func testOnlyDownloadsThatTheMacLacksWait() {
        let new = song("Night Ferry", link: video("ferry"))
        let own = song("Harbour Lights")
        let recording = song("Take 1", link: video("take"), folder: "Recordings")
        let onMac = song("Low Road", link: video("road"), hash: "here")
        let sent = song("Bare Trees", link: video("trees"))
        let copy = song("Low Road", mac: "studio", link: video("road"), hash: "there", size: 1200)
        let waiting = DownloadSender.waiting([new, own, recording, onMac, sent], macSongs: [copy], sent: [DownloadSender.key(of: sent)!])
        XCTAssertEqual(waiting.map(\.title), ["Night Ferry"])
    }

    func testAPlaylistCopyWaitsAlsoWhenTheMacHasTheSingle() {
        let single = song("Night Ferry", mac: "studio", link: video("ferry"), hash: "single")
        let copy = song("Night Ferry", link: video("ferry"), album: playlist, folder: "Evening Songs", hash: "copy", size: 1100)
        XCTAssertEqual(DownloadSender.waiting([copy], macSongs: [single], sent: []).count, 1)
        let there = song("Night Ferry", mac: "studio", link: video("ferry"), album: playlist, folder: "Evening Songs", hash: "other", size: 1300)
        XCTAssertEqual(DownloadSender.waiting([copy], macSongs: [single, there], sent: []).count, 0)
    }

    func testTheSameDownloadWithOtherTagsShowsOnce() {
        let here = song("Night Ferry", link: video("ferry"), hash: "a")
        let there = song("Night Ferry", mac: "studio", link: video("ferry"), hash: "b", size: 1400)
        let other = song("Night Ferry", mac: "studio", link: video("ferry"), album: playlist, folder: "Evening Songs", hash: "c", size: 1500)
        XCTAssertEqual(Library.withoutCopies([there, other], of: [here]).map(\.contentHash), ["c"], "the playlist's copy still shows")
    }

    func testASongWrittenAgainShowsOnceBeforeTheSync() {
        let here = song("Warm-up", folder: "Sessions/Monday", hash: "new", size: 2000)
        var there = song("Warm-up", mac: "studio", folder: "Sessions/Monday", hash: "old", size: 2100)
        there.source = .mac(macID: "studio", songID: "Music/Sessions/Monday/Warm-up.m4a")
        XCTAssertEqual(Library.withoutCopies([there], of: [here], synced: ["studio": "Music"]).count, 0, "the same place in the Synced folder")
        XCTAssertEqual(Library.withoutCopies([there], of: [here], synced: ["studio": "Albums"]).count, 1, "another folder of the Mac")
        XCTAssertEqual(Library.withoutCopies([there], of: [here]).count, 1, "a Mac that this device doesn't sync with")
    }

    func testATakenPlaceGetsANumber() {
        XCTAssertEqual(DownloadSender.place("Singles/Night Ferry.m4a", taken: []), "Singles/Night Ferry.m4a")
        XCTAssertEqual(DownloadSender.place("Singles/Night Ferry.m4a", taken: ["singles/night ferry.m4a", "singles/night ferry 2.m4a"]),
                       "Singles/Night Ferry 3.m4a")
    }

    func testSongsOfThisDeviceFitInEveryPlaylist() {
        let onMac = song("Low Road", mac: "studio", link: video("road"), album: playlist, folder: "Evening Songs")
        let album = Album(id: "evening", title: "Evening Songs", artist: "Various", songs: [onMac])
        let here = song("Night Ferry", link: video("ferry"))
        XCTAssertEqual(Library.playlists([album], taking: [here], macSongs: [onMac]).count, 1)
        XCTAssertEqual(Library.playlists([album], taking: [song("Frost", mac: "studio")], macSongs: [onMac]).count, 1)
        XCTAssertEqual(Library.playlists([album], taking: [song("Frost", mac: "laptop")], macSongs: [onMac]).count, 0, "another Mac lacks it")
        XCTAssertEqual(Library.playlists([album], taking: [here, onMac], macSongs: [onMac]).count, 0, "songs of two places")
    }

    func testTheSameSongMatchesByItsPageOrItsNameAndLength() {
        XCTAssertTrue(Library.sameSong(song("A", link: video("ferry")), song("B", mac: "studio", link: video("ferry"))))
        XCTAssertTrue(Library.sameSong(song("Night Ferry"), song("Night Ferry", mac: "studio")))
        XCTAssertFalse(Library.sameSong(song("Night Ferry"), song("Low Road", mac: "studio")))
    }
}

/// Sending into the Mac's Synced folder, with the Mac's code behind the requests.
@MainActor final class DownloadSendTests: XCTestCase {
    private var world: SyncWorld!

    override func setUp() async throws { world = try SyncWorld() }
    override func tearDown() async throws { world.cleanUp() }

    private func song(_ path: String) -> Song {
        let title = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        var song = Song(id: "local:\(path)", source: .local(path: path), title: title, artist: "Ada Vale", album: "Singles", trackNumber: 1,
                        discNumber: 1, duration: 200, size: 10, untagged: false, albumFromFolder: false, downloadedAlone: nil, shelfMark: nil)
        song.sourceLink = "https://www.youtube.com/watch?v=\(title)"
        return song
    }

    func testSendsWhatTheMacLacksAndReplacesNothing() async throws {
        world.write(world.phone, "Singles/new.m4a", "new")
        world.write(world.phone, "Singles/taken.m4a", "from the phone")
        world.write(world.phone, "Singles/moved.m4a", "moved")
        world.write(world.mac, "Singles/taken.m4a", "another song")
        world.write(world.mac, "Elsewhere/there.m4a", "moved")
        world.write(world.mac, "Singles/old.m4a", "old")
        var sent: [String: DownloadSender.Sent] = [:]
        let songs = ["new", "taken", "moved"].map { song("Singles/\($0).m4a") }
        let count = try await DownloadSender.send(songs, from: world.phone, to: world.remote) { key, copy in
            sent[key] = copy
            return true
        }
        XCTAssertEqual(count, 2)
        XCTAssertEqual(world.contents(world.mac), ["Singles/new.m4a": "new", "Singles/taken.m4a": "another song", "Singles/taken 2.m4a": "from the phone",
                                                   "Elsewhere/there.m4a": "moved", "Singles/old.m4a": "old"])
        XCTAssertEqual(world.contents(world.phone).count, 3, "every song stays here")
        XCTAssertEqual(sent[DownloadSender.key(of: songs[2])!]?.path, "Elsewhere/there.m4a")
    }

    func testASongDeletedOnTheMacDoesNotComeBack() async throws {
        world.write(world.phone, "Singles/new.m4a", "new")
        world.write(world.mac, "Singles/other.m4a", "other")
        _ = try await DownloadSender.send([song("Singles/new.m4a")], from: world.phone, to: world.remote) { _, _ in true }
        // The Mac lists the song before it is deleted there, as it does after each refresh of its songs.
        _ = try await world.remote.list()
        try FileManager.default.removeItem(at: world.mac.appendingPathComponent("Singles/new.m4a"))
        let count = try await DownloadSender.send([song("Singles/new.m4a")], from: world.phone, to: world.remote) { _, _ in true }
        XCTAssertEqual(count, 0)
        XCTAssertNil(world.contents(world.mac)["Singles/new.m4a"])
    }

    func testAFailedSongIsLeftForTheNextTime() async throws {
        world.write(world.phone, "Singles/one.m4a", "one")
        world.write(world.phone, "Singles/two.m4a", "two")
        var uploads = 0
        world.remote.fault = { kind in
            guard kind == .upload else { return nil }
            uploads += 1
            return uploads == 1 ? .before : nil
        }
        var done: [String] = []
        let count = try await DownloadSender.send([song("Singles/one.m4a"), song("Singles/two.m4a")], from: world.phone, to: world.remote) { _, copy in
            done.append(copy.path)
            return true
        }
        XCTAssertEqual(count, 1)
        XCTAssertEqual(done, ["Singles/two.m4a"])
    }
}
