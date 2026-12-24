@testable import Muskey
import XCTest

/// The Mac's WebSync, compiled into the tests from the Mac's sources, logs under this subsystem.
let LOG_SUBSYSTEM = "com.lowtechguys.Muskey.tests"

// MARK: Planner

final class SyncGuardTests: XCTestCase {
    private func entry(_ path: String, _ hash: String) -> SyncEntry { SyncEntry(path: path, size: 10, modified: 0, hash: hash) }
    private func tomb(_ path: String, _ hash: String? = nil) -> SyncTombstone { SyncTombstone(path: path, deleted: 1000, hash: hash) }

    private func plan(local: [SyncEntry], remote: [SyncEntry], localTombs: [SyncTombstone] = [], remoteTombs: [SyncTombstone] = [],
                      base: [String: String] = [:], held: [String] = []) -> [SyncAction] {
        SyncPlanner.plan(local: local, remote: remote, localTombstones: localTombs, remoteTombstones: remoteTombs, base: base, macName: "Studio Mac",
                         held: held)
    }

    func testHeldPathsAreLeftAlone() {
        let base = ["Locked/a.mp3": "1", "b.mp3": "2"]
        // The Mac couldn't read a folder: its files aren't listed, and no tombstone comes with them.
        XCTAssertEqual(plan(local: [entry("Locked/a.mp3", "1"), entry("b.mp3", "2")], remote: [entry("b.mp3", "2")], base: base, held: ["Locked"]), [])
        // A held file that the other side removed stays too.
        XCTAssertEqual(plan(local: [entry("Locked/a.mp3", "1")], remote: [], remoteTombs: [tomb("Locked/a.mp3")], base: base, held: ["Locked/a.mp3"]), [])
        XCTAssertTrue(SyncHeld(["A/B"]).holds("A/B/c.mp3"))
        XCTAssertFalse(SyncHeld(["A/B"]).holds("A/Bc.mp3"))
    }

    func testNamesThatDifferOnlyByCase() {
        // Two files on the iPhone are one file on the Mac's disk: neither goes up, so neither replaces the other.
        XCTAssertEqual(plan(local: [entry("song.mp3", "1"), entry("Song.mp3", "2")], remote: []), [])
        // The one that the Mac has under the same name still syncs.
        XCTAssertEqual(plan(local: [entry("song.mp3", "1"), entry("Song.mp3", "2")], remote: [entry("Song.mp3", "3")], base: ["Song.mp3": "3"]),
                       [.upload("Song.mp3")])
        // A rename that changes only the case on one side touches neither file.
        XCTAssertEqual(plan(local: [entry("song.mp3", "1")], remote: [entry("Song.mp3", "1")], remoteTombs: [tomb("song.mp3")], base: ["song.mp3": "1"]), [])
    }

    func testAccentsWrittenTwoWaysAreOneName() {
        let composed = "Caf\u{00E9}.mp3", decomposed = "Cafe\u{0301}.mp3"
        XCTAssertEqual(plan(local: [entry(composed, "1")], remote: [entry(decomposed, "1")]), [])
        XCTAssertEqual(plan(local: [entry(composed, "1")], remote: [entry(decomposed, "2")], base: [decomposed: "1"]), [.download(composed)])
    }

    func testConflictNameAvoidsNamesTakenByCase() {
        XCTAssertEqual(SyncPlanner.conflictName("a.mp3", macName: "Studio Mac", taken: ["A (STUDIO MAC).mp3"]), "a (Studio Mac 2).mp3")
        let actions = plan(local: [entry("a.mp3", "x"), entry("A (studio mac).mp3", "z")], remote: [entry("a.mp3", "y")])
        XCTAssertTrue(actions.contains(.conflict("a.mp3", keptAs: "a (Studio Mac 2).mp3")), "\(actions)")
        // A name that would pass 255 bytes gives up the end of its stem.
        let long = String(repeating: "ş", count: 120) + ".mp3"
        let name = SyncPlanner.conflictName(long, macName: "Studio Mac", taken: [])
        XCTAssertLessThanOrEqual(name.utf8.count, 255)
        XCTAssertTrue(name.hasSuffix(" (Studio Mac).mp3"))
    }

    func testTombstonesSkipHeldFiles() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        let previous = ["Locked/a.mp3": entry("Locked/a.mp3", "1"), "b.mp3": entry("b.mp3", "2")]
        let tombs = SyncPlanner.tombstones(previous: previous, current: [], held: ["Locked"], tombstones: [:], now: now)
        XCTAssertEqual(Set(tombs.keys), ["b.mp3"])
    }

    func testStopsBeforeRemovingEverythingForAnEmptySide() {
        let files = (1 ... 2).map { entry("\($0).mp3", "\($0)") }
        let base = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.hash) })
        // The Mac lists nothing and has tombstones for both files: even two files stop the sync.
        let actions = plan(local: files, remote: [], remoteTombs: files.map { tomb($0.path) }, base: base)
        XCTAssertEqual(actions.count, 2)
        XCTAssertEqual(SyncPlanner.stop(actions, localCount: 2, remoteCount: 0), SyncStop(onIPhone: ["1.mp3", "2.mp3"], onMac: []))
        // The iPhone's folder is empty: the same for the Mac's files.
        let remote = plan(local: [], remote: files, localTombs: files.map { tomb($0.path) }, base: base)
        XCTAssertEqual(SyncPlanner.stop(remote, localCount: 0, remoteCount: 2), SyncStop(onIPhone: [], onMac: ["1.mp3", "2.mp3"]))
    }

    func testStopsBeforeRemovingAShareOfTheFiles() {
        let removals = (1 ... 30).map { SyncAction.deleteLocal("\($0).mp3") }
        XCTAssertNotNil(SyncPlanner.stop(removals, localCount: 100, remoteCount: 70))
        // An album out of a big library goes through.
        XCTAssertNil(SyncPlanner.stop(Array(removals.prefix(12)), localCount: 1000, remoteCount: 988))
        // So do one or two files.
        XCTAssertNil(SyncPlanner.stop(Array(removals.prefix(2)), localCount: 5, remoteCount: 3))
        XCTAssertNotNil(SyncPlanner.stop(Array(removals.prefix(3)), localCount: 5, remoteCount: 2))
        let stop = SyncStop(onIPhone: ["a", "b"], onMac: ["c"])
        XCTAssertTrue(stop.covers(SyncStop(onIPhone: ["a"], onMac: ["c"])))
        XCTAssertFalse(stop.covers(SyncStop(onIPhone: ["a", "d"], onMac: [])))
    }
}

// MARK: The iPhone's folder

final class LocalFolderTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("localfolder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for path in (FileManager.default.subpaths(atPath: root.path) ?? []) { chmod(root.appendingPathComponent(path).path, 0o755) }
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func write(_ path: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func testScanLeavesOutHiddenTrashAndInbox() throws {
        try write("a.mp3", "a")
        try write(".Trash/old.mp3", "old")
        try write(".muskey-sync-1234", "part")
        try write("Inbox/opened.mp3", "opened")
        let listing = try XCTUnwrap(LocalFolder.scan(root, known: [:]))
        XCTAssertEqual(listing.files.map(\.path), ["a.mp3"])
    }

    func testUnreadableFilesAndFoldersAreHeld() throws {
        try write("a.mp3", "a")
        let locked = try write("Locked/b.mp3", "b")
        try write("c.mp3", "c")
        chmod(root.appendingPathComponent("c.mp3").path, 0)
        chmod(locked.deletingLastPathComponent().path, 0)
        let listing = try XCTUnwrap(LocalFolder.scan(root, known: [:]))
        XCTAssertEqual(listing.files.map(\.path), ["a.mp3"])
        XCTAssertTrue(SyncHeld(listing.held).holds("c.mp3"))
        XCTAssertTrue(SyncHeld(listing.held).holds("Locked/b.mp3"))
    }

    func testAFolderThatIsGoneListsAsNothingRatherThanEmpty() {
        XCTAssertNil(LocalFolder.scan(root.appendingPathComponent("missing"), known: [:]))
    }

    func testAChangeThatKeepsTheSizeAndTheDateIsSeen() throws {
        let file = try write("a.mp3", "aaaa")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let first = try XCTUnwrap(LocalFolder.scan(root, known: [:])).files[0]
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("bbbb".utf8))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let second = try XCTUnwrap(LocalFolder.scan(root, known: ["a.mp3": first])).files[0]
        XCTAssertEqual(second.size, first.size)
        XCTAssertEqual(second.modified, first.modified)
        XCTAssertNotEqual(second.hash, first.hash)
        // Unchanged, the hash of the last listing is kept.
        XCTAssertEqual(try XCTUnwrap(LocalFolder.scan(root, known: ["a.mp3": second])).files[0], second)
    }

    func testPathsWithLinksNeverResolve() throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Link"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.mp3"), withDestinationURL: outside.appendingPathComponent("x.mp3"))
        XCTAssertNil(LocalFolder.resolve("Link/a.mp3", in: root))
        XCTAssertNil(LocalFolder.resolve("link.mp3", in: root))
        XCTAssertNil(LocalFolder.resolve("a\0.mp3", in: root))
        XCTAssertNil(LocalFolder.resolve(String(repeating: "a", count: 256), in: root))
        XCTAssertNotNil(LocalFolder.resolve("~/a.mp3", in: root))
        XCTAssertEqual(LocalFolder.resolve("~/a.mp3", in: root)?.path, root.appendingPathComponent("~/a.mp3").path)
    }

    func testPlaceChecksTheDownloadAndKeepsTheOldFile() throws {
        let target = try write("a.mp3", "old")
        let bin = root.appendingPathComponent(".Bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let recycle: (URL) throws -> URL? = { url in
            let moved = bin.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: moved)
            return moved
        }
        func download(_ text: String) throws -> URL {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data(text.utf8).write(to: url)
            return url
        }
        let new = try download("new!")
        let newHash = try XCTUnwrap(ContentHash.of(new))
        let oldHash = try XCTUnwrap(ContentHash.of(target))
        // Arrived in part.
        XCTAssertThrowsError(try LocalFolder.place(try download("ne"), at: target, size: 4, hash: newHash, modified: 0, replacing: oldHash, recycle: recycle))
        // The file at the target changed since the listing.
        XCTAssertThrowsError(try LocalFolder.place(new, at: target, size: 4, hash: newHash, modified: 0, replacing: "other", recycle: recycle))
        // A file is there that the listing didn't see.
        XCTAssertThrowsError(try LocalFolder.place(new, at: target, size: 4, hash: newHash, modified: 0, replacing: nil, recycle: recycle))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "old")
        // A folder in its place.
        try write("Folder.mp3/inside.mp3", "inside")
        XCTAssertThrowsError(try LocalFolder.place(new, at: root.appendingPathComponent("Folder.mp3"), size: 4, hash: newHash, modified: 0, replacing: nil,
                                                   recycle: recycle))
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Folder.mp3/inside.mp3"), encoding: .utf8), "inside")
        // The right one.
        try LocalFolder.place(new, at: target, size: 4, hash: newHash, modified: 1_000_000, replacing: oldHash, recycle: recycle)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "new!")
        let kept = try FileManager.default.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil).map { try String(contentsOf: $0, encoding: .utf8) }
        XCTAssertEqual(kept, ["old"])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".muskey-sync") })
    }

    func testTrashIsEmptiedOfItemsOlderThanThirtyDays() throws {
        let trash = root.appendingPathComponent(".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let song = try write("old.mp3", "old")
        // A song last changed long ago counts from the move into the Trash, not from its own date.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -400 * 24 * 3600)], ofItemAtPath: song.path)
        try FileManager.default.moveItem(at: song, to: trash.appendingPathComponent("old.mp3"))

        XCTAssertEqual(LocalFolder.emptyTrash(trash, now: Date(timeIntervalSinceNow: 29 * 24 * 3600)), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent("old.mp3").path))
        XCTAssertEqual(LocalFolder.emptyTrash(trash, now: Date(timeIntervalSinceNow: 31 * 24 * 3600)), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: trash.appendingPathComponent("old.mp3").path))
        XCTAssertEqual(LocalFolder.emptyTrash(root.appendingPathComponent("no such folder")), 0)
    }

    func testRecycleOnTheIPhoneKeepsTheFile() throws {
        let file = try write("a.mp3", "a")
        // In the app's container the Trash is the Muskey folder's own, which the Files app shows in Recently Deleted.
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let inDocuments = documents.appendingPathComponent("recycle-\(UUID().uuidString).mp3")
        try FileManager.default.moveItem(at: file, to: inDocuments)
        let moved = try XCTUnwrap(try LocalFolder.recycle(inDocuments))
        defer { try? FileManager.default.removeItem(at: moved) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: inDocuments.path))
        XCTAssertEqual(try String(contentsOf: moved, encoding: .utf8), "a")
        XCTAssertTrue(moved.path.contains("/.Trash/"))
    }
}

// MARK: Both sides

/// The Mac's side of a sync, answered by the Mac's own WebSync on a temporary folder instead of over the network. A
/// test can make any request fail before or after the Mac acts on it, or send half a file.
@MainActor
final class LoopbackRemote: SyncRemote {
    enum Kind { case list, download, upload, delete, move, clone, downloadTail, uploadTail }
    enum Fault { case before, after, truncated }

    var now: () -> Date = { Date() }
    /// Runs before each request, where a test changes the folders as a person would while a sync runs.
    var before: ((Kind) -> Void)?
    var fault: ((Kind) -> Fault?)?
    /// A Mac from before clones and tails: its listing has no features and no prefix identities.
    var oldMac = false
    /// The requests of each kind, and the bytes of files that crossed the network either way.
    var counts: [Kind: Int] = [:]
    var bytes: Int64 = 0
    let uploads: URL

    init(uploads: URL) { self.uploads = uploads }

    private func start(_ kind: Kind) throws -> Fault? {
        counts[kind, default: 0] += 1
        before?(kind)
        let fault = fault?(kind)
        if fault == .before { throw URLError(.networkConnectionLost) }
        return fault
    }

    func list() async throws -> MacWire.SyncListing {
        if try start(.list) != nil { throw URLError(.timedOut) }
        let listing = try WebSync.list(now: now())
        var decoded = try JSONDecoder().decode(MacWire.SyncListing.self, from: JSONEncoder().encode(listing))
        if oldMac {
            decoded.features = nil
            for k in decoded.files.indices {
                decoded.files[k].prefix = nil
                decoded.files[k].prefixHash = nil
            }
        }
        return decoded
    }

    func download(_ path: String, to destination: URL) async throws {
        let fault = try start(.download)
        guard let url = WebSync.resolve(path), FileManager.default.fileExists(atPath: url.path) else { throw URLError(.fileDoesNotExist) }
        var data = try Data(contentsOf: url)
        // A transfer that the sync's cancel cut short, with half of the file written.
        if Task.isCancelled {
            try data.prefix(data.count / 2).write(to: destination)
            throw URLError(.cancelled)
        }
        // A transfer cut short that the network didn't notice.
        if fault == .truncated { data = data.prefix(data.count / 2) }
        bytes += Int64(data.count)
        try data.write(to: destination)
        if fault == .after { throw URLError(.networkConnectionLost) }
    }

    func downloadTail(_ path: String, from offset: Int64, to destination: URL) async throws -> Bool {
        let fault = try start(.downloadTail)
        guard let url = WebSync.resolve(path), FileManager.default.fileExists(atPath: url.path) else { throw URLError(.fileDoesNotExist) }
        var data = try Data(contentsOf: url)
        guard offset < data.count else { throw URLError(.badServerResponse) }
        data = data.suffix(from: Int(offset))
        if fault == .truncated { data = data.prefix(data.count / 2) }
        bytes += Int64(data.count)
        try data.write(to: destination)
        if fault == .after { throw URLError(.networkConnectionLost) }
        return true
    }

    func clone(_ path: String, modified: Double, hash: String, replaces: String?, born: Double?) async throws {
        let fault = try start(.clone)
        // An old Mac answers 404 to a route that it doesn't know.
        if oldMac { throw URLError(.badServerResponse) }
        _ = try WebSync.receiveClone(hash: hash, at: path, modified: modified, replaces: replaces ?? "none", born: born)
        if fault == .after { throw URLError(.networkConnectionLost) }
    }

    func uploadTail(_ path: String, from file: URL, prefix: Int64, prefixHash: String, modified: Double, hash: String, replaces: String?, born: Double?) async throws {
        let fault = try start(.uploadTail)
        let folder = uploads.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let body = folder.appendingPathComponent("sync-upload")
        try FileClone.copyTail(of: file, from: prefix, to: body)
        if fault == .truncated {
            let handle = try FileHandle(forWritingTo: body)
            try handle.truncate(atOffset: try handle.seekToEnd() / 2)
            try handle.close()
        }
        bytes += Int64((try? body.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        // An old Mac takes the end for the whole file, which doesn't have the hash.
        if oldMac {
            _ = try WebSync.receive(body, at: path, modified: modified, hash: hash, replaces: replaces ?? "none", born: born)
        } else {
            _ = try WebSync.receiveTail(body, prefix: prefix, prefixHash: prefixHash, at: path, modified: modified, hash: hash,
                                        replaces: replaces ?? "none", born: born)
        }
        if fault == .after { throw URLError(.networkConnectionLost) }
    }

    func upload(_ path: String, from file: URL, modified: Double, hash: String, replaces: String?, born: Double?) async throws {
        let fault = try start(.upload)
        let folder = uploads.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let body = folder.appendingPathComponent("sync-upload")
        var data = try Data(contentsOf: file)
        if fault == .truncated { data = data.prefix(data.count / 2) }
        bytes += Int64(data.count)
        try data.write(to: body)
        _ = try WebSync.receive(body, at: path, modified: modified, hash: hash, replaces: replaces, born: born)
        if fault == .after { throw URLError(.networkConnectionLost) }
    }

    func delete(_ path: String, hash: String) async throws {
        let fault = try start(.delete)
        try WebSync.delete(path, hash: hash)
        if fault == .after { throw URLError(.networkConnectionLost) }
    }

    func move(_ path: String, to: String, hash: String) async throws {
        let fault = try start(.move)
        _ = try WebSync.move(path, to: to, hash: hash)
        if fault == .after { throw URLError(.networkConnectionLost) }
    }

    func moveAfterTagEdit(_ path: String, to: String, hash: String) async throws {
        let fault = try start(.move)
        _ = try WebSync.move(path, to: to, hash: hash, record: true)
        if fault == .after { throw URLError(.networkConnectionLost) }
    }
}

/// An iPhone folder and a Mac folder in a temporary folder, each with a Trash of its own, synced through the Mac's
/// WebSync.
@MainActor
final class SyncWorld {
    let base: URL
    let phone: URL
    var mac: URL
    let phoneTrash: URL
    let macTrash: URL
    var state = SyncState()
    /// The iPhone's moves after tag edits, in place of the app's journal.
    var moves: [SyncMove] = []
    let remote: LoopbackRemote
    var phoneNow = Date(timeIntervalSince1970: 2_000_000_000)

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("syncworld-\(UUID().uuidString)")
        phone = base.appendingPathComponent("iPhone/Muskey")
        mac = base.appendingPathComponent("Mac/Music")
        phoneTrash = base.appendingPathComponent("iPhone Trash")
        macTrash = base.appendingPathComponent("Mac Trash")
        for folder in [phone, mac, phoneTrash, macTrash] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        remote = LoopbackRemote(uploads: base.appendingPathComponent("Uploads"))
        WebSync.testFolder = mac
        WebSync.testStateFile = base.appendingPathComponent("mac-sync.json")
        let macTrash = macTrash
        WebSync.moveToTrash = { url in
            let moved = macTrash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: moved)
            return moved
        }
    }

    func cleanUp() {
        WebSync.testFolder = nil
        WebSync.testStateFile = nil
        try? FileManager.default.removeItem(at: base)
    }

    @discardableResult
    func sync(_ answer: SyncAnswer? = nil, progress: ((SyncProgress) -> Void)? = nil) async throws -> SyncReport {
        let trash = phoneTrash
        var state = state
        defer { self.state = state }
        return try await SyncRun.run(root: phone, remote: remote, state: &state, macID: "mac", macName: "Studio Mac", answer: answer, now: phoneNow,
                                     moves: moves, recycle: { url in
                                         let moved = trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
                                         try FileManager.default.moveItem(at: url, to: moved)
                                         return moved
                                     }, progress: progress)
    }

    func write(_ side: URL, _ path: String, _ text: String) {
        let url = side.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
    }

    /// The files of a folder by path, without hidden ones unless `hidden`.
    func contents(_ folder: URL, hidden: Bool = false) -> [String: String] {
        var result: [String: String] = [:]
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? [] {
            if !hidden, path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            let url = folder.appendingPathComponent(path)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue,
                  let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8)
            else { continue }
            result[path] = text
        }
        return result
    }
}

@MainActor
final class FolderSyncTests: XCTestCase {
    private var world: SyncWorld!

    override func setUp() async throws {
        world = try SyncWorld()
    }

    override func tearDown() async throws {
        world.cleanUp()
    }

    func testTwoWaySync() async throws {
        world.write(world.phone, "Phone.mp3", "phone")
        world.write(world.mac, "Album/Mac.mp3", "mac")
        let report = try await world.sync()
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(world.contents(world.phone), ["Phone.mp3": "phone", "Album/Mac.mp3": "mac"])
        XCTAssertEqual(world.contents(world.mac), world.contents(world.phone))
        // Changed on one side, then removed on the other.
        world.write(world.mac, "Phone.mp3", "phone 2")
        try await world.sync()
        XCTAssertEqual(world.contents(world.phone)["Phone.mp3"], "phone 2")
        XCTAssertEqual(world.contents(world.phoneTrash).values.sorted(), ["phone"])
        try FileManager.default.removeItem(at: world.phone.appendingPathComponent("Album/Mac.mp3"))
        try await world.sync()
        XCTAssertNil(world.contents(world.mac)["Album/Mac.mp3"])
        XCTAssertEqual(world.contents(world.macTrash).values.sorted(), ["mac"])
    }

    func testARecordingOfTheMacReachesTheIPhoneWithoutReplacingAFile() async throws {
        let recording = world.base.appendingPathComponent("Recording 2026-12-15 20.41.03.m4a")
        try Data("take one".utf8).write(to: recording)
        // Another file under the recording's name stays, and the copy gets a number after the name.
        world.write(world.mac, "Recordings/Recording 2026-12-15 20.41.03.m4a", "another take")
        let copy = try XCTUnwrap(WebSync.addRecording(recording))
        XCTAssertEqual(copy.lastPathComponent, "Recording 2026-12-15 20.41.03 2.m4a")
        // The same recording a second time is left as it is.
        XCTAssertEqual(try WebSync.addRecording(recording)?.lastPathComponent, copy.lastPathComponent)
        XCTAssertEqual(world.contents(world.mac, hidden: true).count, 2)
        let changed = expectation(forNotification: SyncRun.recordingsChanged, object: nil)
        let report = try await world.sync()
        await fulfillment(of: [changed], timeout: 1)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(world.contents(world.phone), ["Recordings/Recording 2026-12-15 20.41.03.m4a": "another take",
                                                     "Recordings/Recording 2026-12-15 20.41.03 2.m4a": "take one"])
    }

    func testARecordingOfTheMacReachesTheIPhoneFromTheRecordingsFolderOutsideTheMusicFolder() async throws {
        let recordings = world.base.appendingPathComponent("Mac/Audio/Recordings")
        WebSync.testRecordingsFolder = recordings
        defer { WebSync.testRecordingsFolder = nil }
        let recording = world.base.appendingPathComponent("Recording 2026-12-15 21.02.44.m4a")
        try Data("take two".utf8).write(to: recording)
        let copy = try XCTUnwrap(WebSync.addRecording(recording))
        XCTAssertEqual(copy.deletingLastPathComponent().standardizedFileURL.path, recordings.standardizedFileURL.path)
        XCTAssertTrue(world.contents(world.mac).isEmpty)
        try await world.sync()
        XCTAssertEqual(world.contents(world.phone), ["Recordings/Recording 2026-12-15 21.02.44.m4a": "take two"])
    }

    func testAnEmptyMacFolderStopsTheSync() async throws {
        for i in 1 ... 10 { world.write(world.mac, "\(i).mp3", "song \(i)") }
        try await world.sync()
        XCTAssertEqual(world.contents(world.phone).count, 10)
        // The folder is empty, as one whose disk is gone with an empty folder left at its path.
        let away = world.base.appendingPathComponent("Away")
        try FileManager.default.moveItem(at: world.mac, to: away)
        try FileManager.default.createDirectory(at: world.mac, withIntermediateDirectories: true)
        let report = try await world.sync()
        XCTAssertEqual(report.stop?.onIPhone.count, 10)
        XCTAssertTrue(report.actions.isEmpty)
        XCTAssertEqual(world.contents(world.phone).count, 10, "nothing removed on the iPhone")
        XCTAssertEqual(world.contents(world.mac).count, 0, "nothing sent to the empty folder")
        // The disk comes back: the files are there again and the sync goes on.
        try FileManager.default.removeItem(at: world.mac)
        try FileManager.default.moveItem(at: away, to: world.mac)
        let back = try await world.sync()
        XCTAssertNil(back.stop)
        XCTAssertEqual(world.contents(world.phone).count, 10)
    }

    func testRemoveAnswerRemovesAndKeepAnswerCopiesBack() async throws {
        for i in 1 ... 10 { world.write(world.mac, "\(i).mp3", "song \(i)") }
        try await world.sync()
        for i in 1 ... 6 { try FileManager.default.removeItem(at: world.mac.appendingPathComponent("\(i).mp3")) }
        let stopped = try await world.sync()
        let stop = try XCTUnwrap(stopped.stop)
        XCTAssertEqual(stop.onIPhone.count, 6)
        // Keep Files: the iPhone's copies go back to the Mac.
        let kept = try await world.sync(.keep(stop))
        XCTAssertNil(kept.stop)
        XCTAssertEqual(world.contents(world.mac).count, 10)
        XCTAssertEqual(world.contents(world.phone).count, 10)
        // Removed again, and this time Delete Files: the iPhone's copies go to its Trash.
        for i in 1 ... 6 { try FileManager.default.removeItem(at: world.mac.appendingPathComponent("\(i).mp3")) }
        let againReport = try await world.sync()
        let again = try XCTUnwrap(againReport.stop)
        let removed = try await world.sync(.remove(again))
        XCTAssertNil(removed.stop)
        XCTAssertEqual(world.contents(world.phone).count, 4)
        XCTAssertEqual(world.contents(world.phoneTrash).count, 6)
    }

    func testAnAnswerDoesNotCoverOtherFiles() async throws {
        for i in 1 ... 10 { world.write(world.mac, "\(i).mp3", "song \(i)") }
        try await world.sync()
        for i in 1 ... 5 { try FileManager.default.removeItem(at: world.mac.appendingPathComponent("\(i).mp3")) }
        let stopReport = try await world.sync()
        let stop = try XCTUnwrap(stopReport.stop)
        // More files go before the answer comes: the answer covers only the files it was given for.
        for i in 6 ... 8 { try FileManager.default.removeItem(at: world.mac.appendingPathComponent("\(i).mp3")) }
        let report = try await world.sync(.remove(stop))
        XCTAssertEqual(report.stop?.onIPhone.count, 8)
        XCTAssertEqual(world.contents(world.phone).count, 10)
    }

    func testAnEmptiedIPhoneFolderStopsTheSync() async throws {
        for i in 1 ... 10 { world.write(world.phone, "\(i).mp3", "song \(i)") }
        try await world.sync()
        XCTAssertEqual(world.contents(world.mac).count, 10)
        // A restore that brought the state back without the songs.
        for i in 1 ... 10 { try FileManager.default.removeItem(at: world.phone.appendingPathComponent("\(i).mp3")) }
        let report = try await world.sync()
        XCTAssertEqual(report.stop?.onMac.count, 10)
        XCTAssertEqual(world.contents(world.mac).count, 10, "nothing removed on the Mac")
        // Keep Files brings them back.
        let stop = try XCTUnwrap(report.stop)
        try await world.sync(.keep(stop))
        XCTAssertEqual(world.contents(world.phone).count, 10)
    }

    func testAFolderThatCantBeReadChangesNothing() async throws {
        for i in 1 ... 3 { world.write(world.mac, "\(i).mp3", "song \(i)") }
        try await world.sync()
        chmod(world.mac.path, 0)
        defer { chmod(world.mac.path, 0o755) }
        do {
            try await world.sync()
            XCTFail("a sync with an unreadable Mac folder went on")
        } catch {}
        XCTAssertEqual(world.contents(world.phone).count, 3)
        chmod(world.mac.path, 0o755)
        // A subfolder that can't be read is held on the Mac: no tombstones, nothing removed on the iPhone.
        for i in 1 ... 3 { world.write(world.mac, "Locked/\(i).mp3", "locked \(i)") }
        try await world.sync()
        chmod(world.mac.appendingPathComponent("Locked").path, 0)
        defer { chmod(world.mac.appendingPathComponent("Locked").path, 0o755) }
        let report = try await world.sync()
        XCTAssertNil(report.stop)
        XCTAssertTrue(report.actions.isEmpty)
        XCTAssertEqual(world.contents(world.phone).count, 6)
    }

    func testTheIPhoneFolderGoneChangesNothing() async throws {
        world.write(world.mac, "a.mp3", "a")
        try await world.sync()
        try FileManager.default.removeItem(at: world.phone)
        do {
            try await world.sync()
            XCTFail("a sync without the iPhone's folder went on")
        } catch {}
        XCTAssertEqual(world.contents(world.mac), ["a.mp3": "a"])
    }

    func testAnotherFolderWithTheSameNameIsNotTheSameFolder() async throws {
        world.write(world.phone, "a.mp3", "a")
        world.write(world.phone, "b.mp3", "b")
        try await world.sync()
        // The setting points at another folder named Music, with another version of a.mp3.
        let other = world.base.appendingPathComponent("Other/Music")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        world.write(other, "a.mp3", "other a")
        WebSync.testFolder = other
        world.mac = other
        let report = try await world.sync()
        XCTAssertTrue(report.failures.isEmpty)
        // Neither a.mp3 replaces the other: both are kept.
        let phone = world.contents(world.phone)
        XCTAssertEqual(Set(phone.values), ["a", "b", "other a"])
        XCTAssertEqual(world.contents(other), phone)
    }

    func testFilesThatChangeDuringTheSyncAreLeftAlone() async throws {
        world.write(world.phone, "up.mp3", "up")
        world.write(world.mac, "down.mp3", "down")
        try await world.sync()
        world.write(world.phone, "up.mp3", "up 2")
        world.write(world.mac, "down.mp3", "down 2")
        // While the sync runs, the Mac's up.mp3 and the iPhone's down.mp3 change too.
        world.remote.before = { [world] kind in
            guard let world, kind == .upload || kind == .download else { return }
            world.write(world.mac, "up.mp3", "up on the Mac")
            world.write(world.phone, "down.mp3", "down on the iPhone")
        }
        let report = try await world.sync()
        world.remote.before = nil
        XCTAssertEqual(report.failures.count, 2)
        XCTAssertEqual(world.contents(world.mac)["up.mp3"], "up on the Mac")
        XCTAssertEqual(world.contents(world.phone)["down.mp3"], "down on the iPhone")
        // The next sync sees both changes and keeps both copies of each.
        try await world.sync()
        let all = Set(world.contents(world.phone).values)
        XCTAssertTrue(all.isSuperset(of: ["up 2", "up on the Mac", "down 2", "down on the iPhone"]))
        XCTAssertEqual(world.contents(world.mac), world.contents(world.phone))
    }

    func testTruncatedTransfersNeverLandUnderTheRealName() async throws {
        world.write(world.phone, "up.mp3", "a song from the iPhone")
        world.write(world.mac, "down.mp3", "a song from the Mac")
        world.remote.fault = { kind in kind == .upload || kind == .download ? .truncated : nil }
        let report = try await world.sync()
        world.remote.fault = nil
        XCTAssertEqual(report.failures.count, 2)
        XCTAssertNil(world.contents(world.mac)["up.mp3"])
        XCTAssertNil(world.contents(world.phone)["down.mp3"])
        XCTAssertEqual(world.state.bases.values.first?["up.mp3"], nil, "no base for a file that didn't arrive")
        try await world.sync()
        XCTAssertEqual(world.contents(world.mac)["up.mp3"], "a song from the iPhone")
        XCTAssertEqual(world.contents(world.phone)["down.mp3"], "a song from the Mac")
    }

    func testProgressCountsTheFilesAndTheirBytes() async throws {
        world.write(world.phone, "Phone.mp3", "a song from the iPhone")
        world.write(world.mac, "Album/One.mp3", "the first song from the Mac")
        world.write(world.mac, "Album/Two.mp3", "the second song")
        var reports: [SyncProgress] = []
        try await world.sync(progress: { reports.append($0) })
        let planned = try XCTUnwrap(reports.first)
        XCTAssertEqual(planned.total, 3)
        XCTAssertEqual(planned.bytesTotal, Int64("a song from the iPhone".utf8.count + "the first song from the Mac".utf8.count + "the second song".utf8.count))
        XCTAssertEqual(planned.done, 0)
        // Each file reports as it starts, with its bytes, and as it ends.
        XCTAssertEqual(reports.count, 1 + 3 * 2)
        XCTAssertEqual(reports.filter { $0.current > 0 }.map(\.started), [1, 2, 3])
        let last = try XCTUnwrap(reports.last)
        XCTAssertEqual(last.done, 3)
        XCTAssertEqual(last.bytesDone, planned.bytesTotal)
        XCTAssertEqual(last.failed, 0)
        XCTAssertEqual(last.current, 0)
    }

    func testACancelledSyncLeavesNoPartOfAFileAndTheNextOneGoesOn() async throws {
        for number in 1 ... 4 { world.write(world.mac, "Album/\(number).mp3", "song number \(number) from the Mac") }
        let world = world!
        var running: Task<SyncReport, Error>?
        world.remote.before = { kind in
            if kind == .download, world.remote.counts[.download] == 2 { running?.cancel() }
        }
        var reports: [SyncProgress] = []
        running = Task { try await world.sync(progress: { reports.append($0) }) }
        let report = try await XCTUnwrap(running).value
        world.remote.before = nil
        XCTAssertEqual(report.failures.count, 1, "the file that was being copied")
        XCTAssertEqual(reports.last?.done, 1)
        XCTAssertEqual(reports.last?.failed, 1)
        XCTAssertEqual(world.contents(world.phone, hidden: true), ["Album/1.mp3": "song number 1 from the Mac"], "no part of the second file")
        // The next sync copies only the files that the cancelled one didn't reach.
        try await world.sync()
        XCTAssertEqual(world.contents(world.phone), world.contents(world.mac))
        XCTAssertEqual(world.remote.counts[.download], 2 + 3)
    }

    func testConflictKeepsBothCopies() async throws {
        world.write(world.phone, "a.mp3", "base")
        try await world.sync()
        world.write(world.phone, "a.mp3", "phone")
        world.write(world.mac, "a.mp3", "mac")
        world.write(world.mac, "a (Studio Mac).mp3", "taken")
        try await world.sync()
        XCTAssertEqual(world.contents(world.phone), ["a.mp3": "phone", "a (Studio Mac 2).mp3": "mac", "a (Studio Mac).mp3": "taken"])
        XCTAssertEqual(world.contents(world.mac), world.contents(world.phone))
    }

    // MARK: Moves after tag edits

    /// A song that Muskey moved on one side after an edit of its tags, as `TagEdit` does: new content, new path.
    private func retag(_ side: URL, _ from: String, _ to: String, _ text: String) -> SyncMove {
        let old = side.appendingPathComponent(from), new = side.appendingPathComponent(to)
        let fromHash = ContentHash.of(old)
        try? FileManager.default.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.moveItem(at: old, to: new)
        try? Data(text.utf8).write(to: new)
        var folder = old.deletingLastPathComponent()
        for _ in 0 ..< 4 where (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true && folder != side {
            try? FileManager.default.removeItem(at: folder)
            folder = folder.deletingLastPathComponent()
        }
        return SyncMove(from: from, to: to, fromHash: fromHash, toHash: ContentHash.of(new), date: world.phoneNow.timeIntervalSince1970)
    }

    func testAMoveOnTheMacRenamesTheIPhoneCopy() async throws {
        world.write(world.mac, "Unknown Artist/Unknown Album/Tide.m4a", "tide")
        try await world.sync()
        let move = retag(world.mac, "Unknown Artist/Unknown Album/Tide.m4a", "Mira Vale/Open Water/01 Tides.m4a", "tides")
        WebSync.recordMove(from: world.mac.appendingPathComponent(move.from), to: world.mac.appendingPathComponent(move.to), fromHash: move.fromHash,
                           toHash: move.toHash)
        let report = try await world.sync()
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(report.moved.map(\.to), ["Mira Vale/Open Water/01 Tides.m4a"])
        XCTAssertEqual(world.contents(world.phone), ["Mira Vale/Open Water/01 Tides.m4a": "tides"])
        XCTAssertTrue(world.contents(world.phoneTrash).isEmpty || world.contents(world.phoneTrash).values.allSatisfy { $0 == "tide" })
        XCTAssertEqual(report.actions, [.download("Mira Vale/Open Water/01 Tides.m4a")], "the new tags come down as a change, not a new file")
        XCTAssertNil(SyncPlanner.stop(report.actions, localCount: 1, remoteCount: 1))
        // The folder that the move emptied is gone.
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.phone.appendingPathComponent("Unknown Artist").path))
        let again = try await world.sync()
        XCTAssertTrue(again.actions.isEmpty && again.moved.isEmpty, "\(again.actions)")
    }

    func testAMoveOnTheIPhoneRenamesTheMacCopy() async throws {
        world.write(world.phone, "june harlow/Lanterns/02 Ember.m4a", "ember")
        try await world.sync()
        world.moves = [retag(world.phone, "june harlow/Lanterns/02 Ember.m4a", "Ada Brook/Lanterns/02 Ember.m4a", "ember 2")]
        let report = try await world.sync()
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(report.moved.map(\.from), ["june harlow/Lanterns/02 Ember.m4a"])
        XCTAssertEqual(report.actions, [.upload("Ada Brook/Lanterns/02 Ember.m4a")])
        XCTAssertEqual(world.contents(world.mac), ["Ada Brook/Lanterns/02 Ember.m4a": "ember 2"])
        // The old version went to the Mac's Trash when the new one replaced it, and nothing else did.
        XCTAssertEqual(world.contents(world.macTrash).values.sorted(), ["ember"])
        // The Mac lists the move for its other iPhones and iPads.
        let listing = try WebSync.list(now: Date())
        XCTAssertEqual(listing.moves.map(\.to), ["Ada Brook/Lanterns/02 Ember.m4a"])
        let again = try await world.sync()
        XCTAssertTrue(again.actions.isEmpty && again.moved.isEmpty, "\(again.actions)")
    }

    func testAMoveIsNotFollowedWhenTheOtherCopyChanged() async throws {
        world.write(world.mac, "a/Song.m4a", "one")
        try await world.sync()
        world.write(world.phone, "a/Song.m4a", "edited on the iPhone")
        let move = retag(world.mac, "a/Song.m4a", "b/Song.m4a", "two")
        WebSync.recordMove(from: world.mac.appendingPathComponent(move.from), to: world.mac.appendingPathComponent(move.to), fromHash: move.fromHash,
                           toHash: move.toHash)
        let report = try await world.sync()
        XCTAssertTrue(report.moved.isEmpty)
        // The edit on the iPhone stays, and the Mac's new file comes down next to it.
        XCTAssertEqual(world.contents(world.phone)["b/Song.m4a"], "two")
        XCTAssertTrue(world.contents(world.phone).values.contains("edited on the iPhone")
            || world.contents(world.mac).values.contains("edited on the iPhone"))
    }

    func testARenameThatChangesOnlyCapitalsRenamesTheMacCopy() async throws {
        world.write(world.phone, "Ada Brook/Lanterns/03 Paper Moon.m4a", "moon")
        try await world.sync()
        // A tag edit that changed only capitals, with no move in the iPhone's journal.
        let old = world.phone.appendingPathComponent("Ada Brook/Lanterns/03 Paper Moon.m4a")
        let new = world.phone.appendingPathComponent("Ada Brook/Lanterns/03 Paper moon.m4a")
        XCTAssertEqual(rename(old.path, new.path), 0)
        try Data("moon 2".utf8).write(to: new)
        world.moves = []
        let report = try await world.sync()
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(report.moved.map(\.to), ["Ada Brook/Lanterns/03 Paper moon.m4a"])
        XCTAssertEqual(report.actions, [.upload("Ada Brook/Lanterns/03 Paper moon.m4a")])
        XCTAssertEqual(world.contents(world.mac), ["Ada Brook/Lanterns/03 Paper moon.m4a": "moon 2"])
        XCTAssertEqual(world.contents(world.phone), ["Ada Brook/Lanterns/03 Paper moon.m4a": "moon 2"])
        let again = try await world.sync()
        XCTAssertTrue(again.actions.isEmpty && again.moved.isEmpty, "\(again.actions)")
    }

    func testCaseRenamesThatTheMacCopyFollows() {
        let now = Date(timeIntervalSince1970: 5)
        let moves = SyncPlanner.caseRenames(local: ["a/Song.m4a": "new"], remote: ["a/SONG.m4a": "old"], base: ["a/SONG.m4a": "old"], now: now)
        XCTAssertEqual(moves.map(\.from), ["a/SONG.m4a"])
        XCTAssertEqual(moves.map(\.to), ["a/Song.m4a"])
        // The Mac's copy changed since the last sync.
        XCTAssertTrue(SyncPlanner.caseRenames(local: ["a/Song.m4a": "new"], remote: ["a/SONG.m4a": "other"], base: ["a/SONG.m4a": "old"], now: now).isEmpty)
        // The Mac renamed its copy: the iPhone's spelling is the one that the last sync left.
        XCTAssertTrue(SyncPlanner.caseRenames(local: ["a/Song.m4a": "old"], remote: ["a/SONG.m4a": "old"], base: ["a/Song.m4a": "old"], now: now).isEmpty)
        // Two spellings on the iPhone, or none in the last sync.
        XCTAssertTrue(SyncPlanner.caseRenames(local: ["a/Song.m4a": "1", "a/song.m4a": "2"], remote: ["a/SONG.m4a": "old"], base: ["a/SONG.m4a": "old"], now: now).isEmpty)
        XCTAssertTrue(SyncPlanner.caseRenames(local: ["a/Song.m4a": "new"], remote: ["a/SONG.m4a": "old"], base: [:], now: now).isEmpty)
    }

    func testJournalPathsWrittenWithTheRealPathOfTheFolder() throws {
        // A tag edit names files by their real path (`/private/var` on an iPhone), and the app names its folder through
        // a link (`/var`).
        let top = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
        let real = top.appendingPathComponent("private/Muskey"), link = top.appendingPathComponent("var")
        try FileManager.default.createDirectory(at: real.appendingPathComponent("Ada"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: top.appendingPathComponent("private"))
        defer { try? FileManager.default.removeItem(at: top) }
        let root = link.appendingPathComponent("Muskey")
        try Data("x".utf8).write(to: real.appendingPathComponent("Ada/new.m4a"))
        XCTAssertEqual(SyncJournal.relative(real.appendingPathComponent("Ada/new.m4a"), in: root), "Ada/new.m4a")
        // The old place of a moved file is gone.
        XCTAssertEqual(SyncJournal.relative(real.appendingPathComponent("Ada/old.m4a"), in: root), "Ada/old.m4a")
        XCTAssertEqual(SyncJournal.relative(root.appendingPathComponent("Ada/new.m4a"), in: root), "Ada/new.m4a")
        XCTAssertNil(SyncJournal.relative(top.appendingPathComponent("elsewhere.m4a"), in: root))
    }

    func testMovesThatPlannersFollow() {
        let move = SyncMove(from: "a/1.m4a", to: "b/1.m4a", fromHash: "old", toHash: "new", date: 1)
        XCTAssertEqual(SyncPlanner.follow([move], local: ["a/1.m4a": "old"], remote: ["b/1.m4a"], base: ["a/1.m4a": "old"]), [move])
        // The Mac still has the old path, so it was moved back or made again.
        XCTAssertEqual(SyncPlanner.follow([move], local: ["a/1.m4a": "old"], remote: ["a/1.m4a", "b/1.m4a"], base: [:]), [])
        // Something else is at the new path on the iPhone, even by another case.
        XCTAssertEqual(SyncPlanner.follow([move], local: ["a/1.m4a": "old", "B/1.m4a": "x"], remote: ["b/1.m4a"], base: [:]), [])
        // The iPhone's copy changed since.
        XCTAssertEqual(SyncPlanner.follow([move], local: ["a/1.m4a": "mine"], remote: ["b/1.m4a"], base: ["a/1.m4a": "old"]), [])
        // Two moves in a row are followed in order.
        let next = SyncMove(from: "b/1.m4a", to: "c/1.m4a", fromHash: "new", toHash: "newer", date: 2)
        XCTAssertEqual(SyncPlanner.follow([next, move], local: ["a/1.m4a": "old"], remote: ["c/1.m4a"], base: ["a/1.m4a": "old"]), [move, next])
        XCTAssertEqual(SyncPlanner.send([move], local: ["b/1.m4a"], remote: ["a/1.m4a": "old"], base: ["a/1.m4a": "old"]), [move])
        XCTAssertEqual(SyncPlanner.send([move], local: ["a/1.m4a", "b/1.m4a"], remote: ["a/1.m4a": "old"], base: [:]), [])
    }

    func testAccentsWrittenTwoWays() async throws {
        let composed = "\u{015E}tefan Caf\u{00E9} \u{00C4}\u{00D6}\u{00DC}.mp3"
        let decomposed = composed.decomposedStringWithCanonicalMapping
        world.write(world.mac, decomposed, "accents")
        world.write(world.phone, composed, "accents")
        let report = try await world.sync()
        XCTAssertTrue(report.actions.isEmpty)
        world.write(world.phone, composed, "accents 2")
        try await world.sync()
        XCTAssertEqual(world.contents(world.mac).count, 1)
        XCTAssertEqual(world.contents(world.mac).values.first, "accents 2")
        XCTAssertEqual(world.contents(world.macTrash).values.first, "accents")
    }

    // MARK: Clones and tails

    private func atom(_ type: String, _ body: Data) -> Data {
        var data = Data()
        withUnsafeBytes(of: UInt32(body.count + 8).bigEndian) { data.append(contentsOf: $0) }
        return data + Data(type.utf8) + body
    }

    /// An M4A as the folder sync sees it: `ftyp`, the audio in `mdat`, and the index with the tags in `moov` at the end,
    /// as Muskey writes its downloads. The audio is long enough that the content hash reads only its ends.
    private func m4a(seed: UInt64, tags: String) -> Data {
        var random = HistoryRandom(seed: seed)
        var audio = [UInt8](repeating: 0, count: 700 * 1024)
        for i in audio.indices { audio[i] = UInt8(truncatingIfNeeded: random.nextValue()) }
        return atom("ftyp", Data("M4A isom".utf8)) + atom("mdat", Data(audio)) + atom("moov", Data(tags.utf8))
    }

    @discardableResult
    private func put(_ side: URL, _ path: String, _ data: Data) throws -> URL {
        let url = side.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    /// A clone of `from` at `to` on one side, as one song stored once in two albums.
    @discardableResult
    private func clone(_ side: URL, _ from: String, _ to: String) throws -> URL {
        let target = side.appendingPathComponent(to)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertTrue(try FileClone.clone(side.appendingPathComponent(from), to: target), "the temporary folder is on a disk that clones")
        return target
    }

    /// A tag write on an M4A whose index is last: the bytes before `moov` stay, and a new `moov` takes the place of the
    /// old one. Gives the length of the new `moov`.
    @discardableResult
    private func writeTags(_ url: URL, _ tags: String) throws -> Int64 {
        let prefix = try XCTUnwrap(FileClone.prefix(of: url)).length
        let moov = atom("moov", Data(tags.utf8))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(prefix))
        try handle.seekToEnd()
        try handle.write(contentsOf: moov)
        try handle.close()
        return Int64(moov.count)
    }

    private func sharesAudio(_ a: URL, _ b: URL) throws -> Bool {
        FileClone.sharesBlock(a, b, at: try XCTUnwrap(FileClone.audioOffset(a)))
    }

    private func resetCounts() {
        world.remote.counts = [:]
        world.remote.bytes = 0
    }

    func testPrefixIdentity() throws {
        let head = atom("ftyp", Data("M4A isom".utf8)) + atom("mdat", Data(count: 600 * 1024))
        let song = try put(world.phone, "a.m4a", head + atom("moov", Data("tags".utf8)))
        let prefix = try XCTUnwrap(FileClone.prefix(of: song))
        XCTAssertEqual(prefix.length, Int64(head.count))
        let start = try put(world.base, "start.m4a", head)
        XCTAssertEqual(prefix.hash, ContentHash.of(start), "the hash of the prefix is the content hash of the file cut there")
        XCTAssertEqual(ContentHash.of(song, length: prefix.length), prefix.hash)
        // A 64-bit size, as an export writes for its audio.
        var large = Data([0, 0, 0, 1]) + Data("mdat".utf8)
        withUnsafeBytes(of: UInt64(16 + 600 * 1024).bigEndian) { large.append(contentsOf: $0) }
        large += Data(count: 600 * 1024)
        let wide = try put(world.base, "wide.m4a", atom("ftyp", Data("M4A isom".utf8)) + large + atom("moov", Data("tags".utf8)))
        XCTAssertEqual(FileClone.prefix(of: wide)?.length, Int64(16 + large.count))
        // The index first, something after the index, and a file that isn't an MP4: no prefix identity.
        let first = try put(world.base, "first.m4a", atom("ftyp", Data("M4A isom".utf8)) + atom("moov", Data("tags".utf8)) + atom("mdat", Data(count: 1024)))
        XCTAssertNil(FileClone.prefix(of: first))
        let after = try put(world.base, "after.m4a", head + atom("moov", Data("tags".utf8)) + atom("free", Data(count: 8)))
        XCTAssertNil(FileClone.prefix(of: after))
        XCTAssertNil(FileClone.prefix(of: try put(world.base, "text.m4a", Data("not an mp4 file".utf8))))

        // The iPhone's listing and the Mac's give the same prefix identity, each with its own copy of the hash.
        world.write(world.phone, "b.mp3", "an mp3")
        try put(world.phone, "c.m4a", Data("not an mp4 file".utf8))
        let listing = try XCTUnwrap(LocalFolder.scan(world.phone, known: [:]))
        let entries = Dictionary(uniqueKeysWithValues: listing.files.map { ($0.path, $0) })
        XCTAssertEqual(entries["a.m4a"]?.prefix, prefix.length)
        XCTAssertEqual(entries["a.m4a"]?.prefixHash, prefix.hash)
        XCTAssertNil(entries["b.mp3"]?.prefix, "only M4A files get a prefix identity")
        XCTAssertEqual(entries["c.m4a"]?.prefix, 0, "an M4A laid out otherwise was looked at, and has none")
        XCTAssertNil(entries["c.m4a"]?.prefixHash)
        try put(world.mac, "a.m4a", head + atom("moov", Data("tags".utf8)))
        let mac = try WebSync.list(now: Date()).files.first { $0.path == "a.m4a" }
        XCTAssertEqual(mac?.prefix, prefix.length)
        XCTAssertEqual(mac?.prefixHash, entries["a.m4a"]?.prefixHash)

        // An entry of an older listing, without the identity, gets it once, and keeps it while the file stays the same.
        var old = try XCTUnwrap(entries["a.m4a"])
        old.prefix = nil
        old.prefixHash = nil
        let again = try XCTUnwrap(LocalFolder.scan(world.phone, known: ["a.m4a": old])).files.first { $0.path == "a.m4a" }
        XCTAssertEqual(again?.prefixHash, prefix.hash)
        let kept = try XCTUnwrap(LocalFolder.scan(world.phone, known: entries)).files
        XCTAssertEqual(kept, listing.files)
    }

    func testAFileThatTheIPhoneHasUnderAnotherPathIsClonedInsteadOfDownloaded() async throws {
        let song = m4a(seed: 1, tags: "Lanterns")
        try put(world.mac, "Ada Brook/Lanterns/01 Ember.m4a", song)
        try await world.sync()
        try clone(world.mac, "Ada Brook/Lanterns/01 Ember.m4a", "Ada Brook/Lanterns (Deluxe)/01 Ember.m4a")
        resetCounts()
        let report = try await world.sync()
        XCTAssertTrue(report.failures.isEmpty, "\(report.failures)")
        XCTAssertEqual(report.actions, [.download("Ada Brook/Lanterns (Deluxe)/01 Ember.m4a")])
        XCTAssertNil(world.remote.counts[.download])
        XCTAssertNil(world.remote.counts[.downloadTail])
        XCTAssertEqual(world.remote.bytes, 0, "nothing crossed the network")
        let album = world.phone.appendingPathComponent("Ada Brook/Lanterns/01 Ember.m4a")
        let deluxe = world.phone.appendingPathComponent("Ada Brook/Lanterns (Deluxe)/01 Ember.m4a")
        XCTAssertEqual(try Data(contentsOf: deluxe), song)
        XCTAssertTrue(try sharesAudio(album, deluxe), "the iPhone's copies share their audio")

        // An older Mac lists the hashes too, so the iPhone clones its own file for it as well.
        world.remote.oldMac = true
        try clone(world.mac, "Ada Brook/Lanterns/01 Ember.m4a", "Playlists/Evening/Ember.m4a")
        resetCounts()
        let old = try await world.sync()
        XCTAssertTrue(old.failures.isEmpty, "\(old.failures)")
        XCTAssertEqual(world.remote.bytes, 0)
        XCTAssertEqual(try Data(contentsOf: world.phone.appendingPathComponent("Playlists/Evening/Ember.m4a")), song)
    }

    func testAFileThatTheMacHasUnderAnotherPathIsClonedOnTheMac() async throws {
        let song = m4a(seed: 2, tags: "Lanterns")
        try put(world.phone, "Ada Brook/Lanterns/01 Ember.m4a", song)
        try await world.sync()
        try clone(world.phone, "Ada Brook/Lanterns/01 Ember.m4a", "Ada Brook/Lanterns (Deluxe)/01 Ember.m4a")
        resetCounts()
        let report = try await world.sync()
        XCTAssertTrue(report.failures.isEmpty, "\(report.failures)")
        XCTAssertEqual(report.actions, [.upload("Ada Brook/Lanterns (Deluxe)/01 Ember.m4a")])
        XCTAssertEqual(world.remote.counts[.clone], 1)
        XCTAssertNil(world.remote.counts[.upload])
        XCTAssertEqual(world.remote.bytes, 0, "nothing crossed the network")
        let album = world.mac.appendingPathComponent("Ada Brook/Lanterns/01 Ember.m4a")
        let deluxe = world.mac.appendingPathComponent("Ada Brook/Lanterns (Deluxe)/01 Ember.m4a")
        XCTAssertEqual(try Data(contentsOf: deluxe), song)
        XCTAssertTrue(try sharesAudio(album, deluxe), "the Mac's copies share their audio")
    }

    func testARetaggedCloneOnTheMacSendsOnlyItsTail() async throws {
        try put(world.mac, "Ada Brook/Lanterns/01 Ember.m4a", m4a(seed: 3, tags: "Lanterns, track 1"))
        try await world.sync()
        let deluxe = try clone(world.mac, "Ada Brook/Lanterns/01 Ember.m4a", "Ada Brook/Lanterns (Deluxe)/05 Ember.m4a")
        let moov = try writeTags(deluxe, "Lanterns (Deluxe), track 5")
        let listed = try WebSync.list(now: Date()).files
        XCTAssertEqual(Set(listed.map(\.prefixHash)).count, 1, "both versions list the same prefix identity")
        resetCounts()
        let report = try await world.sync()
        XCTAssertTrue(report.failures.isEmpty, "\(report.failures)")
        XCTAssertEqual(report.actions, [.download("Ada Brook/Lanterns (Deluxe)/05 Ember.m4a")])
        XCTAssertEqual(world.remote.counts[.downloadTail], 1)
        XCTAssertNil(world.remote.counts[.download])
        XCTAssertEqual(world.remote.bytes, moov, "only the index with the new tags crossed the network")
        let phoneDeluxe = world.phone.appendingPathComponent("Ada Brook/Lanterns (Deluxe)/05 Ember.m4a")
        XCTAssertEqual(try Data(contentsOf: phoneDeluxe), try Data(contentsOf: deluxe))
        XCTAssertTrue(try sharesAudio(world.phone.appendingPathComponent("Ada Brook/Lanterns/01 Ember.m4a"), phoneDeluxe))
    }

    func testATagEditOnTheMacSendsOnlyTheTail() async throws {
        let song = try put(world.mac, "Ada Brook/Lanterns/01 Ember.m4a", m4a(seed: 4, tags: "Lanterns"))
        try await world.sync()
        let moov = try writeTags(song, "Lanterns, with a longer album name")
        resetCounts()
        let report = try await world.sync()
        XCTAssertTrue(report.failures.isEmpty, "\(report.failures)")
        XCTAssertEqual(report.actions, [.download("Ada Brook/Lanterns/01 Ember.m4a")])
        XCTAssertEqual(world.remote.counts[.downloadTail], 1)
        XCTAssertNil(world.remote.counts[.download])
        XCTAssertEqual(world.remote.bytes, moov)
        XCTAssertEqual(try Data(contentsOf: world.phone.appendingPathComponent("Ada Brook/Lanterns/01 Ember.m4a")), try Data(contentsOf: song))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: world.phoneTrash.path).count, 1, "the old version went to the Trash")
    }

    func testARetaggedCloneOnTheIPhoneSendsOnlyItsTail() async throws {
        let album = try put(world.phone, "Ada Brook/Lanterns/01 Ember.m4a", m4a(seed: 5, tags: "Lanterns"))
        try await world.sync()
        let playlist = try clone(world.phone, "Ada Brook/Lanterns/01 Ember.m4a", "Playlists/Evening/01 Ember.m4a")
        let moov = try writeTags(playlist, "Evening, track 1")
        resetCounts()
        let report = try await world.sync()
        XCTAssertTrue(report.failures.isEmpty, "\(report.failures)")
        XCTAssertEqual(world.remote.counts[.uploadTail], 1)
        XCTAssertNil(world.remote.counts[.upload])
        XCTAssertEqual(world.remote.bytes, moov, "only the index with the new tags crossed the network")
        let macPlaylist = world.mac.appendingPathComponent("Playlists/Evening/01 Ember.m4a")
        XCTAssertEqual(try Data(contentsOf: macPlaylist), try Data(contentsOf: playlist))
        XCTAssertTrue(try sharesAudio(world.mac.appendingPathComponent("Ada Brook/Lanterns/01 Ember.m4a"), macPlaylist))

        // A tag edit on the iPhone: the Mac's own copy at the path is the start.
        let edit = try writeTags(album, "Lanterns, edited on the iPhone")
        resetCounts()
        let edited = try await world.sync()
        XCTAssertTrue(edited.failures.isEmpty, "\(edited.failures)")
        XCTAssertEqual(world.remote.counts[.uploadTail], 1)
        XCTAssertEqual(world.remote.bytes, edit)
        XCTAssertEqual(try Data(contentsOf: world.mac.appendingPathComponent("Ada Brook/Lanterns/01 Ember.m4a")), try Data(contentsOf: album))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: world.macTrash.path).count, 1, "the old version went to the Mac's Trash")
    }

    func testAnOldMacGetsWholeFiles() async throws {
        world.remote.oldMac = true
        try put(world.phone, "Ada Brook/Lanterns/01 Ember.m4a", m4a(seed: 6, tags: "Lanterns"))
        try put(world.mac, "June Harlow/Tides/01 Salt.m4a", m4a(seed: 7, tags: "Tides"))
        try await world.sync()
        try clone(world.phone, "Ada Brook/Lanterns/01 Ember.m4a", "Ada Brook/Lanterns (Deluxe)/01 Ember.m4a")
        try writeTags(try clone(world.phone, "Ada Brook/Lanterns/01 Ember.m4a", "Playlists/Evening/01 Ember.m4a"), "Evening")
        try writeTags(try clone(world.mac, "June Harlow/Tides/01 Salt.m4a", "June Harlow/Live/01 Salt.m4a"), "Live")
        resetCounts()
        let report = try await world.sync()
        XCTAssertTrue(report.failures.isEmpty, "\(report.failures)")
        XCTAssertEqual(world.remote.counts[.upload], 2)
        XCTAssertNil(world.remote.counts[.clone])
        XCTAssertNil(world.remote.counts[.uploadTail])
        XCTAssertEqual(world.remote.counts[.download], 1, "the Mac lists no prefix identities, so its retagged song comes whole")
        XCTAssertNil(world.remote.counts[.downloadTail])
        for path in ["Ada Brook/Lanterns (Deluxe)/01 Ember.m4a", "Playlists/Evening/01 Ember.m4a", "June Harlow/Live/01 Salt.m4a"] {
            XCTAssertEqual(try Data(contentsOf: world.phone.appendingPathComponent(path)), try Data(contentsOf: world.mac.appendingPathComponent(path)), path)
        }

        // The Mac is updated: its listing has prefix identities, which the last sync didn't, and nothing changed.
        world.remote.oldMac = false
        resetCounts()
        let updated = try await world.sync()
        XCTAssertTrue(updated.failures.isEmpty, "\(updated.failures)")
        XCTAssertTrue(updated.actions.isEmpty, "\(updated.actions)")
        XCTAssertEqual(world.remote.bytes, 0)
    }

    func testClonesAndTailsThatFailFallBackToWholeFiles() async throws {
        try put(world.phone, "Ada Brook/Lanterns/01 Ember.m4a", m4a(seed: 8, tags: "Lanterns"))
        try await world.sync()
        try clone(world.phone, "Ada Brook/Lanterns/01 Ember.m4a", "Ada Brook/Lanterns (Deluxe)/01 Ember.m4a")
        try writeTags(try clone(world.phone, "Ada Brook/Lanterns/01 Ember.m4a", "Playlists/Evening/01 Ember.m4a"), "Evening")
        try writeTags(try clone(world.mac, "Ada Brook/Lanterns/01 Ember.m4a", "Ada Brook/Live/01 Ember.m4a"), "Live")
        // The clone fails before the Mac acts, and both tails arrive in part.
        world.remote.fault = { kind in
            switch kind {
            case .clone: .before
            case .uploadTail, .downloadTail: .truncated
            default: nil
            }
        }
        resetCounts()
        let report = try await world.sync()
        world.remote.fault = nil
        XCTAssertTrue(report.failures.isEmpty, "\(report.failures)")
        // The clone that failed is tried as a tail too, since a clone has the prefix identity of its source.
        XCTAssertEqual(world.remote.counts[.clone], 1)
        XCTAssertEqual(world.remote.counts[.uploadTail], 2)
        XCTAssertEqual(world.remote.counts[.downloadTail], 1)
        XCTAssertEqual(world.remote.counts[.upload], 2)
        XCTAssertEqual(world.remote.counts[.download], 1)
        for path in ["Ada Brook/Lanterns (Deluxe)/01 Ember.m4a", "Playlists/Evening/01 Ember.m4a", "Ada Brook/Live/01 Ember.m4a"] {
            XCTAssertEqual(try Data(contentsOf: world.phone.appendingPathComponent(path)), try Data(contentsOf: world.mac.appendingPathComponent(path)), path)
        }
        for folder in [world.phone, world.mac] {
            let leftovers = (FileManager.default.subpaths(atPath: folder.path) ?? []).filter { $0.contains(".muskey-sync") }
            XCTAssertTrue(leftovers.isEmpty, "\(leftovers)")
        }
    }

    func testTheMacRefusesACloneOrATailThatDoesNotMatch() throws {
        let song = try put(world.mac, "Ada Brook/Lanterns/01 Ember.m4a", m4a(seed: 9, tags: "Lanterns"))
        let listed = try XCTUnwrap(try WebSync.list(now: Date()).files.first)
        let prefix = try XCTUnwrap(listed.prefix), prefixHash = try XCTUnwrap(listed.prefixHash)
        let other = String(repeating: "0", count: 32)
        XCTAssertThrowsError(try WebSync.receiveClone(hash: other, at: "Deluxe/01 Ember.m4a", modified: nil, replaces: "none"),
                             "no file of the Mac has that content")
        // The tail of another version, and the content hash of that version.
        let version = try put(world.base, "version.m4a", try Data(contentsOf: song))
        try writeTags(version, "Lanterns (Deluxe)")
        let tail = world.base.appendingPathComponent("tail")
        try FileClone.copyTail(of: version, from: prefix, to: tail)
        let hash = try XCTUnwrap(ContentHash.of(version))
        XCTAssertThrowsError(try WebSync.receiveTail(tail, prefix: prefix, prefixHash: prefixHash, at: "Deluxe/01 Ember.m4a", modified: nil, hash: other,
                                                     replaces: "none"), "the result doesn't have the hash that the iPhone named")
        // The Mac's song changed at its start since the listing.
        let handle = try FileHandle(forWritingTo: song)
        try handle.seek(toOffset: 100)
        try handle.write(contentsOf: Data("changed".utf8))
        try handle.close()
        XCTAssertThrowsError(try WebSync.receiveTail(tail, prefix: prefix, prefixHash: prefixHash, at: "Deluxe/01 Ember.m4a", modified: nil, hash: hash,
                                                     replaces: "none"), "no file starts like that one any more")
        XCTAssertFalse(FileManager.default.fileExists(atPath: world.mac.appendingPathComponent("Deluxe/01 Ember.m4a").path))
        let leftovers = (FileManager.default.subpaths(atPath: world.mac.path) ?? []).filter { $0.contains(".muskey-sync") }
        XCTAssertTrue(leftovers.isEmpty, "\(leftovers)")
    }

    // MARK: Random histories

    /// Random histories of edits, removals, renames and additions on both sides, some of them while a sync runs,
    /// with requests that fail before or after the Mac acts, transfers cut short, syncs whose state is lost as in a
    /// crash, and clocks that move apart. After every sync, every content that was ever written is still in one of the
    /// folders or one of the Trashes, and every file holds whole content. Once the changes stop, both folders end up
    /// the same. The `SYNC_SEED` and `SYNC_HISTORIES` variables (passed to xcodebuild as `TEST_RUNNER_SYNC_SEED` and
    /// `TEST_RUNNER_SYNC_HISTORIES`) run other or more histories.
    func testRandomHistoriesNeverLoseAFile() async throws {
        var seed: UInt64 = 0x5EED_0F51C
        if let text = ProcessInfo.processInfo.environment["SYNC_SEED"], let value = UInt64(text) { seed = value }
        let histories = Int(ProcessInfo.processInfo.environment["SYNC_HISTORIES"] ?? "") ?? 60
        for history in 0 ..< histories {
            world.cleanUp()
            world = try SyncWorld()
            var random = HistoryRandom(seed: seed &+ UInt64(history))
            try await runHistory(&random, label: "history \(history) of seed \(seed)")
        }
    }

    private func runHistory(_ random: inout HistoryRandom, label: String) async throws {
        let world = world!
        // The same name with its accent written two ways is one file, as on both devices.
        let names = ["a.mp3", "b.mp3", "c.m4a", "Album/d.m4a", "Album/e.m4a", "Album/Disc 2/f.flac", "Caf\u{00E9}.mp3", "Cafe\u{0301}.mp3",
                     "\u{015E}tefan \u{00C4}\u{00D6}\u{00DC}.mp3", "g.mp3"]
        let bin = world.base.appendingPathComponent("Person's Trash")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let fm = FileManager.default
        var created: Set<String> = []
        var counter = 0
        var macSkew: TimeInterval = 0
        func fresh(_ random: inout HistoryRandom) -> String {
            counter += 1
            // Some contents are long enough that the hash reads only their ends.
            let long = random.next(10) == 0
            return "content \(counter) " + (long ? String(repeating: "x", count: 600 * 1024) + " \(counter)" : "")
        }
        /// A person keeps what they write over in their Trash.
        func keepOld(_ url: URL) {
            if fm.fileExists(atPath: url.path) { try? fm.copyItem(at: url, to: bin.appendingPathComponent(UUID().uuidString)) }
        }
        func put(_ side: URL, _ path: String, _ text: String) {
            let url = side.appendingPathComponent(path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            keepOld(url)
            if (try? Data(text.utf8).write(to: url)) != nil { created.insert(text) }
        }
        /// A person changes one side: adds, edits (sometimes keeping the size and the date), removes or renames a
        /// file. What they replace or remove goes to their Trash.
        func act(_ random: inout HistoryRandom) {
            let side = random.next(2) == 0 ? world.phone : world.mac
            let present = world.contents(side).keys.sorted()
            switch random.next(4) {
            case 1 where !present.isEmpty:
                let path = present[random.next(present.count)]
                let url = side.appendingPathComponent(path)
                let date = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                var text = fresh(&random)
                if random.next(3) == 0, let old = world.contents(side)[path], old.utf8.count < 1000 {
                    // A tag editor that keeps the size and the date.
                    text = String(text.prefix(old.utf8.count)).padding(toLength: old.utf8.count, withPad: "#", startingAt: 0)
                }
                keepOld(url)
                guard let handle = try? FileHandle(forWritingTo: url) else { return }
                if (try? handle.truncate(atOffset: 0)) != nil, (try? handle.write(contentsOf: Data(text.utf8))) != nil { created.insert(text) }
                try? handle.close()
                if let date, random.next(2) == 0 { try? fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
            case 2 where !present.isEmpty:
                let url = side.appendingPathComponent(present[random.next(present.count)])
                try? fm.moveItem(at: url, to: bin.appendingPathComponent(UUID().uuidString))
            case 3 where !present.isEmpty:
                let url = side.appendingPathComponent(present[random.next(present.count)])
                let target = side.appendingPathComponent(names[random.next(names.count)])
                try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? fm.moveItem(at: url, to: target)
            default:
                put(side, names[random.next(names.count)], fresh(&random))
            }
        }

        func check(_ step: String) {
            var everywhere: Set<String> = []
            for folder in [world.phone, world.mac] { everywhere.formUnion(world.contents(folder).values) }
            for folder in [world.phoneTrash, world.macTrash, bin] { everywhere.formUnion(world.contents(folder, hidden: true).values) }
            let lost = created.subtracting(everywhere)
            XCTAssertTrue(lost.isEmpty, "\(label), \(step): lost \(lost.map { String($0.prefix(30)) })")
            for folder in [world.phone, world.mac, world.phoneTrash, world.macTrash] {
                for (path, text) in world.contents(folder, hidden: true) where !created.contains(text) && path != WebSync.libraryFile {
                    XCTFail("\(label), \(step): \(folder.lastPathComponent)/\(path) holds part of a file: \(text.prefix(30))")
                }
            }
            for folder in [world.phone, world.mac] {
                let leftovers = world.contents(folder, hidden: true).keys.filter { $0.contains(".muskey-sync") }
                XCTAssertTrue(leftovers.isEmpty, "\(label), \(step): left \(leftovers)")
            }
        }

        var answer: SyncAnswer?
        for step in 0 ..< 14 {
            for _ in 0 ..< random.next(4) { act(&random) }
            check("step \(step) before the sync")
            var faults = HistoryRandom(seed: random.nextValue())
            var during = HistoryRandom(seed: random.nextValue())
            let failing = random.next(3) == 0
            world.remote.fault = { _ in
                guard failing else { return nil }
                switch faults.next(8) {
                case 0: return .before
                case 1: return .after
                case 2: return .truncated
                default: return nil
                }
            }
            world.remote.before = { _ in
                if during.next(8) == 0 { act(&during) }
            }
            // Clocks move on, now and then by more than the 30 days that tombstones last, and apart.
            world.phoneNow += TimeInterval(random.next(3 * 24)) * 3600 + (random.next(12) == 0 ? 31 * 24 * 3600 : 0)
            if random.next(6) == 0 { macSkew = TimeInterval(Int(random.next(4 * 24)) - 2 * 24) * 3600 }
            let macNow = world.phoneNow + macSkew
            world.remote.now = { macNow }
            let saved = world.state
            do {
                let report = try await world.sync(answer)
                answer = nil
                if let stop = report.stop { answer = random.next(2) == 0 ? .remove(stop) : .keep(stop) }
            } catch {}
            // A crash before the state was saved.
            if random.next(10) == 0 { world.state = saved }
            world.remote.fault = nil
            world.remote.before = nil
            check("step \(step) after the sync")
        }

        // The changes stop: a few syncs bring both sides to the same files.
        for _ in 0 ..< 6 {
            let report = try await world.sync(answer)
            answer = report.stop.map { .keep($0) }
            if report.actions.isEmpty, report.stop == nil { break }
        }
        check("at the end")
        XCTAssertEqual(world.contents(world.phone), world.contents(world.mac), "\(label): the folders differ at the end")
    }
}

/// A random number generator that gives the same numbers for the same seed, so a failing history can run again.
struct HistoryRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func nextValue() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func next(_ bound: Int) -> Int { Int(nextValue() % UInt64(max(1, bound))) }
}
