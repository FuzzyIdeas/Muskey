@testable import Muskey
import AVFoundation
import XCTest

/// The album made of a long recording: the rows of Export, the files it writes and their tags, and the Sessions shelf.
@MainActor
final class SessionAlbumTests: XCTestCase {
    private let rate = 48000.0
    private let block = 480
    private var root: URL!
    private var folders: StudioFolders!

    /// Windows scored by their RMS: music from 0.4, speech from 0.1, then silence.
    private static let byLoudness: @Sendable (UnsafeBufferPointer<Float>) -> WindowScorer.Scores = { samples in
        var squares: Float = 0
        for sample in samples { squares += sample * sample }
        let rms = (squares / Float(max(1, samples.count))).squareRoot()
        if rms >= 0.4 { return (0.95, 0.05, 0) }
        if rms >= 0.1 { return (0.1, 0.9, 0) }
        return (0, 0, 0.9)
    }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "album-tests-\(UUID().uuidString)")
        folders = StudioFolders(projects: root.appending(path: "Projects"), recordings: root.appending(path: "Recordings"))
        try FileManager.default.createDirectory(at: folders.recordings, withIntermediateDirectories: true)
        WindowScorer.override = .fake(Self.byLoudness)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        WindowScorer.override = nil
    }

    private func track(_ number: Int, _ parts: [ClosedRange<Double>], name: String? = nil) -> StudioTrack {
        StudioTrack(number: number, name: name, range: parts[0].lowerBound ... parts[parts.count - 1].upperBound, parts: parts)
    }

    // MARK: Rows

    func testJamsAreOnAndTalkIsOff() {
        let kinds: [ClosedRange<Double>: SoundKind] = [0 ... 60: .music, 70 ... 90: .speech, 100 ... 160: .music]
        let rows = SessionExport.rows([track(1, [0 ... 60]), track(2, [70 ... 90]), track(3, [100 ... 160], name: "Blues")],
                                      kind: { kinds[$0] ?? .silence }, partName: { $0.lowerBound == 0 ? "Warm-up" : nil }, album: nil)
        XCTAssertEqual(rows.map(\.on), [true, false, true])
        XCTAssertEqual(rows.map(\.kind), [.music, .speech, .music])
        // A track's own name first, then the name of its first part, then its number.
        XCTAssertEqual(rows.map(\.name), ["Warm-up", "Track 2", "Blues"])
    }

    func testAnUpdateKeepsTheTracksOfTheAlbum() {
        let album = SessionAlbum(name: "Monday", folder: "Sessions/Monday", sleeve: SessionSleeve(style: .date, seed: 0),
                                 tracks: [SessionAlbumTrack(file: "01 Talk.m4a", name: "Talk", parts: [70 ... 90])], exported: Date())
        let rows = SessionExport.rows([track(1, [0 ... 60]), track(2, [70 ... 90])], kind: { $0.lowerBound == 0 ? .music : .speech },
                                      partName: { _ in nil }, album: album)
        XCTAssertEqual(rows.map(\.on), [false, true])
    }

    func testAJoinedTrackTakesTheKindHeardLongestInItsParts() {
        // 40 s of music and 10 s of speech, with 100 s of speech between them that the track leaves out.
        let rows = SessionExport.rows([track(1, [0 ... 40, 140 ... 150])], kind: { $0.lowerBound == 0 ? .music : .speech },
                                      partName: { _ in nil }, album: nil)
        XCTAssertEqual(rows.first?.kind, .music)
        XCTAssertEqual(rows.first?.length ?? 0, 50, accuracy: 1e-9)
    }

    func testMajorityOfQuarterSeconds() {
        let kinds: [SoundKind] = Array(repeating: .speech, count: 8) + Array(repeating: .music, count: 12)
        XCTAssertEqual(SessionExport.majority(kinds, cell: 0.25, in: 0 ... 5), .music)
        XCTAssertEqual(SessionExport.majority(kinds, cell: 0.25, in: 0 ... 2), .speech)
        // A tie goes to music.
        XCTAssertEqual(SessionExport.majority(kinds, cell: 0.25, in: 1 ... 3), .music)
    }

    // MARK: Files

    func testFileNamesAreNumberedAndSafe() {
        XCTAssertEqual(SessionExport.fileNames(["Intro", "Intro", "a/b: c", ".hidden", ""]),
                       ["01 Intro.m4a", "02 Intro.m4a", "03 a b  c.m4a", "04 hidden.m4a", "05 Track 5.m4a"])
        XCTAssertEqual(SessionExport.fileNames(Array(repeating: "x", count: 120)).last, "120 x.m4a")
        // Another format's extension.
        XCTAssertEqual(SessionExport.fileNames(["Intro", "Riff"], extension: "mp3"), ["01 Intro.mp3", "02 Riff.mp3"])
    }

    func testSharePiecesTakeTheFormatsExtension() {
        let rows = [SessionExportRow(parts: [10 ... 20], name: "Riff", kind: .music, on: true),
                    SessionExportRow(parts: [0 ... 5, 30 ... 40], name: "Groove", kind: .music, on: true)]
        let joined = SessionExport.sharePieces(rows, joined: true, name: "Monday session", extension: "flac")
        XCTAssertEqual(joined.map(\.file), ["Monday session.flac"])
        // The joined file plays the parts in the order they were played.
        XCTAssertEqual(joined[0].parts, [0 ... 5, 10 ... 20, 30 ... 40])
        XCTAssertEqual(SessionExport.sharePieces(rows, joined: false, name: "x", extension: "mp3").map(\.file), ["01 Riff.mp3", "02 Groove.mp3"])
        XCTAssertEqual(SessionExport.sharePieces([rows[0]], joined: false, name: "x", extension: "m4a").map(\.file), ["Riff.m4a"])
    }

    func testLettersFollowTheParts() {
        let kinds = Array(repeating: SoundKind.speech, count: 8) + Array(repeating: SoundKind.music, count: 8)
        XCTAssertEqual(SessionExport.letters(kinds, cell: 0.25, parts: [0 ... 1, 2 ... 4]), "smm")
        XCTAssertEqual(SessionExport.letters(kinds, cell: 0.25, parts: [0 ... 1.5]), "ss")
        XCTAssertEqual(SessionExport.kind("q"), .silence)
    }

    func testTrackLayoutKeepsEightLines() {
        let layout = SessionTrackLayout(duration: 1500, width: 300, height: 300)
        XCTAssertEqual(layout.secondsPerLine, 195)
        XCTAssertEqual(layout.lines, 8)
        XCTAssertEqual(SessionTrackLayout(duration: 40, width: 300, height: 300).lines, 3)
        XCTAssertNil(layout.time(at: CGPoint(x: 2, y: 2)))
    }

    func testAlbumLineHasShorterForms() {
        let date = Date(timeIntervalSince1970: 1_797_271_200)
        let info = SessionAlbumInfo(id: nil, date: date, place: "Riverton", marks: 2)
        XCTAssertEqual(info.lines, ["14 December 2026 · Riverton", "14 Dec 2026 · Riverton", "14 Dec · Riverton", "14 Dec 2026"])
        XCTAssertEqual(SessionAlbumInfo(id: nil, date: date, marks: 0).lines, ["14 December 2026", "14 Dec 2026"])
    }

    func testSleeveSourceGathersStretches() {
        let kinds: [SoundKind] = Array(repeating: .music, count: 480) + Array(repeating: .silence, count: 480)
        let levels: [Float] = Array(repeating: 0.8, count: 480) + Array(repeating: 0, count: 480)
        let source = SessionSleeveSource.make(kinds: kinds, levels: levels, duration: 240, parts: [], tracks: 1, date: Date())
        XCTAssertEqual(source.kinds.count, SessionSleeveSource.count)
        XCTAssertEqual(source.at(0.1).kind, .music)
        XCTAssertEqual(source.at(0.1).level, 0.8, accuracy: 1e-6)
        XCTAssertEqual(source.at(0.9).kind, .silence)
    }

    func testAutomaticSleevePrefersAPhoto() {
        let id = UUID()
        XCTAssertEqual(SessionSleeve.automatic(id: id, photos: ["a", "b"]), SessionSleeve(style: .photo, seed: 0, photo: "a"))
        XCTAssertNotEqual(SessionSleeve.automatic(id: id, photos: []).style, .photo)
    }

    // MARK: Library

    private func song(_ id: String, album: String, artist: String, track: Int, session: String? = nil, added: Date? = nil) -> Song {
        var song = Song(id: id, source: .local(path: id), title: id, artist: artist, album: album, trackNumber: track, discNumber: 1, duration: 60,
                        size: 1, untagged: false, albumFromFolder: false)
        song.session = session
        song.added = added
        return song
    }

    func testSessionsSitOnTheTopShelfNewestLast() {
        let old = Date(timeIntervalSince1970: 1_000), new = Date(timeIntervalSince1970: 2_000)
        let songs = [
            song("a", album: "Abbey", artist: "Aardvarks", track: 1),
            song("a2", album: "Abbey", artist: "Aardvarks", track: 2),
            song("s1", album: "Older session", artist: SessionExport.artist, track: 1, session: "x", added: old),
            song("s2", album: "Newer session", artist: SessionExport.artist, track: 1, session: "y", added: new),
        ]
        let shelves = AlbumShelves.shelves(of: songs)
        // A session of one track stays an album, not a single.
        XCTAssertNil(shelves["s1"])
        let artists = Library.artists(of: songs, shelves: shelves)
        XCTAssertEqual(artists.first?.name, SessionExport.artist)
        XCTAssertEqual(artists.first?.albums.map(\.title), ["Newer session", "Older session"])
        XCTAssertTrue(artists.first?.albums.allSatisfy(\.session) == true)
        let library = Library()
        library.shelfMarks = ShelfMarks()
        let (shelf, rest, _) = library.onShelves(artists.flatMap(\.albums))
        // The newest stands last, next to the first album of the vinyl cabinet.
        XCTAssertEqual(shelf.map(\.title), ["Older session", "Newer session"])
        XCTAssertEqual(rest.map(\.title), ["Abbey"])
        XCTAssertEqual(SongsAlbumGroup.groups(rest).map(\.title), ["Albums"])
        library.shelfMarks = ShelfMarks()
    }

    func testAlbumsGoOnTheTopShelfAndSessionsComeOff() {
        // Two songs each, since a song alone in its album goes to its artist's Singles.
        let songs = [
            song("a", album: "Abbey", artist: "Aardvarks", track: 1),
            song("a2", album: "Abbey", artist: "Aardvarks", track: 2),
            song("b", album: "Backing tracks", artist: "Ola Brandt", track: 1),
            song("b2", album: "Backing tracks", artist: "Ola Brandt", track: 2),
            song("s1", album: "Session", artist: SessionExport.artist, track: 1, session: "x", added: Date(timeIntervalSince1970: 1_000)),
        ]
        let albums = Library.artists(of: songs, shelves: AlbumShelves.shelves(of: songs)).flatMap(\.albums)
        let library = Library()
        library.shelfMarks = ShelfMarks()
        let backing = try! XCTUnwrap(albums.first { $0.title == "Backing tracks" })
        let session = try! XCTUnwrap(albums.first { $0.title == "Session" })
        library.setShelved(backing, true)
        XCTAssertEqual(library.onShelves(albums).shelf.map(\.title), ["Session", "Backing tracks"])
        library.setShelved(session, false)
        XCTAssertEqual(library.onShelves(albums).shelf.map(\.title), ["Backing tracks"])
        XCTAssertEqual(library.onShelves(albums).albums.map(\.title).sorted(), ["Abbey", "Session"])
        library.setShelved(session, true)
        // Put back on the shelf now, so it stands newest, after Backing tracks.
        XCTAssertEqual(library.onShelves(albums).shelf.map(\.title), ["Backing tracks", "Session"])
        // A session goes from the top shelf, where it stands by default, to the bottom one.
        library.shelfMarks = ShelfMarks()
        library.setLowered(session, true)
        XCTAssertTrue(library.onShelves(albums).shelf.isEmpty)
        XCTAssertEqual(library.onShelves(albums).bottom.map(\.title), ["Session"])
        XCTAssertEqual(library.sharedShelfMarks().top[session.id]?.on, false, "the Mac gets it off the top shelf")
        library.setLowered(session, false)
        library.setShelved(backing, false)
        library.setShelved(session, false)
        XCTAssertTrue(library.onShelves(albums).shelf.isEmpty)
        library.shelfMarks = ShelfMarks()
    }

    func testRecentlyAddedPutsTheNewestAlbumFirst() {
        let songs = [
            song("a", album: "Abbey", artist: "Aardvarks", track: 1, added: Date(timeIntervalSince1970: 3_000)),
            song("a2", album: "Abbey", artist: "Aardvarks", track: 2, added: Date(timeIntervalSince1970: 2_000)),
            song("b", album: "Bloom", artist: "Ola Brandt", track: 1, added: Date(timeIntervalSince1970: 1_000)),
            song("b2", album: "Bloom", artist: "Ola Brandt", track: 2, added: Date(timeIntervalSince1970: 5_000)),
            song("c", album: "Cedar", artist: "Mira Os", track: 1),
            song("c2", album: "Cedar", artist: "Mira Os", track: 2),
        ]
        let albums = Library.artists(of: songs, shelves: AlbumShelves.shelves(of: songs)).flatMap(\.albums)
        XCTAssertEqual(AlbumOrder.recentlyAdded(albums).map(\.title), ["Bloom", "Abbey", "Cedar"])
    }

    func testASyncedCopyKeepsTheDateItCameToTheMac() {
        var mac = song("m", album: "Abbey", artist: "Aardvarks", track: 1, added: Date(timeIntervalSince1970: 1_000))
        mac.contentHash = "h1"
        var copy = song("l", album: "Abbey", artist: "Aardvarks", track: 1, added: Date(timeIntervalSince1970: 9_000))
        copy.contentHash = "h1"
        let own = song("o", album: "Bloom", artist: "Ola Brandt", track: 1, added: Date(timeIntervalSince1970: 8_000))
        let dated = Library.withArrivals([copy, own], from: [mac])
        XCTAssertEqual(dated.map(\.added), [Date(timeIntervalSince1970: 1_000), Date(timeIntervalSince1970: 8_000)])
    }

    // MARK: Export

    /// Records `parts` one after the other, each `(seconds, amplitude)` of a sine.
    private func record(_ studio: LiveRecordingStudio, _ parts: [(Double, Float)]) {
        var bounds: [(end: Int, amplitude: Float)] = []
        var end = 0
        for (seconds, amplitude) in parts {
            end += Int(seconds * rate)
            bounds.append((end, amplitude))
        }
        studio.newRecording()
        studio.record()
        var n = 0
        while n < end {
            let (host, _) = studio.manualRender(block)
            let samples = (0 ..< block).map { k -> Float in
                let amplitude = bounds.first { n + k < $0.end }?.amplitude ?? 0
                return amplitude * Float(sin(2 * .pi * 440 * Double(n + k) / rate))
            }
            studio.manualFeed(samples, host: host)
            n += block
        }
        studio.pause()
        let (host, _) = studio.manualRender(block)
        studio.manualFeed([Float](repeating: 0, count: block), host: host + StudioTransport.ticks(0.2))
    }

    func testExportWritesTaggedTracksAndUpdateReplacesThem() async throws {
        let studio = LiveRecordingStudio(output: .manual, folders: folders)
        await studio.startup?.value
        studio.preRoll = 0
        // Music, talk, music: two jams with talk between them.
        record(studio, [(30, 0.6), (20, 0.2), (30, 0.6)])
        await studio.settleSound()
        let rows = studio.exportRows()
        XCTAssertEqual(rows.filter(\.on).count, 2, "\(rows)")
        let request = SessionExportRequest(name: "Monday session", rows: rows, sleeve: SessionSleeve(style: .stripes, seed: 1), cover: nil,
                                           place: nil, photos: [], format: .mp3)
        var steps: [Int] = []
        let album = try await studio.exportAlbum(request) { done, _ in steps.append(done) }
        XCTAssertEqual(steps.last, 2)
        XCTAssertEqual(album.folder, "Sessions/Monday session")
        XCTAssertEqual(album.tracks.map(\.file), ["01 Track 1.mp3", "02 Track 2.mp3"])
        let folder = root.appending(path: album.folder)
        let first = folder.appending(path: album.tracks[0].file)
        let tags = try await TagEdit.read(first)
        XCTAssertEqual(tags.album, "Monday session")
        XCTAssertEqual(tags.artist, SessionExport.artist)
        XCTAssertEqual(tags.track, 1)
        XCTAssertEqual(tags.trackCount, 2)
        XCTAssertEqual(tags.session, studio.recordingID)
        // The library finds the album by the session id in the MP3's tag.
        let song = await Library.readTags(first, id: "local:x", source: .local(path: "x"))
        XCTAssertEqual(song.session, studio.recordingID)
        XCTAssertEqual(song.trackNumber, 1)
        // The first jam is music for most of its seconds.
        XCTAssertGreaterThan((album.tracks[0].kinds ?? "").filter { $0 == "m" }.count, 20)
        XCTAssertEqual(studio.sessionAlbum, album)

        // Update album with only the second jam: the first file goes, and the album keeps its folder.
        var fewer = studio.exportRows()
        XCTAssertEqual(fewer.map(\.on), rows.map(\.on))
        fewer[0].on = false
        // It is written lossless this time (FLAC where the device encodes it), and the MP3 files of the first save go.
        let lossless = SessionFormat(codec: SessionFormat.codecs.contains(.flac) ? .flac : .alac, kbps: 192)
        let updated = try await studio.exportAlbum(SessionExportRequest(name: "Monday session", rows: fewer, sleeve: album.sleeve, cover: nil,
                                                                        place: nil, photos: [], format: lossless)) { _, _ in }
        XCTAssertEqual(updated.folder, album.folder)
        let file = "01 Track 2.\(lossless.fileExtension)"
        XCTAssertEqual(updated.tracks.map(\.file), [file])
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }.sorted()
        XCTAssertEqual(files, [file])
        let track = await Library.readTags(folder.appending(path: file), id: "local:y", source: .local(path: "y"))
        XCTAssertEqual(track.session, studio.recordingID)
        XCTAssertEqual(track.album, "Monday session")
        // The recording stays as it was, with the album in its project file.
        let saved = try XCTUnwrap(RecordingProjectFile.load(folders.project(try XCTUnwrap(UUID(uuidString: studio.recordingID ?? "")))))
        XCTAssertEqual(saved.album?.tracks.count, 1)
        XCTAssertFalse(saved.state.lanes.isEmpty)
    }

    func testSaveWritesOnlyTheTimeThatAMovedEndLeavesEnabled() async throws {
        let studio = LiveRecordingStudio(output: .manual, folders: folders)
        await studio.startup?.value
        studio.preRoll = 0
        record(studio, [(30, 0.6), (20, 0.2), (30, 0.6)])
        await studio.settleSound()
        let lane = try XCTUnwrap(studio.lanes.first?.id)
        let first = try XCTUnwrap(studio.kept.first)
        XCTAssertEqual(first.upperBound - first.lowerBound, 30, accuracy: 1, "\(studio.kept)")
        let format = SessionFormat(codec: .alac, kbps: 192)
        func seconds(_ url: URL) throws -> Double {
            let file = try AVAudioFile(forReading: url)
            return Double(file.length) / file.processingFormat.sampleRate
        }
        func keptSeconds() -> Double { studio.kept.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
        // The first save, of the recording and its album, before any handle moves.
        let saved = try await studio.save(name: "Moved end")
        XCTAssertEqual(try seconds(saved), keptSeconds(), accuracy: 0.1)
        var album = try await studio.exportAlbum(SessionExportRequest(name: "Moved end", rows: studio.exportRows(),
                                                                      sleeve: SessionSleeve(style: .stripes, seed: 1), cover: nil, place: nil,
                                                                      photos: [], format: format)) { _, _ in }
        XCTAssertEqual(try seconds(root.appending(path: album.folder).appending(path: album.tracks[0].file)), first.upperBound - first.lowerBound,
                       accuracy: 0.1)
        // The end of the first jam moves 10 seconds in, as a handle does, and both are saved again.
        studio.moveEdge(of: lane, part: first, start: false, to: first.upperBound - 10)
        let rows = studio.exportRows()
        XCTAssertEqual(rows.first?.parts.last?.upperBound ?? 0, first.upperBound - 10, accuracy: 0.01, "\(rows)")
        XCTAssertEqual(rows.filter(\.on).count, 2, "the rows of the earlier album stay on")
        let again = try await studio.save(name: "Moved end")
        XCTAssertEqual(again, saved)
        XCTAssertEqual(try seconds(again), keptSeconds(), accuracy: 0.1, "\(studio.kept)")
        album = try await studio.exportAlbum(SessionExportRequest(name: "Moved end", rows: rows, sleeve: album.sleeve, cover: nil, place: nil,
                                                                  photos: [], format: format)) { _, _ in }
        let track = root.appending(path: album.folder).appending(path: album.tracks[0].file)
        XCTAssertEqual(try seconds(track), first.upperBound - first.lowerBound - 10, accuracy: 0.1)
        XCTAssertEqual(album.tracks[0].parts.last?.upperBound ?? 0, first.upperBound - 10, accuracy: 0.01)
    }
}
