@testable import Muskey
import XCTest

/// Answers the paired Mac's requests: `/api/hello` with the Mac's hello, `/api/lyrics` with the answer that a test
/// sets, and every other path with a 404. A Mac that doesn't answer fails every request as one that can't be reached.
final class MacStub: URLProtocol {
    struct Lyrics {
        var status: Int
        var body: String

        static func reply(status: Int, body: String) -> Lyrics { Lyrics(status: status, body: body) }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var state = (macID: "", reachable: true, lyrics: Lyrics.reply(status: 404, body: "Not found"),
                                                    asked: [URLRequest]())

    static func reset(macID: String, reachable: Bool = true, lyrics: Lyrics = .reply(status: 404, body: "Not found")) {
        lock.withLock { state = (macID, reachable, lyrics, []) }
    }

    static func answer(_ lyrics: Lyrics, reachable: Bool = true) {
        lock.withLock {
            state.lyrics = lyrics
            state.reachable = reachable
        }
    }

    /// The requests for lyrics that reached the Mac.
    static var lyricsRequests: [URLRequest] { lock.withLock { state.asked.filter { $0.url?.path == "/api/lyrics" } } }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MacStub.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let state = Self.lock.withLock {
            Self.state.asked.append(request)
            return Self.state
        }
        guard state.reachable else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let status: Int, body: String
        switch request.url?.path {
        case "/api/hello":
            (status, body) = (200, #"{"id":"\#(state.macID)","name":"Studio Mac","addresses":["192.168.1.20"],"https":false}"#)
        case "/api/lyrics":
            (status, body) = (state.lyrics.status, state.lyrics.body)
        default:
            (status, body) = (404, "Not found")
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Lyrics from the paired Mac's `GET /api/lyrics`, against a stubbed Mac: what each answer becomes, and what the
/// lyrics service keeps of it.
@MainActor
final class MacLyricsTests: XCTestCase {
    private var link: MacLink!
    private var session: URLSession!
    private var current: MacInfo?
    private var folder: URL!

    private let query: (title: String, artist: String, album: String?, duration: Double?) = ("Paper Lanterns", "Ada Vale", "Low Tide", 200)
    private let song = Song(id: "local:Ada Vale/Low Tide/1 Paper Lanterns.m4a", source: .local(path: "Ada Vale/Low Tide/1 Paper Lanterns.m4a"),
                            title: "Paper Lanterns", artist: "Ada Vale", album: "Low Tide", trackNumber: 1, discNumber: 1, duration: 200, size: 0)
    private let found = #"{"kind":"found","lines":[{"time":12,"text":"Paper lanterns on the water"},{"time":16.5,"text":"Drifting where the river bends"}],"synced":true}"#

    override func setUp() async throws {
        link = try XCTUnwrap(AppModel.shared?.macLink, "the app runs with its Mac link")
        session = link.session
        current = link.current
        link.session = URLSession(configuration: MacStub.configuration())
        folder = FileManager.default.temporaryDirectory.appending(path: "mac-lyrics-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        link.current = current
        link.session = session
        try? FileManager.default.removeItem(at: folder)
    }

    /// Pairs a Mac that no other test knows, so its status starts fresh, and makes the stub answer `lyrics`.
    private func pairMac(_ lyrics: MacStub.Lyrics, reachable: Bool = true) {
        let id = "lyrics-\(UUID().uuidString.prefix(8).lowercased())"
        MacStub.reset(macID: id, reachable: reachable, lyrics: lyrics)
        link.current = MacInfo(id: id, name: "Studio Mac", addresses: ["192.168.1.20"], port: 25471, key: String(repeating: "ab", count: 16), https: false)
    }

    private func macLyrics() async -> LyricsAnswer {
        await LiveLyricsService.macLyrics(query)
    }

    func testFoundAnswerBecomesSyncedLines() async throws {
        pairMac(.reply(status: 200, body: found))
        let answer = await macLyrics()
        guard case let .found(lyrics) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(lyrics.timing, .synced)
        XCTAssertEqual(lyrics.lines.map(\.text), ["Paper lanterns on the water", "Drifting where the river bends"])
        XCTAssertEqual(lyrics.lines.map(\.time), [12, 16.5])
        XCTAssertFalse(lyrics.otherVersion)

        // The request names the song and carries the pairing key.
        let request = try XCTUnwrap(MacStub.lyricsRequests.last)
        let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "title" }?.value, "Paper Lanterns")
        XCTAssertEqual(items.first { $0.name == "artist" }?.value, "Ada Vale")
        XCTAssertEqual(items.first { $0.name == "album" }?.value, "Low Tide")
        XCTAssertEqual(items.first { $0.name == "duration" }?.value, "200.000")
        XCTAssertEqual(request.value(forHTTPHeaderField: MacLink.keyHeader), String(repeating: "ab", count: 16))
    }

    func testLinesWithoutTimesAreEstimated() async {
        pairMac(.reply(status: 200, body: #"{"kind":"found","lines":[{"time":0,"text":"Paper lanterns"}],"synced":false,"otherVersion":true}"#))
        let answer = await macLyrics()
        guard case let .found(lyrics) = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(lyrics.timing, .estimated)
        XCTAssertTrue(lyrics.otherVersion)
    }

    func testInstrumentalAndNotFound() async {
        pairMac(.reply(status: 200, body: #"{"kind":"instrumental"}"#))
        let instrumental = await macLyrics()
        XCTAssertEqual(instrumental, .instrumental)
        pairMac(.reply(status: 200, body: #"{"kind":"notFound"}"#))
        let notFound = await macLyrics()
        XCTAssertEqual(notFound, .notFound)
        pairMac(.reply(status: 200, body: #"{"kind":"found","lines":[]}"#))
        let empty = await macLyrics()
        XCTAssertEqual(empty, .notFound, "found without lines")
        pairMac(.reply(status: 200, body: #"{"kind":"failed"}"#))
        let failed = await macLyrics()
        XCTAssertEqual(failed, .failed)
    }

    /// A Mac with an older Muskey answers 404.
    func testMissingEndpointIsNotFound() async {
        pairMac(.reply(status: 404, body: "Not found"))
        let answer = await macLyrics()
        XCTAssertEqual(answer, .notFound)
        XCTAssertEqual(MacStub.lyricsRequests.count, 1)
    }

    func testServerErrorIsNotFound() async {
        pairMac(.reply(status: 500, body: "Internal error"))
        let answer = await macLyrics()
        XCTAssertEqual(answer, .notFound)
    }

    func testUnreadableAnswerIsNotFound() async {
        pairMac(.reply(status: 200, body: "<html>not lyrics</html>"))
        let garbage = await macLyrics()
        XCTAssertEqual(garbage, .notFound)
        pairMac(.reply(status: 200, body: #"{"lines":[]}"#))
        let noKind = await macLyrics()
        XCTAssertEqual(noKind, .notFound)
    }

    func testMacThatDoesNotAnswerFails() async {
        pairMac(.reply(status: 200, body: found), reachable: false)
        let answer = await macLyrics()
        XCTAssertEqual(answer, .failed)
        XCTAssertTrue(MacStub.lyricsRequests.isEmpty)
    }

    func testWithoutAPairedMacThereAreNoLyrics() async {
        MacStub.reset(macID: "none", lyrics: .reply(status: 200, body: found))
        link.current = nil
        let answer = await macLyrics()
        XCTAssertEqual(answer, .notFound)
        XCTAssertTrue(MacStub.lyricsRequests.isEmpty)
    }

    // MARK: The service and its cache

    private func service() -> LiveLyricsService {
        LiveLyricsService(cache: LyricsCache(url: folder.appending(path: "lyrics.json")))
    }

    func testServiceAsksTheMacOnce() async {
        pairMac(.reply(status: 200, body: found))
        let service = service()
        let first = await service.lyrics(for: song, audio: nil)
        guard case let .ready(lines, credit, estimated) = first else { return XCTFail("\(first)") }
        XCTAssertEqual(lines.map(\.text), ["Paper lanterns on the water", "Drifting where the river bends"])
        XCTAssertNil(credit)
        XCTAssertFalse(estimated)
        XCTAssertEqual(MacStub.lyricsRequests.count, 1)

        let second = await service.lyrics(for: song, audio: nil)
        XCTAssertEqual(second, first)
        // A new service reads the same file, as after a relaunch.
        let relaunched = await LiveLyricsService(cache: LyricsCache(url: folder.appending(path: "lyrics.json"))).lyrics(for: song, audio: nil)
        XCTAssertEqual(relaunched, first)
        XCTAssertEqual(MacStub.lyricsRequests.count, 1)
    }

    func testServiceAsksAgainAfterTheMacDidNotAnswer() async {
        pairMac(.reply(status: 200, body: found), reachable: false)
        let service = service()
        let failed = await service.lyrics(for: song, audio: nil)
        XCTAssertEqual(failed, .unavailable)

        pairMac(.reply(status: 200, body: found))
        let found = await service.lyrics(for: song, audio: nil)
        guard case let .ready(lines, _, _) = found else { return XCTFail("\(found)") }
        XCTAssertEqual(lines.count, 2)
    }

    func testServiceKeepsASongThatTheMacDoesNotHave() async {
        pairMac(.reply(status: 200, body: #"{"kind":"notFound"}"#))
        let service = service()
        let missing = await service.lyrics(for: song, audio: nil)
        XCTAssertEqual(missing, .unavailable)
        XCTAssertTrue(service.unwritten(for: song), "lyrics can be written by ear")
        _ = await service.lyrics(for: song, audio: nil)
        XCTAssertEqual(MacStub.lyricsRequests.count, 1)
    }

    // MARK: Lyrics written by ear

    private let heardLines = [
        LyricLine(time: 12, text: "Paper lanterns on the water"), LyricLine(time: 16.5, text: "Drifting where the river bends"),
        LyricLine(time: 21, text: "Every light a little promise"),
    ]

    func testWritesLyricsOnlyForSongsThatTheMacDoesNotHave() async {
        let service = service()
        // A Mac that doesn't answer waits for Retry, and an instrumental has nothing to write.
        pairMac(.reply(status: 200, body: found), reachable: false)
        _ = await service.lyrics(for: song, audio: nil)
        XCTAssertFalse(service.unwritten(for: song))
        pairMac(.reply(status: 200, body: #"{"kind":"instrumental"}"#))
        _ = await service.lyrics(for: song, audio: nil)
        XCTAssertFalse(service.unwritten(for: song))

        // Retry forgets the instrumental, and now the Mac has no lyrics for the song.
        service.forget(song)
        pairMac(.reply(status: 200, body: #"{"kind":"notFound"}"#))
        let missing = await service.lyrics(for: song, audio: nil)
        XCTAssertEqual(missing, .unavailable)
        XCTAssertTrue(service.unwritten(for: song))

        let written = service.written(for: song, lines: heardLines)
        XCTAssertEqual(written, .ready(lines: heardLines, credit: "Transcribed by Whisper", estimated: false))
        XCTAssertFalse(service.unwritten(for: song))
        let relaunched = LiveLyricsService(cache: LyricsCache(url: folder.appending(path: "lyrics.json")))
        let again = await relaunched.lyrics(for: song, audio: nil)
        XCTAssertEqual(again, written)

        // A week later the Mac is asked again: the written lines stay while it has no lyrics, and give way when it has
        // them.
        let key = LyricsCache.key(LiveLyricsService.query(song))
        relaunched.cache.update(key) { $0.date = Date().addingTimeInterval(-8 * 86400) }
        let stillMissing = await relaunched.lyrics(for: song, audio: nil)
        XCTAssertEqual(stillMissing, written)
        XCTAssertFalse(relaunched.unwritten(for: song))
        relaunched.cache.update(key) { $0.date = Date().addingTimeInterval(-8 * 86400) }
        pairMac(.reply(status: 200, body: found))
        guard case let .ready(lines, credit, _) = await relaunched.lyrics(for: song, audio: nil) else { return XCTFail("not found") }
        XCTAssertEqual(lines.map(\.text), ["Paper lanterns on the water", "Drifting where the river bends"])
        XCTAssertNil(credit)
    }

    // MARK: Texts

    func testFailureTexts() {
        XCTAssertEqual(MacLink.Failure.needsDownloader.errorDescription, "The Mac couldn't read the link")
        XCTAssertEqual(SongsFailure.needsDownloader.text, "Download failed")
        XCTAssertEqual(AudioLinks.Failure.notAudio.errorDescription, "The link isn't an audio file")
        XCTAssertEqual(AudioLinks.Failure.status(403).errorDescription, "The site answered 403")
    }
}
