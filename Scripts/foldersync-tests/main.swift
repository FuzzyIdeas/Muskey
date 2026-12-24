import Darwin
import Foundation

// Runs the iPhone's side of the folder sync (iOS/App/Mac/FolderSync.swift) against the Mac's WebSync, both on the Mac,
// in a temporary folder: the moves that follow an edit of tags on either side. The iPhone app's own tests
// (iOS/Tests/FolderSyncTests.swift) cover the rest in the simulator. Run with `make sync-test`.

var failures = 0
func check(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAIL line \(line): \(what)")
    }
}

let fm = FileManager.default

// `RANDOM_LIBRARIES=200 build/foldersync-tests` runs only that many random libraries, in as many processes as wanted.
if ProcessInfo.processInfo.environment["RANDOM_LIBRARIES"] != nil || ProcessInfo.processInfo.environment["SEED"] != nil {
    await randomLibraries()
    exit(failures == 0 ? 0 : 1)
}

/// The Mac's WebSync answering in place of the network.
@MainActor final class Loopback: SyncRemote {
    let uploads: URL
    init(uploads: URL) { self.uploads = uploads }

    func list() async throws -> MacWire.SyncListing {
        try JSONDecoder().decode(MacWire.SyncListing.self, from: JSONEncoder().encode(try WebSync.list()))
    }

    /// The next this many downloads fail, as a connection that drops does.
    var failingDownloads = 0
    var failingUploads = 0

    func download(_ path: String, to destination: URL) async throws {
        if failingDownloads > 0 {
            failingDownloads -= 1
            throw URLError(.networkConnectionLost)
        }
        guard let url = WebSync.resolve(path) else { throw URLError(.fileDoesNotExist) }
        try Data(contentsOf: url).write(to: destination)
    }

    func upload(_ path: String, from file: URL, modified: Double, hash: String, replaces: String?, born: Double?) async throws {
        if failingUploads > 0 {
            failingUploads -= 1
            throw URLError(.networkConnectionLost)
        }
        let folder = uploads.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let body = folder.appendingPathComponent("sync-upload")
        try Data(contentsOf: file).write(to: body)
        // As the iPhone app sends it: "none" when the iPhone expects no file there.
        _ = try WebSync.receive(body, at: path, modified: modified, hash: hash, replaces: replaces ?? "none", born: born)
    }

    func downloadTail(_ path: String, from offset: Int64, to destination: URL) async throws -> Bool {
        guard let url = WebSync.resolve(path) else { throw URLError(.fileDoesNotExist) }
        try Data(contentsOf: url).dropFirst(Int(offset)).write(to: destination)
        return true
    }

    func clone(_ path: String, modified: Double, hash: String, replaces: String?, born: Double?) async throws {
        _ = try WebSync.receiveClone(hash: hash, at: path, modified: modified, replaces: replaces ?? "none", born: born)
    }

    func uploadTail(_ path: String, from file: URL, prefix: Int64, prefixHash: String, modified: Double, hash: String, replaces: String?, born: Double?) async throws {
        let folder = uploads.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let tail = folder.appendingPathComponent("sync-tail")
        try FileClone.copyTail(of: file, from: prefix, to: tail)
        _ = try WebSync.receiveTail(tail, prefix: prefix, prefixHash: prefixHash, at: path, modified: modified, hash: hash, replaces: replaces ?? "none", born: born)
    }

    func delete(_ path: String, hash: String) async throws { try WebSync.delete(path, hash: hash) }
    func move(_ path: String, to: String, hash: String) async throws { _ = try WebSync.move(path, to: to, hash: hash) }
    /// The next move after a tag edit goes through on the Mac, and its answer is lost.
    var loseNextAnswer = false

    func moveAfterTagEdit(_ path: String, to: String, hash: String) async throws {
        _ = try WebSync.move(path, to: to, hash: hash, record: true)
        if loseNextAnswer {
            loseNextAnswer = false
            throw URLError(.networkConnectionLost)
        }
    }
}

/// An iPhone folder and a Mac folder, each with a Trash of its own.
@MainActor final class World {
    let base = fm.temporaryDirectory.appendingPathComponent("foldersync-\(UUID().uuidString)").resolvingSymlinksInPath()
    lazy var phone = base.appendingPathComponent("iPhone")
    lazy var mac = base.appendingPathComponent("Mac")
    lazy var phoneTrash = base.appendingPathComponent("iPhone Trash")
    lazy var macTrash = base.appendingPathComponent("Mac Trash")
    lazy var remote = Loopback(uploads: base.appendingPathComponent("Uploads"))
    var state = SyncState()
    var moves: [SyncMove] = []

    init() {
        for folder in [phone, mac, phoneTrash, macTrash] { try! fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        WebSync.testFolder = mac
        WebSync.testStateFile = base.appendingPathComponent("mac-sync.json")
        let macTrash = macTrash
        WebSync.moveToTrash = { url in
            let moved = macTrash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try fm.moveItem(at: url, to: moved)
            return moved
        }
    }

    func sync(replacing source: SyncSource? = nil, answer: SyncAnswer? = nil) async throws -> SyncReport {
        let trash = phoneTrash
        var state = state
        defer { self.state = state }
        return try await SyncRun.run(root: phone, remote: remote, state: &state, macID: "mac", macName: "Studio Mac", answer: answer, moves: moves,
                                     replacing: source) { url in
            let moved = trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
            try fm.moveItem(at: url, to: moved)
            return moved
        }
    }

    func write(_ side: URL, _ path: String, _ text: String) {
        let url = side.appendingPathComponent(path)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
    }

    func contents(_ folder: URL) -> [String: String] {
        var result: [String: String] = [:]
        for path in (try? fm.subpathsOfDirectory(atPath: folder.path)) ?? [] where !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
            var isFolder: ObjCBool = false
            let url = folder.appendingPathComponent(path)
            guard fm.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue,
                  let text = (try? Data(contentsOf: url)).flatMap({ String(data: $0, encoding: .utf8) })
            else { continue }
            result[path] = text
        }
        return result
    }

    /// A song moved on one side after an edit of its tags, as the tag editor moves it: new content, new path, and the
    /// folders that it left empty removed.
    func retag(_ side: URL, _ from: String, _ to: String, _ text: String) -> SyncMove {
        let old = side.appendingPathComponent(from), new = side.appendingPathComponent(to)
        let fromHash = ContentHash.of(old)
        try? fm.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.moveItem(at: old, to: new)
        try? Data(text.utf8).write(to: new)
        var folder = old.deletingLastPathComponent()
        for _ in 0 ..< 4 where folder.path != side.path && (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? fm.removeItem(at: folder)
            folder = folder.deletingLastPathComponent()
        }
        return SyncMove(from: from, to: to, fromHash: fromHash, toHash: ContentHash.of(new), date: Date().timeIntervalSince1970)
    }

    func cleanUp() { try? fm.removeItem(at: base) }
}

// MARK: Planner

do {
    let move = SyncMove(from: "a/1.m4a", to: "b/1.m4a", fromHash: "old", toHash: "new", date: 1)
    check(SyncPlanner.follow([move], local: ["a/1.m4a": "old"], remote: ["b/1.m4a"], base: ["a/1.m4a": "old"]) == [move], "a move of an unchanged copy is followed")
    check(SyncPlanner.follow([move], local: ["a/1.m4a": "old"], remote: ["a/1.m4a", "b/1.m4a"], base: [:]).isEmpty, "not while the other side still has the old path")
    check(SyncPlanner.follow([move], local: ["a/1.m4a": "old", "B/1.m4a": "x"], remote: ["b/1.m4a"], base: [:]).isEmpty, "not onto another file, even by case")
    check(SyncPlanner.follow([move], local: ["a/1.m4a": "mine"], remote: ["b/1.m4a"], base: ["a/1.m4a": "old"]).isEmpty, "not for a copy that changed since")
    let next = SyncMove(from: "b/1.m4a", to: "c/1.m4a", fromHash: "new", toHash: "newer", date: 2)
    check(SyncPlanner.follow([next, move], local: ["a/1.m4a": "old"], remote: ["c/1.m4a"], base: ["a/1.m4a": "old"]) == [move, next], "two moves in a row, oldest first")
    check(SyncPlanner.send([move], local: ["b/1.m4a"], remote: ["a/1.m4a": "old"], base: ["a/1.m4a": "old"]) == [move], "an iPhone move is sent")
    check(SyncPlanner.send([move], local: ["a/1.m4a", "b/1.m4a"], remote: ["a/1.m4a": "old"], base: [:]).isEmpty, "not while the iPhone still has the old path")
}

// MARK: Moves on the Mac

do {
    let world = World()
    world.write(world.mac, "Unknown Artist/Unknown Album/Tide.m4a", "tide")
    _ = try await world.sync()
    let move = world.retag(world.mac, "Unknown Artist/Unknown Album/Tide.m4a", "Mira Vale/Open Water/01 Tides.m4a", "tides")
    WebSync.recordMove(from: world.mac.appendingPathComponent(move.from), to: world.mac.appendingPathComponent(move.to), fromHash: move.fromHash, toHash: move.toHash)
    let report = try await world.sync()
    check(report.failures.isEmpty, "no failures: \(report.failures.map { "\($0.0)" })")
    check(report.moved.map(\.to) == ["Mira Vale/Open Water/01 Tides.m4a"], "the iPhone follows the Mac's move: \(report.moved)")
    check(report.actions == [.download("Mira Vale/Open Water/01 Tides.m4a")], "the new tags come down as a change of the moved file: \(report.actions)")
    check(world.contents(world.phone) == ["Mira Vale/Open Water/01 Tides.m4a": "tides"], "the iPhone has the song at its new place: \(world.contents(world.phone))")
    check(!fm.fileExists(atPath: world.phone.appendingPathComponent("Unknown Artist").path), "the folder that the move emptied is gone")
    check(world.contents(world.phoneTrash).values.allSatisfy { $0 == "tide" }, "only the old version of the song went to the Trash")
    let again = try await world.sync()
    check(again.actions.isEmpty && again.moved.isEmpty, "the next sync does nothing: \(again.actions)")
    world.cleanUp()
}

// MARK: Moves on the iPhone

do {
    let world = World()
    world.write(world.phone, "june harlow/Lanterns/02 Ember.m4a", "ember")
    _ = try await world.sync()
    world.moves = [world.retag(world.phone, "june harlow/Lanterns/02 Ember.m4a", "Ada Brook/Lanterns/02 Ember.m4a", "ember 2")]
    let report = try await world.sync()
    check(report.failures.isEmpty, "no failures: \(report.failures.map { "\($0.0)" })")
    check(report.moved.map(\.from) == ["june harlow/Lanterns/02 Ember.m4a"], "the Mac follows the iPhone's move: \(report.moved)")
    check(report.actions == [.upload("Ada Brook/Lanterns/02 Ember.m4a")], "the new tags go up as a change of the moved file: \(report.actions)")
    check(world.contents(world.mac) == ["Ada Brook/Lanterns/02 Ember.m4a": "ember 2"], "the Mac has the song at its new place: \(world.contents(world.mac))")
    check(world.contents(world.macTrash).values.sorted() == ["ember"], "only the old version went to the Mac's Trash")
    check((try? WebSync.list())?.moves.map(\.to) == ["Ada Brook/Lanterns/02 Ember.m4a"], "the Mac lists the move for its other iPhones and iPads")
    let again = try await world.sync()
    check(again.actions.isEmpty && again.moved.isEmpty, "the next sync does nothing: \(again.actions)")

    // A second iPhone with the old copy follows the move that the first one made.
    var second = SyncState()
    let secondPhone = world.base.appendingPathComponent("iPad")
    try fm.createDirectory(at: secondPhone, withIntermediateDirectories: true)
    world.write(secondPhone, "june harlow/Lanterns/02 Ember.m4a", "ember")
    second.bases["mac/\((try WebSync.list()).id)"] = ["june harlow/Lanterns/02 Ember.m4a": ContentHash.of(secondPhone.appendingPathComponent("june harlow/Lanterns/02 Ember.m4a"))!]
    let trash = world.phoneTrash
    let other = try await SyncRun.run(root: secondPhone, remote: world.remote, state: &second, macID: "mac", macName: "Studio Mac", moves: []) { url in
        let moved = trash.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try fm.moveItem(at: url, to: moved)
        return moved
    }
    check(other.moved.map(\.to) == ["Ada Brook/Lanterns/02 Ember.m4a"] && world.contents(secondPhone) == ["Ada Brook/Lanterns/02 Ember.m4a": "ember 2"],
          "another iPhone follows the move: \(other.moved), \(world.contents(secondPhone))")
    world.cleanUp()
}

// MARK: Whole albums

do {
    // Every song of an album moves on the Mac, which empties its folder: the iPhone renames them all, removes nothing
    // and doesn't stop to ask.
    let world = World()
    let songs = (1 ... 6).map { "0\($0) Song \($0).m4a" }
    for song in songs { world.write(world.mac, "mira vale/Open Water/\(song)", song) }
    _ = try await world.sync()
    for song in songs {
        let move = world.retag(world.mac, "mira vale/Open Water/\(song)", "June Harlow/Open Water/\(song)", song + " tagged")
        WebSync.recordMove(from: world.mac.appendingPathComponent(move.from), to: world.mac.appendingPathComponent(move.to), fromHash: move.fromHash, toHash: move.toHash)
    }
    let report = try await world.sync()
    check(report.stop == nil && !report.actions.contains(where: \.removes), "a whole album moved on the Mac removes nothing: \(report.actions)")
    check(report.moved.count == 6 && world.contents(world.phone) == world.contents(world.mac) && world.contents(world.phone).count == 6,
          "the iPhone has the album at its new place: \(world.contents(world.phone).keys.sorted())")
    world.cleanUp()
}

do {
    let world = World()
    let songs = (1 ... 6).map { "0\($0) Song \($0).m4a" }
    for song in songs { world.write(world.phone, "mira vale/Open Water/\(song)", song) }
    _ = try await world.sync()
    world.moves = songs.map { world.retag(world.phone, "mira vale/Open Water/\($0)", "June Harlow/Open Water/\($0)", $0 + " tagged") }
    let report = try await world.sync()
    check(report.stop == nil && !report.actions.contains(where: \.removes), "a whole album moved on the iPhone removes nothing: \(report.actions)")
    check(report.moved.count == 6 && world.contents(world.mac) == world.contents(world.phone) && world.contents(world.mac).count == 6,
          "the Mac has the album at its new place: \(world.contents(world.mac).keys.sorted())")
    check(!fm.fileExists(atPath: world.mac.appendingPathComponent("mira vale").path), "the Mac's emptied folder is gone")
    world.cleanUp()
}

// MARK: A lost answer

do {
    // The Mac moved its copy, but the iPhone never heard back: the next sync sees the move on both sides and copies
    // the new tags over the old ones, without a conflict copy.
    let world = World()
    world.write(world.phone, "a/Song.m4a", "one")
    _ = try await world.sync()
    world.moves = [world.retag(world.phone, "a/Song.m4a", "b/Song.m4a", "two")]
    world.remote.loseNextAnswer = true
    _ = try? await world.sync()
    let report = try await world.sync()
    check(report.failures.isEmpty, "the sync after a lost answer has no failures: \(report.failures.map { "\($0.0)" })")
    check(world.contents(world.phone) == ["b/Song.m4a": "two"] && world.contents(world.mac) == ["b/Song.m4a": "two"],
          "both sides end with the new tags and no conflict copy: \(world.contents(world.phone)), \(world.contents(world.mac))")
    world.cleanUp()
}

// MARK: A move that isn't followed

do {
    let world = World()
    world.write(world.mac, "a/Song.m4a", "one")
    _ = try await world.sync()
    world.write(world.phone, "a/Song.m4a", "edited on the iPhone")
    let move = world.retag(world.mac, "a/Song.m4a", "b/Song.m4a", "two")
    WebSync.recordMove(from: world.mac.appendingPathComponent(move.from), to: world.mac.appendingPathComponent(move.to), fromHash: move.fromHash, toHash: move.toHash)
    let report = try await world.sync()
    check(report.moved.isEmpty, "a copy that changed since isn't moved")
    let everything = Set(world.contents(world.phone).values).union(world.contents(world.mac).values)
    check(everything.contains("edited on the iPhone") && world.contents(world.phone)["b/Song.m4a"] == "two", "nothing is lost: \(world.contents(world.phone))")
    world.cleanUp()
}

// MARK: Replace planner

do {
    func entry(_ path: String, _ hash: String) -> SyncEntry { SyncEntry(path: path, size: 1, modified: 1, hash: hash) }
    let local = [entry("a.m4a", "1"), entry("b.m4a", "2"), entry("c.m4a", "3"), entry("Recordings/mine.m4a", "r")]
    let remote = [entry("a.m4a", "1"), entry("b.m4a", "9"), entry("d.m4a", "4"), entry("Recordings/theirs.m4a", "q"), entry("Held/e.m4a", "5")]
    let fromMac = SyncPlanner.replace(local: local, remote: remote, from: .mac, held: ["Held"])
    check(Set(fromMac) == [.download("b.m4a"), .download("d.m4a"), .deleteLocal("c.m4a")], "a Replace from the Mac: \(fromMac)")
    check(!fromMac.contains { if case .upload = $0 { true } else if case .deleteRemote = $0 { true } else { false } }, "and nothing changes on the Mac")
    let fromPhone = SyncPlanner.replace(local: local, remote: remote, from: .iPhone, held: ["Held"])
    check(Set(fromPhone) == [.upload("b.m4a"), .upload("c.m4a"), .deleteRemote("d.m4a")], "a Replace from the iPhone: \(fromPhone)")
    check(!fromPhone.contains { if case .download = $0 { true } else if case .deleteLocal = $0 { true } else { false } }, "and nothing changes on the iPhone")
    check(SyncPlanner.replaceStop(fromMac, from: .mac, localCount: 3, remoteCount: 3) == nil, "a Replace from a side with files doesn't stop")
    let emptying = SyncPlanner.replace(local: local, remote: [], from: .mac)
    check(SyncPlanner.replaceStop(emptying, from: .mac, localCount: 3, remoteCount: 0) == SyncStop(onIPhone: ["a.m4a", "b.m4a", "c.m4a"], onMac: []),
          "a Replace from a side with no files stops before removing anything")
    check(SyncPlanner.replaceStop(SyncPlanner.replace(local: [], remote: remote, from: .iPhone), from: .iPhone, localCount: 0, remoteCount: 3) != nil,
          "also from an empty iPhone")
}

// MARK: Replace

/// Files on both sides after a sync with the old folder, and a new folder on the Mac with other files.
@MainActor func replaceWorld() async throws -> World {
    let world = World()
    world.write(world.mac, "Old/One.m4a", "one")
    world.write(world.mac, "Shared.m4a", "shared")
    _ = try await world.sync()
    world.write(world.phone, "Phone Only.m4a", "phone")
    world.write(world.phone, "Recordings/Memo.m4a", "memo")
    world.write(world.phone, "Muskey Backups/2026-01-01 00.00.00/Old.m4a", "old backup")
    let folder = world.base.appendingPathComponent("New Mac Folder")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    WebSync.testFolder = folder
    world.mac = folder
    world.write(folder, "New/Two.m4a", "two")
    world.write(folder, "Shared.m4a", "shared, changed on the Mac")
    world.write(folder, "Recordings/Mac Memo.m4a", "mac memo")
    return world
}

do {
    let world = try await replaceWorld()
    let macBefore = world.contents(world.mac)
    let report = try await world.sync(replacing: .mac)
    check(report.failures.isEmpty && report.stop == nil, "a Replace from the Mac runs: \(report.failures.map { "\($0.0)" })")
    check(world.contents(world.mac) == macBefore && (try? fm.contentsOfDirectory(atPath: world.macTrash.path))?.isEmpty == true,
          "the Mac's folder doesn't change")
    check(world.contents(world.phone) == ["New/Two.m4a": "two", "Shared.m4a": "shared, changed on the Mac", "Recordings/Memo.m4a": "memo",
                                         "Muskey Backups/2026-01-01 00.00.00/Old.m4a": "old backup"],
          "the iPhone ends with the Mac's files, its recordings and its backups: \(world.contents(world.phone))")
    let trashed = Set(world.contents(world.phoneTrash).values)
    check(trashed == ["one", "shared", "phone"], "every file that the iPhone lost is in its Trash: \(trashed)")
    let next = try await world.sync()
    check(Set(next.actions) == [.download("Recordings/Mac Memo.m4a"), .upload("Recordings/Memo.m4a")],
          "the next sync only copies the recordings that each side lacks: \(next.actions)")
    let after = try await world.sync()
    check(after.actions.isEmpty, "and the one after it has nothing to do: \(after.actions)")
    world.cleanUp()
}

do {
    let world = try await replaceWorld()
    let phoneBefore = world.contents(world.phone)
    let report = try await world.sync(replacing: .iPhone)
    check(report.failures.isEmpty && report.stop == nil, "a Replace from the iPhone runs: \(report.failures.map { "\($0.0)" })")
    check(world.contents(world.phone) == phoneBefore && (try? fm.contentsOfDirectory(atPath: world.phoneTrash.path))?.isEmpty == true,
          "the iPhone's folder doesn't change")
    check(world.contents(world.mac) == ["Old/One.m4a": "one", "Shared.m4a": "shared", "Phone Only.m4a": "phone", "Recordings/Mac Memo.m4a": "mac memo"],
          "the Mac's folder ends with the iPhone's files, its recordings and no backups: \(world.contents(world.mac))")
    check(Set(world.contents(world.macTrash).values) == ["two", "shared, changed on the Mac"], "every file that the Mac lost is in its Trash")
    let next = try await world.sync()
    check(Set(next.actions) == [.download("Recordings/Mac Memo.m4a"), .upload("Recordings/Memo.m4a")],
          "the next sync only copies the recordings that each side lacks: \(next.actions)")
    let after = try await world.sync()
    check(after.actions.isEmpty, "and the one after it has nothing to do: \(after.actions)")
    world.cleanUp()
}

do {
    // A Replace cut short by a dropped connection runs again as a Replace, and never sends the iPhone's files over.
    let world = try await replaceWorld()
    world.remote.failingDownloads = 1
    let first = try await world.sync(replacing: .mac)
    check(!first.failures.isEmpty, "the first run fails a download")
    let second = try await world.sync(replacing: .mac)
    check(second.failures.isEmpty, "the second run finishes: \(second.failures.map { "\($0.0)" })")
    check(world.contents(world.mac)["Phone Only.m4a"] == nil, "the iPhone's file never reaches the Mac")
    check(world.contents(world.phone)["New/Two.m4a"] == "two" && world.contents(world.phone)["Phone Only.m4a"] == nil, "the iPhone ends with the Mac's files")
    world.cleanUp()
}

do {
    // An empty folder on the Mac would leave the iPhone empty, so the Replace stops until Delete Files answers it.
    let world = World()
    world.write(world.phone, "Song.m4a", "song")
    world.write(world.phone, "Other.m4a", "other")
    let report = try await world.sync(replacing: .mac)
    check(report.stop == SyncStop(onIPhone: ["Other.m4a", "Song.m4a"], onMac: []) && report.actions.isEmpty, "a Replace from an empty folder stops")
    check(world.contents(world.phone).count == 2, "and removes nothing")
    let answered = try await world.sync(replacing: .mac, answer: .remove(report.stop!))
    check(answered.stop == nil && world.contents(world.phone).isEmpty && world.contents(world.phoneTrash).count == 2,
          "Delete Files moves them to the Trash")
    world.cleanUp()
}

// MARK: Backup on the iPhone

do {
    let world = World()
    world.write(world.phone, "Artist/Album/1.m4a", "one")
    world.write(world.phone, "Recordings/Memo.m4a", "memo")
    world.write(world.phone, "Muskey Backups/2026-01-01 00.00.00/Old.m4a", "old")
    let scan = LocalFolder.scan(world.phone, known: [:])
    check(scan?.files.map(\.path) == ["Artist/Album/1.m4a", "Recordings/Memo.m4a"] && scan?.held == ["Muskey Backups"],
          "the backups are left out of the scan and held: \(scan?.files.map(\.path) ?? []) \(scan?.held ?? [])")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    do {
        let backup = try LocalFolder.backup(scan?.files ?? [], from: world.phone, now: now)
        check(backup.path == world.phone.appendingPathComponent("Muskey Backups/\(LocalFolder.backupStamp(now))").path, "the backup is dated: \(backup.path)")
        check((try? String(contentsOf: backup.appendingPathComponent("Artist/Album/1.m4a"), encoding: .utf8)) == "one"
            && !fm.fileExists(atPath: backup.appendingPathComponent("Recordings").path), "it holds the songs without the recordings")
        check(world.contents(world.phone)["Artist/Album/1.m4a"] == "one", "the songs stay")
        let again = try LocalFolder.backup(scan?.files ?? [], from: world.phone, now: now)
        check(again.lastPathComponent == LocalFolder.backupStamp(now) + " 2", "a second backup in the same second gets a number")
    } catch {
        check(false, "the backup is made: \(error)")
    }
    world.cleanUp()
}

await libraryTests()

WebSync.testFolder = nil
WebSync.testStateFile = nil
if failures == 0 { print("foldersync: all checks passed") }
exit(failures == 0 ? 0 : 1)
