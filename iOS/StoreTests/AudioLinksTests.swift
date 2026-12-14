import AVFoundation
@testable import Muskey
import XCTest

/// Answers the requests for `https://songs.example/…` with the reply that a test sets, as the site of a link would.
/// It is registered for URLSession.shared, which AudioLinks downloads with, only while a test runs.
final class SongSiteStub: URLProtocol {
    struct Reply {
        var status: Int
        var type: String
        var body: Data
    }

    static let host = "songs.example"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current = Reply(status: 404, type: "text/plain", body: Data())
    nonisolated(unsafe) private static var count = 0

    static var reply: Reply {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    static var requests: Int { lock.withLock { count } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply = Self.lock.withLock {
            Self.count += 1
            return Self.current
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": reply.type, "Content-Length": "\(reply.body.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Links to audio files: which links count as one, the file name and title that a link gives, and the download into
/// the Muskey folder, against a stubbed site.
@MainActor
final class AudioLinksTests: XCTestCase {
    /// Files that a test downloaded into the Muskey folder, removed after it.
    private var downloaded: [URL] = []

    override func setUp() async throws {
        URLProtocol.registerClass(SongSiteStub.self)
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(SongSiteStub.self)
        for file in downloaded { try? FileManager.default.removeItem(at: file) }
        downloaded = []
        await AppModel.shared?.library.scanLocal()
    }

    private func url(_ text: String) -> URL { URL(string: text)! }

    // MARK: Links

    func testAcceptsLinksToAudioFiles() {
        for text in ["https://songs.example/a.mp3", "http://songs.example/music/a.m4a", "https://songs.example/a.aac", "https://songs.example/a.wav",
                     "https://songs.example/a.aif", "https://songs.example/a.aiff", "https://songs.example/a.flac", "https://songs.example/a.caf",
                     "https://songs.example/a.alac", "https://songs.example/A.FLAC", "HTTPS://SONGS.EXAMPLE/A.Mp3",
                     "https://songs.example/a.mp3?token=1#start"] {
            XCTAssertTrue(AudioLinks.isAudioFile(url(text)), text)
        }
    }

    func testRejectsOtherLinks() {
        for text in ["https://www.youtube.com/watch?v=abc", "https://youtu.be/abc", "https://open.spotify.com/track/abc",
                     "https://music.youtube.com/playlist?list=OLAK5uy_x", "https://songs.example/video.mp4", "https://songs.example/clip.mov",
                     "https://songs.example/list.m3u8", "https://songs.example/page", "https://songs.example/", "https://songs.example/a.mp3.html",
                     "ftp://songs.example/a.mp3", "file:///tmp/a.mp3"] {
            XCTAssertFalse(AudioLinks.isAudioFile(url(text)), text)
        }
    }

    func testFileName() {
        XCTAssertEqual(AudioLinks.fileName(for: url("https://songs.example/music/Paper%20Lanterns.mp3")), "Paper Lanterns.mp3")
        XCTAssertEqual(AudioLinks.fileName(for: url("https://songs.example/Northbound.MP3?token=1")), "Northbound.mp3")
        XCTAssertEqual(AudioLinks.fileName(for: url("https://songs.example/AC%2FDC%3A%20Live.flac")), "AC-DC- Live.flac", "no slash or colon")
        XCTAssertEqual(AudioLinks.fileName(for: url("https://songs.example/%20%20Salt%20and%20Cedar%20.wav")), "Salt and Cedar.wav")
        XCTAssertEqual(AudioLinks.fileName(for: url("https://songs.example/%20%20.wav")), "Song.wav", "a name of spaces only")
        XCTAssertEqual(AudioLinks.fileName(for: url("https://songs.example/100%25%20Pure.m4a")), "100% Pure.m4a")
        XCTAssertEqual(AudioLinks.fileName(for: url("https://songs.example/Side%2541.mp3")), "Side%41.mp3")
    }

    func testTitle() {
        XCTAssertEqual(AudioLinks.title(of: url("https://songs.example/Ada%20Vale%20-%20Paper%20Lanterns.m4a")), "Ada Vale - Paper Lanterns")
        XCTAssertEqual(AudioLinks.title(of: url("https://songs.example/music/%20Northbound%20.mp3?x=1")), "Northbound")
        XCTAssertEqual(AudioLinks.title(of: url("https://songs.example/%E2%9C%93%20Tick.wav")), "✓ Tick")
        XCTAssertEqual(AudioLinks.title(of: url("https://songs.example/100%25%20Pure.m4a")), "100% Pure")
        XCTAssertEqual(AudioLinks.title(of: url("https://songs.example/Side%2541.mp3")), "Side%41")
        XCTAssertEqual(AudioLinks.title(of: URL(fileURLWithPath: "/music/Side%41.mp3")), "Side%41")
    }

    func testDetailsNameTheSiteAndTheFile() async throws {
        let link = url("https://www.songs.example/music/Paper%20Lanterns.mp3")
        let details = try await AudioLinks.shared.details(of: link)
        XCTAssertEqual(details.kind, .song)
        XCTAssertEqual(details.site, "songs.example")
        XCTAssertEqual(details.title, "Paper Lanterns")
        XCTAssertEqual(details.link, link.absoluteString)
        do {
            _ = try await AudioLinks.shared.details(of: url("https://www.youtube.com/watch?v=abc"))
            XCTFail("a YouTube link has details")
        } catch AudioLinks.Failure.notAudio {}
    }

    // MARK: Downloads

    /// Half a second of a 440 Hz tone in a WAV file.
    private func tone(frequency: Float = 440) throws -> Data {
        let file = FileManager.default.temporaryDirectory.appending(path: "tone-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22050))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for i in 0 ..< Int(buffer.frameLength) { samples[i] = 0.2 * sin(2 * .pi * frequency * Float(i) / 44100) }
        try autoreleasepool {
            let writer = try AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44100,
                                                                      AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                                                      AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
            try writer.write(from: buffer)
        }
        return try Data(contentsOf: file)
    }

    /// A link on the stubbed site to a file whose name no other test uses.
    private func songLink(_ ext: String = "wav") -> (link: URL, name: String) {
        let name = "Link Test \(UUID().uuidString.prefix(8))"
        return (url("https://songs.example/music/\(name.replacingOccurrences(of: " ", with: "%20")).\(ext)"), name)
    }

    private func filesNamed(_ name: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: Library.folder.path).filter { $0.hasPrefix(name) }.sorted()
    }

    func testDownloadSavesTheSongInTheMuskeyFolderOnce() async throws {
        let audio = try tone()
        SongSiteStub.reply = .init(status: 200, type: "audio/wav", body: audio)
        let (link, name) = songLink()
        let reports = Reports()

        let file = try await AudioLinks.shared.download(link: link, names: nil) { reports.add($0) }
        downloaded.append(file)
        XCTAssertEqual(file.deletingLastPathComponent().standardizedFileURL.path, Library.folder.standardizedFileURL.path)
        XCTAssertEqual(file.lastPathComponent, "\(name).wav")
        XCTAssertEqual(try Data(contentsOf: file), audio)
        XCTAssertEqual(reports.values.first, 0)
        XCTAssertEqual(reports.values.max(), 1)
        XCTAssertTrue(AppModel.shared.library.localSongs.contains { $0.source.path == file.lastPathComponent }, "the library lists the song")

        // The same file downloaded again is kept as it is.
        let again = try await AudioLinks.shared.download(link: link, names: nil) { _ in }
        XCTAssertEqual(again.lastPathComponent, file.lastPathComponent)
        XCTAssertEqual(try filesNamed(name), ["\(name).wav"])
        XCTAssertGreaterThanOrEqual(SongSiteStub.requests, 2)

        // Another file under the same name takes the next free name.
        SongSiteStub.reply = .init(status: 200, type: "audio/wav", body: try tone(frequency: 880))
        let other = try await AudioLinks.shared.download(link: link, names: nil) { _ in }
        downloaded.append(other)
        XCTAssertEqual(other.lastPathComponent, "\(name) 2.wav")
        XCTAssertEqual(try filesNamed(name), ["\(name) 2.wav", "\(name).wav"])
    }

    func testPageInPlaceOfTheFileIsNotAudio() async throws {
        SongSiteStub.reply = .init(status: 200, type: "text/html; charset=utf-8", body: Data("<html><body>Log in</body></html>".utf8))
        let (link, name) = songLink("mp3")
        do {
            downloaded.append(try await AudioLinks.shared.download(link: link, names: nil) { _ in })
            XCTFail("a page was saved as a song")
        } catch AudioLinks.Failure.notAudio {}
        XCTAssertEqual(try filesNamed(name), [])
    }

    func testFileWithoutAudioIsNotAudio() async throws {
        SongSiteStub.reply = .init(status: 200, type: "audio/mpeg", body: Data(repeating: 0x5A, count: 4096))
        let (link, name) = songLink("mp3")
        do {
            downloaded.append(try await AudioLinks.shared.download(link: link, names: nil) { _ in })
            XCTFail("a file without audio was saved as a song")
        } catch AudioLinks.Failure.notAudio {}
        XCTAssertEqual(try filesNamed(name), [])
    }

    func testRefusedDownloadFailsWithTheStatus() async throws {
        SongSiteStub.reply = .init(status: 403, type: "text/plain", body: Data("Forbidden".utf8))
        let (link, name) = songLink("m4a")
        do {
            downloaded.append(try await AudioLinks.shared.download(link: link, names: nil) { _ in })
            XCTFail("a refused download was saved")
        } catch let AudioLinks.Failure.status(code) {
            XCTAssertEqual(code, 403)
        }
        XCTAssertEqual(try filesNamed(name), [])
        XCTAssertEqual(SongsFailure.of(AudioLinks.Failure.status(403)), .downloadFailed)
        XCTAssertEqual(SongsFailure.of(AudioLinks.Failure.notAudio), .noSongs)
        XCTAssertEqual(SongsFailure.of(AudioLinks.Failure.status(403))?.text, "Download failed")
    }

    func testOtherLinksAreNotDownloaded() async {
        do {
            _ = try await AudioLinks.shared.download(link: url("https://www.youtube.com/watch?v=abc"), names: nil) { _ in }
            XCTFail("a YouTube link was downloaded")
        } catch AudioLinks.Failure.notAudio {
        } catch {
            XCTFail("\(error)")
        }
    }
}

/// The progress that a download reported, in order.
private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Double] = []

    var values: [Double] { lock.withLock { list } }
    func add(_ value: Double) { lock.withLock { list.append(value) } }
}
