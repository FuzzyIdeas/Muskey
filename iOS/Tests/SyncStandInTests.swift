@testable import Muskey
import XCTest

/// Two paired Macs with one library: the sync runs with the picked Mac while it answers, and with the other one while it
/// doesn't. The Macs are stubs that list the same songs as the iPhone's folder, so no file is copied.
@MainActor
final class SyncStandInTests: XCTestCase {
    private let link = MacLink.shared
    private var session: URLSession!
    private var state: Data?
    private var song: URL!

    override func setUp() async throws {
        session = link.session
        state = try? Data(contentsOf: SyncState.url)
        try? FileManager.default.removeItem(at: SyncState.url)
        try FileManager.default.createDirectory(at: Library.folder, withIntermediateDirectories: true)
        song = Library.folder.appendingPathComponent("Stand-in \(UUID().uuidString)")
        // Macs that don't name their library are told to share it by their songs, from ten songs up.
        try FileManager.default.createDirectory(at: song, withIntermediateDirectories: true)
        for number in 1 ... 12 { try Data("stand-in \(number)".utf8).write(to: song.appendingPathComponent("\(number).m4a")) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StandInMac.self]
        link.session = URLSession(configuration: configuration)
        StandInMac.reset()
        StandInMac.files = try XCTUnwrap(LocalFolder.scan(Library.folder, known: [:])).files
    }

    override func tearDown() async throws {
        link.setSyncMac(nil)
        for mac in link.macs where mac.id.hasPrefix("stub-") { link.forget(mac) }
        link.session = session
        try? FileManager.default.removeItem(at: song)
        if let state { try? state.write(to: SyncState.url) } else { try? FileManager.default.removeItem(at: SyncState.url) }
    }

    private func pair(_ name: String, _ address: String) async throws -> MacInfo {
        let key = String(repeating: "a", count: 32)
        return try await link.pair(with: XCTUnwrap(URL(string: "http://\(address):25471/pair/\(key)?id=stub-\(name)&name=\(name)&addr=\(address)")))
    }

    /// Runs a sync of its own, after any that a pairing or a pick started, and gives the Mac that listed its folder.
    private func syncedWith() async throws -> String? {
        if link.syncing { try? await link.sync(manual: true) }
        StandInMac.listed = []
        try await link.sync(manual: true)
        return StandInMac.listed.last
    }

    func testAnotherMacWithTheLibraryStandsInWhileThePickedOneIsAway() async throws {
        let studio = try await pair("studio", StandInMac.studio)
        _ = try await pair("laptop", StandInMac.laptop)
        link.setSyncMac(studio)
        var mac = try await syncedWith()
        XCTAssertEqual(mac, StandInMac.studio)
        XCTAssertFalse(link.syncStandsIn)

        StandInMac.away = [StandInMac.studio]
        mac = try await syncedWith()
        XCTAssertEqual(mac, StandInMac.laptop)
        XCTAssertEqual(link.syncMac?.id, studio.id, "the picked Mac stays picked")
        XCTAssertTrue(link.syncStandsIn)

        StandInMac.away = []
        mac = try await syncedWith()
        XCTAssertEqual(mac, StandInMac.studio)
        XCTAssertFalse(link.syncStandsIn)
    }

    func testAMacWithAnotherLibraryNeverStandsIn() async throws {
        StandInMac.libraries[StandInMac.laptop] = "the-library-of-laptop"
        let studio = try await pair("studio", StandInMac.studio)
        _ = try await pair("laptop", StandInMac.laptop)
        link.setSyncMac(studio)
        _ = try await syncedWith()
        StandInMac.away = [StandInMac.studio]
        do {
            _ = try await syncedWith()
            XCTFail("the sync has no Mac")
        } catch {}
        XCTAssertFalse(StandInMac.listed.contains(StandInMac.laptop))
        XCTAssertFalse(link.syncStandsIn)
    }

    func testAMacWithTheIDAndOtherSongsDoesNotStandIn() async throws {
        let studio = try await pair("studio", StandInMac.studio)
        _ = try await pair("laptop", StandInMac.laptop)
        link.setSyncMac(studio)
        _ = try await syncedWith()
        StandInMac.away = [StandInMac.studio]
        StandInMac.emptied = [StandInMac.laptop]
        do {
            _ = try await syncedWith()
            XCTFail("the sync has no Mac")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: song.appendingPathComponent("12.m4a").path))
        XCTAssertFalse(link.syncStandsIn)
    }

    func testPickingTheOtherMacFindsOutThatBothHoldOneLibrary() async throws {
        // studio's Muskey is too old to name its library.
        StandInMac.libraries[StandInMac.studio] = nil
        let studio = try await pair("studio", StandInMac.studio)
        let laptop = try await pair("laptop", StandInMac.laptop)
        link.setSyncMac(studio)
        _ = try await syncedWith()
        XCTAssertFalse(link.sharesLibrary(studio, with: laptop))
        StandInMac.away = [StandInMac.studio]
        link.setSyncMac(laptop)
        _ = try await syncedWith()
        XCTAssertTrue(link.sharesLibrary(studio, with: laptop))
        StandInMac.away = [StandInMac.laptop]
        let mac = try await syncedWith()
        XCTAssertEqual(mac, StandInMac.studio)
    }
}

/// Two Macs, by their addresses.
private final class StandInMac: URLProtocol {
    static let studio = "192.168.77.1", laptop = "192.168.77.2"
    nonisolated(unsafe) static var away: Set<String> = []
    nonisolated(unsafe) static var emptied: Set<String> = []
    nonisolated(unsafe) static var libraries: [String: String] = [:]
    nonisolated(unsafe) static var files: [SyncEntry] = []
    nonisolated(unsafe) static var listed: [String] = []

    static func reset() {
        away = []
        emptied = []
        listed = []
        libraries = [studio: "one-library", laptop: "one-library"]
    }

    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        guard !Self.away.contains(host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let name = host == Self.studio ? "studio" : "laptop"
        var status = 200, body = Data("{}".utf8)
        switch request.url?.path {
        case "/api/hello":
            body = try! JSONEncoder().encode(MacWire.Hello(id: "stub-\(name)", name: name, addresses: [host], https: false, syncFolder: "Music",
                                                           syncLibrary: Self.libraries[host]))
        case "/api/sync":
            Self.listed.append(host)
            body = try! JSONEncoder().encode(MacWire.SyncListing(name: "Music", id: "folder", files: Self.emptied.contains(host) ? [] : Self.files,
                                                                 tombstones: [], library: Self.libraries[host]))
        default:
            status = 404
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
