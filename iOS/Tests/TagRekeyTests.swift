@testable import Muskey
import XCTest

/// What the iPhone keeps by a song's id, key or name, carried to the song's new id after an edit of its tags moved or
/// renamed it.
@MainActor
final class TagRekeyTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("tag-rekey-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func song(_ path: String, title: String, album: String = "Low Tide", artist: String = "Mira Vale", hash: String? = nil,
                      mac: String? = nil) -> Song {
        let source: SongSource = mac.map { .mac(macID: $0, songID: path) } ?? .local(path: path)
        let id = mac.map { "mac:\($0):\(path)" } ?? "local:\(path)"
        return Song(id: id, source: source, title: title, artist: artist, album: album, trackNumber: 1, discNumber: 1, duration: 200,
                    size: 1000, contentHash: hash)
    }

    // MARK: Pure helpers

    func testMappedKeepsTheOrderAndTheOtherIds() {
        XCTAssertEqual(TagRekey.mapped(["a", "b", "c"], ["b": "b2"]), ["a", "b2", "c"])
    }

    func testAnAlbumMovesOnlyWhenEverySongLeftIt() {
        let one = song("Low Tide/1.m4a", title: "One"), two = song("Low Tide/2.m4a", title: "Two")
        let oneNew = song("Low Tide (Deluxe)/1.m4a", title: "One", album: "Low Tide (Deluxe)")
        let twoNew = song("Low Tide (Deluxe)/2.m4a", title: "Two", album: "Low Tide (Deluxe)")
        let whole = TagRekey.movedAlbums([.init(old: one, new: oneNew), .init(old: two, new: twoNew)], remaining: [oneNew, twoNew])
        XCTAssertEqual(whole, [one.albumID: oneNew.albumID])
        let part = TagRekey.movedAlbums([.init(old: one, new: oneNew)], remaining: [oneNew, two])
        XCTAssertTrue(part.isEmpty, "the album keeps its plays while a song is still in it")
        let split = TagRekey.movedAlbums([.init(old: one, new: oneNew), .init(old: two, new: song("Elsewhere/2.m4a", title: "Two", album: "Elsewhere"))],
                                         remaining: [])
        XCTAssertTrue(split.isEmpty, "an album that went two ways keeps its plays")
    }

    func testCountsMoveToTheNewAlbumAndAddUp() {
        XCTAssertEqual(TagRekey.movedCounts(["old": 3, "new": 2, "other": 1], ["old": "new"]), ["new": 5, "other": 1])
    }

    func testHiddenSongsFollowByIdOrHashAndHiddenAlbumsByAlbum() {
        let old = song("Low Tide/1.m4a", title: "One", hash: "aa")
        let new = song("Low Tide/One (Live).m4a", title: "One (Live)", hash: "bb")
        let copy = song("Music/Low Tide/1.m4a", title: "One", hash: "aa", mac: "m")
        let items = [HiddenItem.song(old), HiddenItem.song(copy), HiddenItem(kind: .album, key: "x", name: "Low Tide"),
                     HiddenItem(kind: .artist, key: "mira vale", name: "Mira Vale")]
        let rekeyed = TagRekey.rekeyHidden(items, [.init(old: old, new: new)], albums: ["x": "y"])
        XCTAssertEqual(rekeyed[0].key, new.id)
        XCTAssertEqual(rekeyed[0].hash, "bb")
        XCTAssertEqual(rekeyed[0].name, "One (Live)")
        XCTAssertEqual(rekeyed[1].hash, "bb", "the Mac's copy hidden by the same hash stays hidden")
        XCTAssertEqual(rekeyed[2].key, "y")
        XCTAssertEqual(rekeyed[3], items[3])
    }

    func testTagsWrittenOnAMacCarryWhatIsKeptByTheHash() {
        let old = song("Low Tide/1.m4a", title: "One", hash: "aa"), same = song("Low Tide/2.m4a", title: "Two", hash: "cc")
        let new = song("Low Tide/1.m4a", title: "One", hash: "bb")
        var another = song("Low Tide/2.m4a", title: "Two", hash: "dd")
        another.duration = 180
        let pairs = Library.retags(from: [old, same], to: [new, another])
        XCTAssertEqual(pairs.map(\.old.contentHash), ["aa"], "another recording at the same place starts afresh")
        XCTAssertEqual(pairs.map(\.new.contentHash), ["bb"])
        XCTAssertTrue(Library.retags(from: [old, same], to: [old, same]).isEmpty)

        let library = Library()
        var carried: [String] = []
        library.retagged = { carried += $0.compactMap(\.new.contentHash) }
        let mac = song("Music/Low Tide/1.m4a", title: "One", hash: "aa", mac: "m"), macNew = song("Music/Low Tide/1.m4a", title: "One", hash: "bb", mac: "m")
        library.localSongs = [old]
        library.listed([mac])
        library.listed([macNew])
        XCTAssertEqual(carried, [], "the iPhone's copy keeps its key shift until the sync replaces it")
        let other = Library()
        other.retagged = { carried += $0.compactMap(\.new.contentHash) }
        other.listed([mac])
        other.listed([macNew])
        XCTAssertEqual(carried, ["bb"])
    }

    // MARK: Stems

    private func writeStems(key: String, frames: Int) throws -> URL {
        var header = Data("MSKSTEMS".utf8)
        header.append(contentsOf: [UInt8](repeating: 0, count: 8))
        var count = UInt64(frames)
        header.append(Data(bytes: &count, count: 8))
        header.append(contentsOf: [UInt8](repeating: 7, count: 64))
        let url = folder.appendingPathComponent(StemsCacheFile.url(key: key, frames: frames).lastPathComponent)
        try header.write(to: url)
        return url
    }

    func testStemsAreRenamedToTheNewKey() throws {
        let old = try writeStems(key: "aa", frames: 44100 * 200)
        let other = try writeStems(key: "zz", frames: 1000)
        XCTAssertEqual(TagRekey.stemsFrames(old), 44100 * 200)
        XCTAssertTrue(TagRekey.renameStems(from: "aa", to: "bb", in: folder))
        let renamed = folder.appendingPathComponent(StemsCacheFile.url(key: "bb", frames: 44100 * 200).lastPathComponent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamed.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "another song's stems stay")
        XCTAssertFalse(TagRekey.renameStems(from: "aa", to: "bb", in: folder))
    }

    func testAFileWithoutAStemsHeaderIsLeftAlone() throws {
        let url = folder.appendingPathComponent("junk.stems")
        try Data("not stems at all, just some bytes".utf8).write(to: url)
        XCTAssertNil(TagRekey.stemsFrames(url))
        XCTAssertFalse(TagRekey.renameStems(from: "aa", to: "bb", in: folder))
    }

    func testStemsCopiedFromAMacFollowTheKey() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "tag-rekey-\(UUID().uuidString)"))
        defaults.set(["aa": "one.stems", "cc": "two.stems"], forKey: "macStemsFiles")
        TagRekey.rekeyMacStems(from: "aa", to: "bb", defaults: defaults)
        XCTAssertEqual(defaults.dictionary(forKey: "macStemsFiles") as? [String: String], ["bb": "one.stems", "cc": "two.stems"])
    }

    // MARK: The stores

    func testCarryRekeysRecentsQueuePlaysMemoryVoiceAndLyrics() throws {
        let defaults = UserDefaults.standard
        let saved = ["recents", "queue", "albumPlays", "albumTrackHints", "shelfMarks"].map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }

        let one = song("Low Tide/1.m4a", title: "One", hash: "aa"), two = song("Low Tide/2.m4a", title: "Two", hash: "cc")
        let oneNew = song("Low Tide (Deluxe)/1.m4a", title: "One", album: "Low Tide (Deluxe)", hash: "bb")
        let twoNew = song("Low Tide (Deluxe)/2.m4a", title: "Two", album: "Low Tide (Deluxe)", hash: "dd")
        let library = Library()
        library.localSongs = [oneNew, twoNew]
        library.recentIDs = [two.id, "local:Other.m4a", one.id]
        library.queueIDs = [one.id]
        library.albumPlays = [one.albumID: 4]
        library.trackHints = [one.albumID: ["one": 1]]
        library.shelfMarks = ShelfMarks(top: [one.albumID: .init(on: true, at: 1_000)])

        let memory = SongMemoryStore(url: folder.appendingPathComponent("memory.json"))
        var kept = SongMemory()
        kept.semitones = -2
        memory.save(kept, for: one)
        let lyrics = LyricsCache(url: folder.appendingPathComponent("lyrics.json"))
        let oldLyrics = LyricsCache.key(LiveLyricsService.query(one))
        lyrics[oldLyrics] = LyricsCache.Entry(kind: .instrumental)

        TagRekey.carry([.init(old: one, new: oneNew), .init(old: two, new: twoNew)],
                       stores: .init(library: library, memory: memory, lyrics: lyrics, stems: folder))

        XCTAssertEqual(library.recentIDs, [twoNew.id, "local:Other.m4a", oneNew.id])
        XCTAssertEqual(library.queueIDs, [oneNew.id])
        XCTAssertEqual(library.albumPlays, [oneNew.albumID: 4])
        XCTAssertEqual(library.trackHints, [oneNew.albumID: ["one": 1]])
        XCTAssertEqual(library.shelfMarks.topTimes, [oneNew.albumID: 1_000])
        XCTAssertEqual(library.shelfMarks.top[one.albumID]?.on, false, "the old id is taken off the shelf on the Mac too")
        XCTAssertNil(memory[one])
        XCTAssertEqual(memory[oneNew]?.semitones, -2)
        XCTAssertNil(lyrics[oldLyrics])
        XCTAssertEqual(lyrics[LyricsCache.key(LiveLyricsService.query(oneNew))]?.kind, .instrumental)

        // The memory is written to its file, so it holds after a launch.
        XCTAssertEqual(SongMemoryStore(url: folder.appendingPathComponent("memory.json"))[oneNew]?.semitones, -2)
    }

    func testAnUnchangedSongCarriesNothing() {
        let one = song("Low Tide/1.m4a", title: "One", hash: "aa")
        let library = Library()
        let before = library.recentIDs
        TagRekey.carry([.init(old: one, new: one)], stores: .init(library: library))
        XCTAssertEqual(library.recentIDs, before)
    }

    func testRelativePathIsInsideTheRoot() {
        let root = folder!
        XCTAssertEqual(TagRekey.relative(root.appendingPathComponent("Low Tide/1.m4a"), root: root), "Low Tide/1.m4a")
        XCTAssertNil(TagRekey.relative(URL(fileURLWithPath: "/users/alex/Elsewhere/1.m4a"), root: root))
    }

    /// A new album name moves every song, and the old album's folder goes away with the last one. The edit names the old
    /// places by their real path, `/private/var` on an iPhone and `/private/tmp` here.
    func testRelativePathInAFolderThatWentAway() throws {
        let name = "muskey-rekey-\(UUID().uuidString)"
        let root = URL(fileURLWithPath: "/tmp/\(name)"), real = URL(fileURLWithPath: "/private/tmp/\(name)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(TagRekey.relative(real.appendingPathComponent("Mira Vale/Low Tide/1.m4a"), root: root), "Mira Vale/Low Tide/1.m4a")
        XCTAssertEqual(TagRekey.relative(root.appendingPathComponent("Mira Vale/Low Tide/1.m4a"), root: root), "Mira Vale/Low Tide/1.m4a")
    }
}

/// The ids of the Mac's songs after a save that took two requests.
@MainActor
final class TagMacMovesTests: XCTestCase {
    func testMovesJoinEndToEnd() {
        let moves = LiveTagBackend.chained([("a", "b"), ("c", "c"), ("b", "d"), ("e", "f")])
        XCTAssertEqual(moves.map { "\($0.from)>\($0.to)" }, ["a>d", "c>c", "e>f"])
    }
}
