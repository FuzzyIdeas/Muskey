import Foundation

/// Why each removed song that is back at the end of a random library came back, for `STATS=1`.
nonisolated(unsafe) var reasons: [String: Int] = [:]

// One library on two Macs: another sync app keeps their folders in step, with a lag, and the iPhone syncs with whichever
// Mac answers. `meet` stands in for that sync app.

@MainActor final class LibraryWorld {
    let base = fm.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)").resolvingSymlinksInPath()
    lazy var phone = base.appendingPathComponent("iPhone")
    lazy var remote = Loopback(uploads: base.appendingPathComponent("Uploads"))
    var state = SyncState()
    var moves: [SyncMove] = []
    /// What both Macs had when they last met.
    private var met: [String: Data] = [:]
    /// The files that a device wrote since the Macs met, also with the content of before.
    private var touched: Set<String> = []

    init() {
        SyncPlanner.clockSlack = 0
        SyncPlanner.patience = 7 * 24 * 3600
        SyncPlanner.grace = 3600
        for name in ["iPhone", "studio", "laptop", "Trash", "Uploads"] {
            try! fm.createDirectory(at: base.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let trash = base.appendingPathComponent("Trash")
        WebSync.moveToTrash = { url in
            let moved = trash.appendingPathComponent(UUID().uuidString)
            try fm.moveItem(at: url, to: moved)
            return moved
        }
    }

    func cleanUp() { try? fm.removeItem(at: base) }

    func folder(_ device: String) -> URL { base.appendingPathComponent(device) }

    func use(_ mac: String) {
        WebSync.testFolder = folder(mac)
        WebSync.deviceID = logs ? twins ? "twin" : mac : nil
        WebSync.host = mac
        WebSync.testStateFile = base.appendingPathComponent("\(mac).json")
        WebSync.testRecordingsFolder = recordings || outside == mac ? base.appendingPathComponent("\(mac) recordings") : nil
    }

    /// The Macs keep logs, as older versions of Muskey didn't.
    var logs = true
    /// The logs come after the files, and before them with `meetLogs`.
    var lateLogs = false
    /// Both Macs have one id, as after a move to a new Mac.
    var twins = false
    /// The only Mac that keeps the recordings outside the folder that the Macs share.
    var outside: String?

    /// The Macs keep the recordings outside the folder that they share, as with the Music folder.
    var recordings = false

    @discardableResult
    func sync(_ mac: String, alike: String? = nil, standsInFor: String? = nil, answer: SyncAnswer? = nil) async throws -> SyncReport {
        use(mac)
        let trash = base.appendingPathComponent("Trash")
        var state = state
        defer { self.state = state }
        usleep(1500)
        let report = try await SyncRun.run(root: phone, remote: remote, state: &state, macID: mac, macName: mac, answer: answer, moves: moves,
                                           alike: alike, standsInFor: standsInFor) { url in
            let moved = trash.appendingPathComponent(UUID().uuidString)
            try fm.moveItem(at: url, to: moved)
            return moved
        }
        usleep(1500)
        // Syncthing takes the same bytes on both Macs for one version once they talk, which they do soon after.
        let a = raw("studio"), b = raw("laptop")
        if SyncPlanner.grace < 0, touched.contains(where: { a[$0.drop { $0 != "/" }.dropFirst().description] == b[$0.drop { $0 != "/" }.dropFirst().description] }) { swapLogs() }
        for path in Set(a.keys).union(b.keys).union(met.keys) where a[path] == b[path] {
            settleDates(path)
            met[path] = a[path]
            touched.subtract(["studio/" + path, "laptop/" + path])
        }
        return report
    }

    /// The Mac lists its folder without the iPhone, as it does every few hours.
    func list(_ mac: String) {
        use(mac)
        usleep(1500)
        _ = try? WebSync.list()
    }

    /// The iPhone lists its folder without a change of a Mac, as a sync with nothing to do leaves it.
    func note() {
        usleep(1500)
        guard let scan = LocalFolder.scan(phone, known: state.lastLocal) else { return }
        for entry in scan.files {
            if let old = state.lastLocal[entry.path], old.hash != entry.hash { state.outdate(entry.path, old.hash, current: entry.hash) }
        }
        state.noteReturned(scan.files, keys: Array(state.bases.keys), now: Date().timeIntervalSince1970)
        state.tombstones = SyncPlanner.tombstones(previous: state.lastLocal, current: scan.files, tombstones: state.tombstones, scanned: state.scanned, now: Date())
        state.lastLocal = Dictionary(uniqueKeysWithValues: scan.files.map { ($0.path, $0) })
        state.scanned = Date().timeIntervalSince1970
        usleep(1500)
    }

    /// Renames a folder in Finder or in the Files app, which leaves the dates of the files as they are.
    func rename(_ device: String, _ from: String, _ to: String) {
        usleep(1500)
        try! fm.moveItem(at: folder(device).appendingPathComponent(from), to: folder(device).appendingPathComponent(to))
    }

    func write(_ device: String, _ path: String, _ text: String) {
        touched.insert(device + "/" + path)
        usleep(1500)
        put(folder(device), path, Data(text.utf8), Date().timeIntervalSince1970)
        usleep(1500)
    }

    private func put(_ side: URL, _ path: String, _ data: Data, _ modified: Double) {
        let url = side.appendingPathComponent(path)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! data.write(to: url, options: .atomic)
        try! fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: url.path)
    }

    func remove(_ device: String, _ path: String) { try? fm.removeItem(at: folder(device).appendingPathComponent(path)) }

    /// A tag edit that moves the file, kept in the journal of the device that made it.
    func retag(_ device: String, _ from: String, _ to: String, _ text: String) {
        let old = folder(device).appendingPathComponent(from)
        let hash = ContentHash.of(old)
        if device == "iPhone" {
            try? fm.removeItem(at: old)
            write(device, to, text)
            moves.append(SyncMove(from: from, to: to, fromHash: hash, toHash: ContentHash.of(folder(device).appendingPathComponent(to)),
                                  date: Date().timeIntervalSince1970))
        } else {
            use(device)
            _ = try? WebSync.list()
            _ = try? WebSync.move(from, to: to, hash: hash ?? "", record: true)
            write(device, to, text)
        }
    }

    private func raw(_ device: String) -> [String: Data] {
        let root = folder(device)
        var result: [String: Data] = [:]
        for path in (try? fm.subpathsOfDirectory(atPath: root.path)) ?? [] {
            let url = root.appendingPathComponent(path)
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true, let data = try? Data(contentsOf: url) else { continue }
            result[path] = data
        }
        return result
    }

    /// Files that one Mac removed and the other changed before they met: the sync app keeps the changed one, as Syncthing
    /// does.
    private(set) var revived: Set<String> = []

    /// The Macs talk, and each has the log of the other from then on.
    private func swapLogs() {
        for (from, to) in [("studio", "laptop"), ("laptop", "studio")] {
            list(from)
            meetLogs(from, to)
        }
    }

    /// Only the log of a Mac reaches the other one.
    func meetLogs(_ from: String, _ to: String) {
        if logs {
            if let data = raw(from)["\(WebSync.logsFolder)/\(from).json"] { put(folder(to), "\(WebSync.logsFolder)/\(from).json", data, Date().timeIntervalSince1970) }
        }
    }

    /// Syncthing changes only the dates of a file that was written again on the other Mac with the same content.
    private func settleDates(_ path: String) {
        for (from, to) in [("studio", "laptop"), ("laptop", "studio")] where touched.contains(from + "/" + path) && !touched.contains(to + "/" + path) {
            let date = (try? fm.attributesOfItem(atPath: folder(from).appendingPathComponent(path).path))?[.modificationDate]
            if let date { try? fm.setAttributes([.modificationDate: date], ofItemAtPath: folder(to).appendingPathComponent(path).path) }
        }
    }

    /// The other sync app brings the two Macs in step: what one of them changed since they met is copied to the other
    /// with its date, and the newer of two changes wins.
    func meet() {
        usleep(1500)
        if SyncPlanner.grace < 0 {
            list("studio")
            list("laptop")
        }
        revived = []
        let a = raw("studio"), b = raw("laptop")
        func date(_ device: String, _ path: String) -> Double {
            let attributes = try? fm.attributesOfItem(atPath: folder(device).appendingPathComponent(path).path)
            return (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        }
        for path in Set(a.keys).union(b.keys) where a[path] == b[path] { settleDates(path) }
        for path in Set(a.keys).union(b.keys) where a[path] != b[path] {
            if lateLogs, path.hasPrefix(WebSync.logsFolder + "/") { continue }
            let studioChanged = a[path] != met[path] || touched.contains("studio/" + path), laptopChanged = b[path] != met[path] || touched.contains("laptop/" + path)
            let studioWins = studioChanged && (!laptopChanged || b[path] == nil || a[path] != nil && date("studio", path) >= date("laptop", path))
            let from = studioWins ? "studio" : "laptop", to = studioWins ? "laptop" : "studio"
            if studioChanged, laptopChanged, a[path] == nil || b[path] == nil { revived.insert(path) }
            if let data = studioWins ? a[path] : b[path] { put(folder(to), path, data, date(from, path)) } else { remove(to, path) }
        }
        met = raw("studio")
        touched = []
        usleep(1500)
        // A Mac that watches its folder sees what the sync app brought.
        if SyncPlanner.grace < 0 {
            list("studio")
            list("laptop")
        }
    }

    func texts(_ device: String) -> [String: String] {
        raw(device).filter { !$0.key.split(separator: "/").contains { $0.hasPrefix(".") } }.mapValues { String(data: $0, encoding: .utf8) ?? "" }
    }

    /// Ten songs on every device, each synced with both Macs, or with studio only.
    static func inStep(laptop: Bool = true, recordings: Bool = false) async throws -> LibraryWorld {
        let world = LibraryWorld()
        world.recordings = recordings
        for number in 1 ... 10 { world.write("studio", "Album/\(number).m4a", "song \(number)") }
        world.list("studio")
        world.meet()
        try await world.sync("studio")
        if laptop { try await world.sync("laptop") }
        return world
    }
}

@MainActor func libraryTests() async {
    func run(_ name: String, _ body: () async throws -> Void) async {
        do { try await body() } catch { check(false, "\(name): \(error)") }
    }

    await run("the id travels with the folder") {
        let world = try await LibraryWorld.inStep()
        check(Set((world.state.libraries ?? [:]).values).count == 1 && world.state.libraries?.count == 2, "both Macs give one library")
        check(world.texts("iPhone").count == 10 && !world.texts("iPhone").keys.contains { $0.contains("muskey") }, "the id file never reaches the iPhone")
        world.cleanUp()
    }

    await run("first sync with the second Mac") {
        let world = try await LibraryWorld.inStep(laptop: false)
        // studio changed after its sync, and laptop took the change over before studio went away.
        world.write("studio", "Album/1.m4a", "song 1, retagged")
        world.meet()
        // The iPhone's newer edit reached studio only.
        world.write("iPhone", "Album/2.m4a", "song 2, from the iPhone")
        try await world.sync("studio")
        world.write("studio", "Album/1.m4a", "song 1, retagged again")
        let report = try await world.sync("laptop", standsInFor: "studio")
        check(world.texts("laptop")["Album/2.m4a"] == "song 2, from the iPhone", "laptop is behind and gets the iPhone's file")
        check(world.texts("iPhone")["Album/2.m4a"] == "song 2, from the iPhone", "the edit isn't taken back")
        check(world.texts("iPhone").count == 10 && report.failures.isEmpty, "no song is kept twice: \(world.texts("iPhone").keys.sorted())")
        world.cleanUp()
    }

    await run("a newer version of the second Mac") {
        let world = try await LibraryWorld.inStep()
        world.write("studio", "Album/1.m4a", "second")
        try await world.sync("studio")
        world.write("studio", "Album/1.m4a", "third")
        world.meet()
        try await world.sync("laptop")
        check(world.texts("iPhone")["Album/1.m4a"] == "third" && world.texts("iPhone").count == 10, "the newer file comes down without a copy")
        world.cleanUp()
    }

    await run("an unexplained older file waits") {
        let world = try await LibraryWorld.inStep(laptop: false)
        world.write("laptop", "Album/1.m4a", "unknown")
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: world.folder("laptop").appendingPathComponent("Album/1.m4a").path)
        let report = try await world.sync("laptop", standsInFor: "studio")
        check(report.actions.isEmpty && world.texts("iPhone")["Album/1.m4a"] == "song 1" && world.texts("laptop")["Album/1.m4a"] == "unknown",
              "both are left alone: \(report.actions)")
        world.cleanUp()
    }

    for recordings in [false, true] {
        let path = recordings ? "Recordings/Memo.m4a" : "Album/1.m4a"
        func prepared() async throws -> LibraryWorld {
            let world = try await LibraryWorld.inStep(recordings: recordings)
            if recordings {
                world.write("iPhone", path, "memo")
                try await world.sync("studio")
                try await world.sync("laptop")
            }
            return world
        }
        func holds(_ world: LibraryWorld, _ mac: String) -> Bool {
            world.use(mac)
            return WebSync.resolve(path).map { fm.fileExists(atPath: $0.path) } ?? false
        }
        await run("removed on one Mac") {
            let world = try await prepared()
            world.use("studio")
            try fm.removeItem(at: WebSync.resolve(path)!)
            try await world.sync("studio")
            try await world.sync("laptop")
            world.meet()
            try await world.sync("studio")
            check(world.texts("iPhone")[path] == nil && !holds(world, "studio") && !holds(world, "laptop"), "\(path) removed on studio stays removed")
            world.cleanUp()
        }
        await run("removed on the iPhone") {
            let world = try await prepared()
            world.remove("iPhone", path)
            try await world.sync("studio")
            try await world.sync("laptop")
            world.meet()
            try await world.sync("studio")
            check(world.texts("iPhone")[path] == nil && !holds(world, "studio") && !holds(world, "laptop"), "\(path) removed on the iPhone stays removed")
            world.cleanUp()
        }
    }

    await run("removed on the iPhone before laptop synced with it") {
        let world = try await LibraryWorld.inStep()
        world.write("studio", "Album/New.m4a", "new")
        world.meet()
        try await world.sync("studio")
        world.remove("iPhone", "Album/New.m4a")
        try await world.sync("laptop")
        check(world.texts("iPhone")["Album/New.m4a"] == nil && world.texts("laptop")["Album/New.m4a"] == nil, "laptop removes a song it never synced")
        world.cleanUp()
    }

    await run("removed through the other sync app") {
        let world = try await LibraryWorld.inStep()
        world.write("studio", "Album/New.m4a", "new")
        world.meet()
        world.list("laptop")
        try await world.sync("studio")
        world.list("laptop")
        world.remove("studio", "Album/New.m4a")
        world.meet()
        world.list("laptop")
        try await world.sync("laptop")
        check(world.texts("iPhone")["Album/New.m4a"] == nil && world.texts("laptop")["Album/New.m4a"] == nil, "a song removed on studio doesn't come back")
        world.cleanUp()
    }

    await run("put back after a removal") {
        let world = try await LibraryWorld.inStep()
        world.remove("studio", "Album/1.m4a")
        try await world.sync("studio")
        world.write("studio", "Album/1.m4a", "song 1")
        world.remove("laptop", "Album/1.m4a")
        world.write("laptop", "Album/1.m4a", "song 1")
        try await world.sync("laptop")
        check(world.texts("iPhone")["Album/1.m4a"] == "song 1" && world.texts("laptop")["Album/1.m4a"] == "song 1", "a song put back stays")
        try await world.sync("studio")
        check(world.texts("studio")["Album/1.m4a"] == "song 1", "on studio too")
        world.cleanUp()
    }

    for device in ["studio", "iPhone"] {
        await run("a move on \(device)") {
            let world = try await LibraryWorld.inStep()
            world.retag(device, "Album/1.m4a", "Better Album/1.m4a", "song 1, better")
            try await world.sync("studio")
            try await world.sync("laptop")
            world.meet()
            try await world.sync("studio")
            for side in ["iPhone", "studio", "laptop"] {
                check(world.texts(side)["Better Album/1.m4a"] == "song 1, better" && world.texts(side).count == 10,
                      "a move on \(device) leaves one song on \(side): \(world.texts(side).keys.sorted())")
            }
            world.cleanUp()
        }
    }

    for device in ["studio", "iPhone"] {
        await run("a folder renamed and renamed back on \(device)") {
            let world = try await LibraryWorld.inStep()
            func sync(_ mac: String) async throws {
                if let stop = try await world.sync(mac).stop { try await world.sync(mac, answer: .remove(stop)) }
            }
            world.rename(device, "Album", "Album Y")
            try await sync("studio")
            world.rename(device, "Album Y", "Album")
            try await sync("studio")
            try await sync("laptop")
            world.meet()
            try await sync("studio")
            for side in ["iPhone", "studio", "laptop"] {
                check(world.texts(side)["Album/1.m4a"] == "song 1", "the album is still on \(side) after \(device) renamed it back: \(world.texts(side).keys.sorted())")
            }
            world.cleanUp()
        }
    }

    await run("a song put back while laptop is behind") {
        let world = try await LibraryWorld.inStep()
        world.remove("studio", "Album/1.m4a")
        world.meet()
        try await world.sync("studio")
        world.write("studio", "Album/1.m4a", "song 1")
        try await world.sync("studio")
        try await world.sync("laptop")
        try await world.sync("studio")
        for side in ["iPhone", "studio", "laptop"] { check(world.texts(side)["Album/1.m4a"] == "song 1", "the song put back is on \(side)") }
        world.cleanUp()
    }

    await run("an edit after a removal that is noticed late") {
        let world = try await LibraryWorld.inStep()
        world.remove("laptop", "Album/1.m4a")
        usleep(3000)
        world.write("studio", "Album/1.m4a", "song 1, edited later")
        try await world.sync("studio")
        try await world.sync("laptop")
        try await world.sync("studio")
        for side in ["iPhone", "studio", "laptop"] { check(world.texts(side)["Album/1.m4a"] == "song 1, edited later", "the later edit is on \(side)") }
        world.cleanUp()
    }

    await run("a removal that no device heard of for 40 days") {
        let world = try await LibraryWorld.inStep()
        world.remove("studio", "Album/1.m4a")
        world.use("studio")
        let later = Date().addingTimeInterval(40 * 24 * 3600)
        _ = try WebSync.list(served: false)
        let listing = try WebSync.list(now: later)
        check(listing.tombstones.map(\.path) == ["Album/1.m4a"], "the Mac still tells it")
        check(try WebSync.list(now: later.addingTimeInterval(31 * 24 * 3600)).tombstones.isEmpty, "and forgets it 30 days after a device heard of it")
        world.cleanUp()
    }

    await run("an edit before a move whose sync stopped") {
        // With one Mac.
        let world = try await LibraryWorld.inStep(laptop: false)
        let newer = "song 1, edited in place"
        world.write("iPhone", "Album/1.m4a", newer)
        world.retag("iPhone", "Album/1.m4a", "Better/1.m4a", newer)
        world.use("studio")
        _ = try WebSync.move("Album/1.m4a", to: "Better/1.m4a", hash: nil, record: true)
        try await world.sync("studio")
        check(world.texts("studio")["Better/1.m4a"] == newer && world.texts("iPhone")["Better/1.m4a"] == newer, "the newer tags stay")
        world.cleanUp()
    }

    await run("a picked Mac that changed its folder") {
        let world = try await LibraryWorld.inStep(laptop: false)
        // The person picked another folder on studio since, with a library of its own.
        for key in world.state.lastSync.keys { world.state.lastSync[key] = Date(timeIntervalSince1970: 1) }
        world.state.bases["studio/other"] = ["Other/1.m4a": "hash"]
        world.state.libraries?["studio/other"] = "another-library"
        world.state.lastSync["studio/other"] = Date()
        var refused = false
        do { try await world.sync("laptop", standsInFor: "studio") } catch SyncFailure.otherLibrary { refused = true }
        check(refused, "the Mac with the library of before doesn't stand in")
        world.cleanUp()
    }

    await run("an older version put back on a Mac") {
        let world = try await LibraryWorld.inStep()
        world.write("studio", "Album/1.m4a", "song 1, badly tagged")
        world.meet()
        try await world.sync("studio")
        try await world.sync("laptop")
        world.write("studio", "Album/1.m4a", "song 1")
        try await world.sync("studio")
        try await world.sync("laptop")
        world.meet()
        try await world.sync("studio")
        for side in ["iPhone", "studio", "laptop"] { check(world.texts(side)["Album/1.m4a"] == "song 1", "the restored version is on \(side)") }
        world.cleanUp()
    }

    for upload in [true, false] {
        await run("a song put back whose copy fails once") {
            let world = try await LibraryWorld.inStep()
            if upload {
                world.remove("studio", "Album/1.m4a")
                world.meet()
                try await world.sync("studio")
                world.write("studio", "Album/1.m4a", "song 1")
                try await world.sync("studio")
                world.state.returned = nil
                world.remote.failingUploads = 1
            } else {
                world.remove("iPhone", "Album/1.m4a")
                world.note()
                world.remove("laptop", "Album/1.m4a")
                world.write("laptop", "Album/1.m4a", "song 1")
                world.remote.failingDownloads = 1
            }
            let report = try await world.sync("laptop")
            check(report.failures.count == 1, "the copy failed")
            try await world.sync("laptop")
            check(world.texts("iPhone")["Album/1.m4a"] == "song 1" && world.texts("laptop")["Album/1.m4a"] == "song 1", "the next sync copies it (upload: \(upload))")
            world.cleanUp()
        }
    }

    await run("two Macs kept alike by the iPhone alone") {
        let world = try await LibraryWorld.inStep()
        for (index, key) in (world.state.libraries ?? [:]).keys.sorted().enumerated() { world.state.libraries?[key] = "library-\(index)-of-its-own" }
        try Data(#"{"id":"library-of-laptop-alone"}"#.utf8).write(to: world.folder("laptop").appendingPathComponent(WebSync.libraryFile))
        world.remove("iPhone", "Album/1.m4a")
        try await world.sync("studio")
        try await world.sync("laptop", alike: "studio")
        check(Set((world.state.libraries ?? [:]).values).count == 2, "two ids stay two libraries")
        world.cleanUp()
    }

    await run("a copy of the id with other songs") {
        let world = try await LibraryWorld.inStep(laptop: false)
        for number in 1 ... 10 { world.write("laptop", "Album/\(number).m4a", "another song \(number)") }
        var refused = false
        do { try await world.sync("laptop", standsInFor: "studio") } catch SyncFailure.otherLibrary { refused = true }
        check(refused && world.texts("iPhone")["Album/1.m4a"] == "song 1" && world.texts("laptop")["Album/1.m4a"] == "another song 1",
              "a stand-in with other songs does nothing")
        world.cleanUp()
    }

    await run("a Mac from before the ids") {
        let world = try await LibraryWorld.inStep(laptop: false)
        // studio's sync came from an older Muskey.
        world.state.libraries = nil
        world.write("iPhone", "Album/3.m4a", "song 3, edited")
        try await world.sync("studio")
        world.state.libraries = nil
        try await world.sync("laptop", alike: "studio")
        check(world.state.libraries?.count == 2 && Set((world.state.libraries ?? [:]).values).count == 1, "the files show the same library")
        check(world.texts("laptop")["Album/3.m4a"] == "song 3, edited" && world.texts("iPhone").count == 10, "laptop gets the edit without a copy")
        try Data(#"{"id":"library-of-studio-alone"}"#.utf8).write(to: world.folder("studio").appendingPathComponent(WebSync.libraryFile))
        try await world.sync("studio")
        check(Set((world.state.libraries ?? [:]).values).count == 2, "a Mac that names another library later goes alone")
        world.cleanUp()
    }

    await run("two ids that meet") {
        let world = try await LibraryWorld.inStep()
        let file = world.folder("laptop").appendingPathComponent(WebSync.libraryFile)
        try Data(#"{"id":"another-id-of-the-library"}"#.utf8).write(to: file)
        try await world.sync("laptop")
        check(Set((world.state.libraries ?? [:]).values) == ["another-id-of-the-library"], "studio goes along with the new id")
        try Data("broken".utf8).write(to: file)
        try await world.sync("laptop")
        check(world.state.libraries?.values.first == "another-id-of-the-library" && (try? String(contentsOf: file, encoding: .utf8)) == "broken",
              "a file that can't be read is never replaced")
        world.cleanUp()
    }

    for logs in [true, false] {
        await run("a song removed on the iPhone while studio goes away") {
            let world = try await LibraryWorld.inStep()
            world.logs = logs
            try await world.sync("studio")
            try await world.sync("laptop")
            world.remove("iPhone", "Album/1.m4a")
            try await world.sync("studio")
            // studio is off before the Macs meet, and laptop still has the song.
            try await world.sync("laptop")
            check(world.texts("laptop")["Album/1.m4a"] == "song 1", "the removal waits for the other Mac first")
            SyncPlanner.grace = -1
            try await world.sync("laptop")
            check((world.texts("laptop")["Album/1.m4a"] == nil) == logs, "laptop removes it once the logs had their time, and only with logs (\(logs))")
            check(world.texts("iPhone")["Album/1.m4a"] == nil, "it doesn't come back to the iPhone")
            world.meet()
            try await world.sync("studio")
            for side in ["iPhone", "studio", "laptop"] { check(world.texts(side)["Album/1.m4a"] == nil, "it is gone from \(side) after the Macs met") }
            world.cleanUp()
        }
    }

    await run("a song put back on studio while it is away") {
        let world = try await LibraryWorld.inStep()
        world.remove("iPhone", "Album/1.m4a")
        try await world.sync("studio")
        world.list("studio")
        world.write("studio", "Album/1.m4a", "song 1")
        world.list("studio")
        SyncPlanner.grace = -1
        world.logs = true
        do {
            world.use("laptop")
            try await world.sync("laptop")
        }
        world.meet()
        try await world.sync("laptop")
        try await world.sync("studio")
        for side in ["iPhone", "studio", "laptop"] { check(world.texts(side)["Album/1.m4a"] == "song 1", "the song put back is on \(side)") }
        world.cleanUp()
    }

    await run("a song that comes from a Mac that is behind") {
        let world = try await LibraryWorld.inStep()
        world.write("studio", "Album/New.m4a", "new")
        world.list("studio")
        world.meet()
        world.list("laptop")
        world.remove("laptop", "Album/New.m4a")
        // The iPhone gets the song from studio after laptop removed it.
        world.list("laptop")
        try await world.sync("studio")
        check(world.texts("iPhone")["Album/New.m4a"] == "new", "it comes to the iPhone")
        try await world.sync("laptop")
        check(world.texts("laptop")["Album/New.m4a"] == nil && world.texts("iPhone")["Album/New.m4a"] == nil, "the removal on laptop counts")
        world.cleanUp()
    }

    await run("an older version that reaches laptop late") {
        let world = try await LibraryWorld.inStep()
        world.write("studio", "Album/1.m4a", "second")
        try await world.sync("studio")
        world.write("iPhone", "Album/1.m4a", "third")
        world.meet()
        world.list("laptop")
        try await world.sync("studio")
        let report = try await world.sync("laptop")
        check(report.actions == [.upload("Album/1.m4a")] && world.texts("laptop")["Album/1.m4a"] == "third", "laptop gets the newer one at once: \(report.actions)")
        check(world.texts("iPhone").count == 10, "without a copy")
        world.cleanUp()
    }

    await run("a song put back on studio while its Muskey is closed") {
        let world = try await LibraryWorld.inStep()
        world.lateLogs = true
        world.remove("iPhone", "Album/1.m4a")
        try await world.sync("studio")
        try await world.sync("laptop")
        world.write("studio", "Album/1.m4a", "song 1")
        world.meet()
        SyncPlanner.grace = 0.0001
        try await world.sync("laptop")
        check(world.texts("laptop")["Album/1.m4a"] == "song 1", "laptop, where only its dates changed, keeps it")
        world.meet()
        check(world.texts("studio")["Album/1.m4a"] == "song 1", "and studio too")
        world.cleanUp()
    }

    await run("a song put on laptop, which has only the log of studio") {
        let world = try await LibraryWorld.inStep()
        world.write("studio", "Album/New.m4a", "new")
        world.list("studio")
        world.meetLogs("studio", "laptop")
        try await world.sync("studio")
        world.remove("iPhone", "Album/New.m4a")
        try await world.sync("studio")
        world.write("laptop", "Album/New.m4a", "new")
        try await world.sync("laptop")
        SyncPlanner.grace = 0.0001
        try await world.sync("laptop")
        check(world.texts("laptop")["Album/New.m4a"] == "new", "it stays")
        world.cleanUp()
    }

    await run("removals while a Mac that is gone left its log") {
        let world = try await LibraryWorld.inStep()
        let path = "Album/1.m4a"
        world.remove("laptop", path)
        world.list("laptop")
        world.meet()
        try await world.sync("studio")
        world.write("studio", path, "song 1")
        world.list("studio")
        try await world.sync("studio")
        check(world.texts("iPhone")[path] == "song 1", "the song put back comes to the iPhone")
        world.remove("studio", path)
        try await world.sync("studio")
        check(world.texts("iPhone")[path] == nil && world.texts("studio")[path] == nil, "and its second removal counts")
        world.cleanUp()
    }

    await run("an album renamed on studio whose log comes before its files") {
        let world = try await LibraryWorld.inStep()
        for number in 1 ... 2 { world.write("studio", "New/\(number).m4a", "new \(number)") }
        try await world.sync("studio")
        world.rename("studio", "New", "Newer")
        world.list("studio")
        world.meetLogs("studio", "laptop")
        try await world.sync("laptop")
        check(world.texts("iPhone")["New/1.m4a"] == "new 1", "the iPhone keeps the only copies that it can reach")
        world.meet()
        for mac in ["studio", "laptop", "studio"] { try await world.sync(mac) }
        check(world.texts("iPhone")["Newer/1.m4a"] == "new 1" && world.texts("iPhone")["Newer/2.m4a"] == "new 2", "the renamed album is there after")
        world.cleanUp()
    }

    await run("two Macs with one id") {
        let world = try await LibraryWorld.inStep()
        world.twins = true
        let file = "\(WebSync.logsFolder)/twin.json"
        world.list("studio")
        let first = try Data(contentsOf: world.folder("studio").appendingPathComponent(file))
        world.meetLogs("studio", "laptop")
        try? fm.createDirectory(at: world.folder("laptop").appendingPathComponent(WebSync.logsFolder), withIntermediateDirectories: true)
        try first.write(to: world.folder("laptop").appendingPathComponent(file))
        world.write("laptop", "Album/L.m4a", "l")
        world.use("laptop")
        check(try WebSync.list().logs == nil, "the second one keeps no log")
        check(try Data(contentsOf: world.folder("laptop").appendingPathComponent(file)) == first, "and leaves the one of the first")
        check(try WebSync.list(now: Date().addingTimeInterval(4 * 24 * 3600)).logs?["twin"] != nil, "until the first one is gone")
        world.cleanUp()
    }

    await run("a log with more files than it keeps") {
        let world = try await LibraryWorld.inStep()
        WebSync.logLimit = 5
        defer { WebSync.logLimit = 4000 }
        for number in 1 ... 12 { world.write("studio", "Many/\(number).m4a", "\(number)") }
        world.use("studio")
        let log = try WebSync.list().logs?["studio"]
        check(log?.here.count == 5 && log?.here["Many/12.m4a"] != nil, "the latest files are in it: \(log?.here.keys.sorted() ?? [])")
        let file = world.folder("studio").appendingPathComponent("\(WebSync.logsFolder)/studio.json")
        let written = try fm.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        _ = try WebSync.list()
        check(try fm.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber == written, "it isn't written again without a change")
        world.cleanUp()
    }

    await run("only studio keeps its recordings outside the folder") {
        let world = try await LibraryWorld.inStep()
        world.outside = "studio"
        let path = "Recordings/Memo.m4a"
        world.write("iPhone", path, "memo")
        try await world.sync("laptop")
        world.list("laptop")
        world.meet()
        world.list("studio")
        world.meet()
        world.list("laptop")
        for mac in ["laptop", "studio", "laptop", "studio"] { try await world.sync(mac) }
        check(world.texts("iPhone")[path] == "memo", "the recording stays on the iPhone")
        world.use("studio")
        check(WebSync.resolve(path).map { fm.fileExists(atPath: $0.path) } == true, "and on studio")
        world.cleanUp()
    }

    for order in [["laptop", "studio"], ["studio", "laptop"]] {
        await run("a recording of laptop that studio takes out of the folder") {
            let world = try await LibraryWorld.inStep()
            world.outside = "studio"
            let path = "Recordings/Mic.m4a"
            world.write("laptop", path, "mic")
            world.list("laptop")
            world.meet()
            world.list("studio")
            world.meetLogs("studio", "laptop")
            // Something else changes on laptop before the removal comes.
            world.list("laptop")
            world.meet()
            world.list("laptop")
            for mac in order + order { try await world.sync(mac) }
            check(world.texts("iPhone")[path] == "mic", "the iPhone gets it with \(order[0]) first")
            world.use("studio")
            check(WebSync.resolve(path).map { fm.fileExists(atPath: $0.path) } == true, "and studio keeps it")
            world.cleanUp()
        }
    }

    await run("an older version put back on laptop, whose log is cut") {
        let world = try await LibraryWorld.inStep()
        WebSync.logLimit = 3
        defer { WebSync.logLimit = 4000 }
        world.write("studio", "Album/1.m4a", "edited")
        world.list("studio")
        try await world.sync("studio")
        world.meet()
        world.list("laptop")
        world.write("laptop", "Album/1.m4a", "song 1")
        world.list("laptop")
        for number in 2 ... 6 { world.write("laptop", "Album/\(number).m4a", "retagged \(number)") }
        world.list("laptop")
        try await world.sync("laptop")
        check(world.texts("laptop")["Album/1.m4a"] == "song 1", "the iPhone doesn't replace it")
        world.cleanUp()
    }

    await run("a song moved by a tag edit on studio whose log comes before its files") {
        let world = try await LibraryWorld.inStep()
        world.write("studio", "New/1.m4a", "new")
        try await world.sync("studio")
        world.retag("studio", "New/1.m4a", "Newer/1.m4a", "new, tagged")
        world.list("studio")
        world.meetLogs("studio", "laptop")
        try await world.sync("laptop")
        check(world.texts("iPhone")["New/1.m4a"] == "new", "the iPhone keeps the song")
        world.cleanUp()
    }

    await run("a log that can't be read") {
        let world = try await LibraryWorld.inStep()
        let folder = world.folder("laptop").appendingPathComponent(WebSync.logsFolder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: folder.appendingPathComponent("studio.json"))
        try Data("{}".utf8).write(to: folder.appendingPathComponent("studio.sync-conflict-20260101-000000-ABC.json"))
        world.use("laptop")
        check(Set(try WebSync.list().logs?.keys.map { $0 } ?? []) == ["laptop"], "it is left out")
        check((try? String(contentsOf: folder.appendingPathComponent("studio.json"), encoding: .utf8)) == "broken", "and never written over")
        check(world.texts("laptop").keys.allSatisfy { !$0.contains("json") }, "the logs aren't songs")
        world.cleanUp()
    }

    await run("a removal known to the second") {
        let world = try await LibraryWorld.inStep()
        world.use("studio")
        let hour = Date().addingTimeInterval(3600)
        _ = try WebSync.list(served: false)
        world.remove("studio", "Album/1.m4a")
        try fm.setAttributes([.modificationDate: hour], ofItemAtPath: world.folder("studio").appendingPathComponent("Album").path)
        let removal = try WebSync.list(now: hour.addingTimeInterval(5), quiet: hour.timeIntervalSince1970).tombstones.first
        check(abs((removal?.seen ?? 0) - hour.timeIntervalSince1970) < 2, "the file was there until the first event")
        world.remove("studio", "Album/2.m4a")
        try fm.setAttributes([.modificationDate: hour.addingTimeInterval(60)], ofItemAtPath: world.folder("studio").appendingPathComponent("Album").path)
        let late = try WebSync.list(now: hour.addingTimeInterval(7200), quiet: hour.timeIntervalSince1970 + 7000).tombstones.first { $0.path == "Album/2.m4a" }
        check((late?.seen ?? 0) < hour.timeIntervalSince1970 + 61, "an event that comes hours late, after a sleep, doesn't move the removal")
        world.cleanUp()
    }

    await run("a state from an older app") {
        let old = #"{"lastLocal":{},"tombstones":{},"bases":{"mac/1":{"a":"b"}},"lastSync":{}}"#
        let state = try JSONDecoder().decode(SyncState.self, from: Data(old.utf8))
        check(state.bases["mac/1"] == ["a": "b"] && state.libraries == nil, "it still decodes")
    }

    await randomLibraries()
}

/// Random edits, removals, moves, songs put back, renamed folders and new songs on the three devices, while the Macs meet
/// and the iPhone syncs at random. At the end the three devices hold the same songs, and the last content that was
/// written under a path is there.
///
/// In half of the runs every device lists its folder at each change, and works only on current songs. There the songs
/// must be exactly the right ones: none comes back and none is kept twice, apart from what no device could know. In the
/// other half, the devices notice changes only in a sync and edit songs that others changed or removed meanwhile, where
/// only a lost song is a failure.
@MainActor func randomLibraries() async {
    var generator = SystemRandomNumberGenerator()
    let environment = ProcessInfo.processInfo.environment
    let seeds: [UInt64] = environment["SEED"].flatMap(UInt64.init).map { [$0] }
        ?? (0 ..< (environment["RANDOM_LIBRARIES"].flatMap(Int.init) ?? 40)).map { _ in generator.next() }
    var bad = 0, back = 0, unseen = 0
    // Songs that someone removed last and that are there at the end, songs kept twice, and paths that still waited after
    // everything had met.
    var extra = 0, twice = 0, late = 0, songs = 0
    for seed in seeds {
        var random = Splitmix(state: seed)
        let exact = seed % 2 == 0
        var log: [String] = [exact ? "exact" : "loose"], wrong: [String] = []
        do {
            let world = try await LibraryWorld.inStep()
            // The Macs always meet with their logs here, so in some runs nothing waits for one. Others have no logs.
            if seed / 2 % 3 == 0 { SyncPlanner.grace = -1 }
            world.logs = seed / 2 % 5 != 0
            world.lateLogs = SyncPlanner.grace > 0 && seed / 2 % 7 < 3
            var truth = world.texts("studio"), next = 0
            let devices = ["iPhone", "studio", "laptop"]
            var gone: [String: String] = [:]
            // The devices that know of each removal. A removed song that is sent while neither side knows of the removal
            // may stay or go, the same on every device.
            var aware: [String: Set<String>] = [:], either: Set<String> = []
            var why: [String: String] = [:]
            // Contents that someone edited or removed under any name, such as a copy kept after a conflict.
            var overwritten: Set<String> = []
            var versions: [String: String] = [:]
            // Contents that someone put back.
            var restored: Set<String> = []
            // Every content that the iPhone had. A version that it never had is kept rather than removed or replaced.
            var seen = Set(truth.values)
            func notice(_ device: String) {
                guard exact else { return }
                if device == "iPhone" { world.note() } else { world.list(device) }
            }
            func set(_ path: String, _ text: String) {
                truth[path] = text
                aware[path] = nil
                either.remove(path); why[path] = nil
            }
            func drop(_ path: String, _ device: String) {
                if let text = truth[path] { gone[path] = text }
                truth[path] = nil
                aware[path] = [device]
                either.remove(path); why[path] = nil
            }
            func meet() {
                let before = ["studio": world.texts("studio"), "laptop": world.texts("laptop")]
                let had = before.mapValues { Set($0.keys) }
                world.meet()
                // A song that reaches a Mac after it was removed elsewhere looks like one that was put back, and stays.
                for mac in ["studio", "laptop"] {
                    for (path, text) in world.texts(mac) where truth[path] == nil && before[mac]![path] != text { either.insert(path); why[path] = why[path] ?? "arrives-by-app" }
                }
                if exact {
                    world.list("studio")
                    world.list("laptop")
                }
                // Syncthing keeps a changed file over a removal made apart. A wrong upload of the iPhone's is counted when it
                // happens (`synced`), so this hides none.
                for path in world.revived where truth[path] == nil { either.insert(path); why[path] = why[path] ?? "revived" }
                for (path, known) in aware {
                    for (mac, other) in [("studio", "laptop"), ("laptop", "studio")] where known.contains(mac) {
                        if !had[mac]!.contains(path), had[other]!.contains(path), world.texts(mac)[path] != nil { either.insert(path); why[path] = why[path] ?? "undone-by-app" }
                        // A Mac sees a removal only of a file that it had.
                        if had[other]!.contains(path) { aware[path]!.insert(other) }
                    }
                }
            }
            func sync(_ mac: String) async throws {
                // The first removal of a song that was put back isn't taken.
                for path in (world.state.returned ?? [:]).filter({ $0.key.hasPrefix(mac + "/") }).flatMap(\.value.keys) where truth[path] == nil { either.insert(path); why[path] = why[path] ?? "returned" }
                var report = try await world.sync(mac)
                log.append("sync \(mac) \(report.actions)")
                if let stop = report.stop {
                    report = try await world.sync(mac, answer: exact || seed % 3 == 0 ? .remove(stop) : .keep(stop))
                    log.append("answered \(report.actions)")
                }
                let phone = world.texts("iPhone")
                for action in report.actions {
                    let path = action.path
                    let unseen = phone[path].map { !seen.contains($0) } == true
                    let known = aware[path].map { $0.contains("iPhone") || $0.contains(mac) } == true
                    switch action {
                    case .upload where truth[path] == nil, .download where truth[path] == nil:
                        if either.contains(path) { continue }
                        if known, !unseen { wrong.append("\(path) came back with \(mac)") }
                        either.insert(path); why[path] = why[path] ?? (known ? (unseen ? "known-unseen" : "known-back") : "nobody-knew")
                    case let .conflict(_, keptAs):
                        if phone[keptAs].map({ !seen.contains($0) }) == true { either.insert(keptAs) }
                    default: break
                    }
                }
                seen.formUnion(phone.values)
                for (path, known) in aware where known.contains("iPhone") || known.contains(mac) { aware[path] = known.union(["iPhone", mac]) }
            }
            for _ in 0 ..< 25 {
                next += 1
                seen.formUnion(world.texts("iPhone").values)
                let device = devices.randomElement(using: &random)!
                let here = world.texts(device)
                let current = here.keys.filter { !exact || here[$0] == truth[$0] }.sorted()
                switch Int.random(in: 0 ..< 14, using: &random) {
                case 0:
                    world.write(device, "New/\(next).m4a", "new \(next)")
                    set("New/\(next).m4a", "new \(next)")
                    log.append("\(device) adds New/\(next)")
                case 1, 2:
                    guard let path = current.randomElement(using: &random) else { continue }
                    overwritten.insert(here[path]!)
                    versions[path] = here[path]!
                    world.write(device, path, "edit \(next)")
                    set(path, "edit \(next)")
                    log.append("\(device) edits \(path) \(next)")
                case 3:
                    guard let path = current.randomElement(using: &random) else { continue }
                    notice(device)
                    overwritten.insert(here[path]!)
                    world.remove(device, path)
                    drop(path, device)
                    log.append("\(device) removes \(path)")
                case 4:
                    guard let path = current.randomElement(using: &random) else { continue }
                    let to = "Moved/\(next).m4a"
                    notice(device)
                    overwritten.insert(here[path]!)
                    world.retag(device, path, to, "moved \(next)")
                    drop(path, device)
                    set(to, "moved \(next)")
                    log.append("\(device) moves \(path) to \(to)")
                case 5:
                    // A copy put on one Mac while the other one still has the same song can't be told from what the sync app brings.
                    let other = device == "iPhone" || !exact ? [:] : world.texts(device == "studio" ? "laptop" : "studio")
                    guard let path = gone.keys.filter({ truth[$0] == nil && here[$0] == nil && other[$0] == nil }).sorted().randomElement(using: &random) else { continue }
                    world.write(device, path, gone[path]!)
                    overwritten.remove(gone[path]!)
                    restored.insert(gone[path]!)
                    set(path, gone[path]!)
                    log.append("\(device) puts \(path) back")
                case 6:
                    let from = ["Album", "Moved", "New", "Album Y", "Moved Y", "New Y"].randomElement(using: &random)!
                    let to = from.hasSuffix(" Y") ? String(from.dropLast(2)) : from + " Y"
                    let inside = here.keys.filter { $0.hasPrefix(from + "/") }, all = truth.keys.filter { $0.hasPrefix(from + "/") }
                    guard !inside.isEmpty, !fm.fileExists(atPath: world.folder(device).appendingPathComponent(to).path),
                          !exact || Set(inside) == Set(all) && inside.allSatisfy({ here[$0] == truth[$0] })
                    else { continue }
                    notice(device)
                    world.rename(device, from, to)
                    for path in inside {
                        drop(path, device)
                        set(to + path.dropFirst(from.count), here[path]!)
                    }
                    log.append("\(device) renames \(from) to \(to)")
                case 10 where !exact:
                    // The next copy fails, as when iOS ends the background time or the network drops.
                    if Bool.random(using: &random) { world.remote.failingUploads = 1 } else { world.remote.failingDownloads = 1 }
                    log.append("a copy will fail")
                    continue
                case 11 where !exact:
                    // An older version is put back over the song that is there.
                    // One that goes back to what the last sync left didn't change for the iPhone, with one Mac too.
                    let left = Set(world.state.lastLocal.values.map(\.hash))
                    guard let path = current.filter({ path in
                        guard let old = versions[path], old != here[path] else { return false }
                        let file = world.base.appendingPathComponent("version")
                        try? Data(old.utf8).write(to: file)
                        // While the other Mac still has that version, nothing tells it apart from one that is behind.
                        if device != "iPhone", world.texts(device == "studio" ? "laptop" : "studio")[path] == old { return false }
                        return device != "iPhone" || !left.contains(ContentHash.of(file) ?? "")
                    }).randomElement(using: &random) else { continue }
                    overwritten.insert(here[path]!)
                    world.write(device, path, versions[path]!)
                    set(path, versions[path]!)
                    overwritten.remove(versions[path]!)
                    restored.insert(versions[path]!)
                    log.append("\(device) puts the older \(path) back: \(versions[path]!)")
                case 7, 8, 9:
                    meet()
                    log.append("meet")
                    continue
                default:
                    try await sync(Bool.random(using: &random) ? "studio" : "laptop")
                    continue
                }
                notice(device)
            }
            world.remote.failingUploads = 0
            world.remote.failingDownloads = 0
            world.lateLogs = false
            for round in 0 ..< 6 {
                // What still waits after everything has met waits no longer.
                if round == 4 {
                    late += Set((world.state.waiting ?? [:]).values.flatMap(\.keys)).count
                    SyncPlanner.patience = -1
                    SyncPlanner.grace = -1
                }
                for mac in ["studio", "laptop"] {
                    try await sync(mac)
                    meet()
                }
            }
            let ends = devices.map { world.texts($0) }
            if Set(ends).count > 1 { wrong.append("the devices differ") }
            if exact {
                songs += truth.count
                let copies = ends[0].keys.filter { $0.contains("(studio") || $0.contains("(laptop") }
                twice += copies.count
                if environment["SHOW"] != nil {
                    for copy in copies { print("X twice \(copy.split(separator: "/").last!.prefix { $0 != " " && $0 != "." }) seed \(seed) \(copy) \n  " + log.joined(separator: "\n  ")) }
                }
                for p in ends[0].keys where truth[p] == nil && !copies.contains(p) { reasons["X-" + (why[p] ?? "none"), default: 0] += 1; if environment["SHOW"] != nil { print("X \(why[p] ?? "none") \(p) seed \(seed)\n  " + log.filter { $0.contains(p) || $0 == "meet" || p.hasPrefix("Album") && $0.contains("renames") }.joined(separator: "\n  ")) } }
                extra += ends[0].keys.filter { truth[$0] == nil && !copies.contains($0) }.count
                for (path, text) in truth where ends[0][path] != text && !either.contains(path) { wrong.append("lost \(path)=\(text)") }
                for (path, text) in ends[0] where truth[path] == nil && !either.contains(path) { wrong.append("extra \(path)=\(text)") }
            } else {
                wrong = wrong.filter { !$0.contains("came back") }
                for (path, text) in truth where !ends[0].values.contains(text) && !overwritten.contains(text) { wrong.append("lost \(path)=\(text)") }
            }
            // The order of a removal and a copy isn't always sure, and then the song stays. That has to be rare.
            if wrong.contains(where: { $0.contains("came back") }) { back += 1 }
            wrong.removeAll { $0.contains("came back") }
            // A song that was removed and put back between two syncs reads as one that never left, with one Mac too, so a
            // removal on another device takes it to the Trash.
            if !exact {
                let unnoticed = wrong.filter { line in line.hasPrefix("lost") && restored.contains { line.hasSuffix("=" + $0) } }
                if !unnoticed.isEmpty { unseen += 1 }
                if environment["SHOW"] != nil {
                    for line in unnoticed {
                        let path = line.dropFirst(5).prefix { $0 != "=" }
                        print("X lost \(path) seed \(seed) \(line) grace \(SyncPlanner.grace)\n  " + log.filter { $0.contains(path) || $0 == "meet" || $0.contains("renames") || $0.contains("fail") || $0.hasPrefix("sync") || $0.hasPrefix("answered") }.joined(separator: "\n  "))
                    }
                }
                wrong.removeAll(where: unnoticed.contains)
            }
            if !wrong.isEmpty {
                bad += 1
                if bad <= 3 { print("seed \(seed)\n  " + (log + wrong).joined(separator: "\n  ").replacingOccurrences(of: "main.SyncAction.", with: "")) }
            }
            world.cleanUp()
        } catch {
            check(false, "random library \(seed): \(error)")
        }
    }
    if environment["STATS"] != nil {
        print("STATS runs=\(seeds.count) back=\(back) unseen=\(unseen) bad=\(bad) extra=\(extra) twice=\(twice) late=\(late) songs=\(songs) " + reasons.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
    }
    check(extra <= 8 + seeds.count / 10, "\(extra) removed songs are there at the end of \(seeds.count) random libraries")
    check(twice <= 2 + seeds.count / 40, "\(twice) songs are kept twice at the end of \(seeds.count) random libraries")
    check(back <= 1 + seeds.count / 100, "a removed song came back in \(back) of \(seeds.count) random libraries")
    check(unseen <= 1 + seeds.count / 50, "a song put back was removed in \(unseen) of \(seeds.count) random libraries")
    check(bad == 0, "\(bad) of \(seeds.count) random libraries ended wrong")
}

struct Splitmix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
