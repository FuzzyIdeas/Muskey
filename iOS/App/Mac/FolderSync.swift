import Darwin
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "FolderSync")

/// A file of a synced folder: its path inside the folder, size, date and content hash.
struct SyncEntry: Codable, Hashable, Sendable {
    var path: String
    var size: Int64
    /// Seconds since 1970.
    var modified: Double
    var hash: String
    /// When the file's attributes last changed, and its file number. With the size and the date, they tell whether the
    /// hash of the last listing still holds: an app that keeps the date while it changes a file still changes them.
    var changed: Double?
    var inode: UInt64?
    /// For an M4A, the length of the bytes before its `moov` atom when that atom is the last one, and their content
    /// hash (`FileClone.prefix`). The clones of one song with tags of their own share it, so a file that the other side
    /// has with the same prefix identity is cloned and only the bytes after the prefix are sent. 0 and no hash for an
    /// M4A laid out otherwise; nil for other files, for an M4A that a listing didn't look at yet, and from older Macs.
    var prefix: Int64?
    var prefixHash: String?
    /// When this content came to this path at the latest (`FileArrivals`), by the clock of its side. Missing from older
    /// Macs.
    var arrived: Double?
    /// When this content came to this path on the first device that had it, when the file is a copy that a sync made. A Mac
    /// that was behind may hand on a song long after another one removed it, and `arrived` alone would make the song look
    /// put back. `arrived` counts without one.
    var born: Double?
    var origin: Double? { born ?? arrived }

    /// An M4A with its prefix identity, read once: an entry of the last listing keeps it while the file stays the same.
    func withPrefix(_ url: URL) -> SyncEntry {
        guard prefix == nil, FileClone.isMP4(path) else { return self }
        var entry = self
        let found = FileClone.prefix(of: url)
        entry.prefix = found?.length ?? 0
        entry.prefixHash = found?.hash
        return entry
    }
}

/// The files of one side of a sync by content hash and by prefix identity, which tell the side that receives a file
/// that it has the same song already, under another path or with other tags.
struct SyncIndex {
    private var files: [String: SyncEntry] = [:]
    private var byHash: [String: Set<String>] = [:]
    private var byPrefix: [String: Set<String>] = [:]

    init(_ entries: [SyncEntry]) {
        for entry in entries { add(entry) }
    }

    /// The file at `entry.path` has the content of `entry` now.
    mutating func add(_ entry: SyncEntry) {
        remove(entry.path)
        files[entry.path] = entry
        byHash[entry.hash, default: []].insert(entry.path)
        if let key = Self.prefixKey(entry) { byPrefix[key, default: []].insert(entry.path) }
    }

    mutating func remove(_ path: String) {
        guard let old = files.removeValue(forKey: path) else { return }
        byHash[old.hash]?.remove(path)
        if let key = Self.prefixKey(old) { byPrefix[key]?.remove(path) }
    }

    /// A file at another path than `path` with the content hash `hash`.
    func path(hash: String, other path: String) -> String? {
        byHash[hash]?.filter { $0 != path }.min()
    }

    /// A file with the prefix identity of `entry`: the one at `entry.path` first, since a tag edit keeps the path.
    func base(for entry: SyncEntry) -> String? {
        guard let key = Self.prefixKey(entry), let paths = byPrefix[key], !paths.isEmpty else { return nil }
        return paths.contains(entry.path) ? entry.path : paths.min()
    }

    private static func prefixKey(_ entry: SyncEntry) -> String? {
        guard let prefix = entry.prefix, prefix > 0, let hash = entry.prefixHash else { return nil }
        return "\(prefix) \(hash)"
    }
}

/// A file that was removed from one side, kept for 30 days so the other side removes its copy instead of sending it
/// back.
struct SyncTombstone: Codable, Hashable, Sendable {
    var path: String
    /// Seconds since 1970.
    var deleted: Double
    var hash: String?
    /// The last time that the file was known to be there: the removal came after it, and at `deleted` at the latest.
    /// Nil when nobody knows.
    var seen: Double?
    /// A Mac of the library knows of the removal, so the sync app between the Macs brings it to the others.
    var told: Bool?
}

/// What happened to the files of the Synced folder on one Mac, from a file inside the folder that the sync app between the
/// Macs copies (`WebSync.Log`). It holds only paths where something changed.
struct SyncLog: Codable, Hashable, Sendable {
    struct Version: Codable, Hashable, Sendable {
        var hash: String
        var arrived: Double?
        var seen: Double?
        var gone: Double
    }

    struct File: Codable, Hashable, Sendable {
        var hash: String
        var arrived: Double?
    }

    var since: Double
    var past: [String: [Version]]
    var here: [String: File]
    /// Recordings that the Mac took out of the shared folder, which the other Macs see removed.
    var adopted: [String: Adopted]?
    /// When the log was written, at least once a day while the Mac's Muskey runs.
    var at: Double?
    /// The files that the Mac moved after an edit of their tags.
    var moves: [SyncMove]?

    struct Adopted: Codable, Hashable, Sendable {
        var hash: String
        var at: Double
    }

    func had(_ path: String, _ hash: String) -> Bool { past[path]?.contains { $0.hash == hash } == true }
}

/// A file that was moved inside a synced folder after an edit of its tags, on the Mac or on the iPhone, with its hash
/// before and after the edit.
struct SyncMove: Codable, Hashable, Sendable {
    var from: String
    var to: String
    var fromHash: String?
    var toHash: String?
    /// Seconds since 1970.
    var date: Double
}

enum SyncAction: Hashable, Sendable {
    case upload(String)
    case download(String)
    case deleteLocal(String)
    case deleteRemote(String)
    /// The file changed on both sides since the last sync: the Mac's copy moves to `keptAs` and comes down under that
    /// name, and the iPhone's copy goes up under the original name, so both sides end with both copies.
    case conflict(String, keptAs: String)

    var removes: Bool {
        switch self {
        case .deleteLocal, .deleteRemote: true
        default: false
        }
    }

    /// The path that the action is for.
    var path: String {
        switch self {
        case let .upload(path), let .download(path), let .deleteLocal(path), let .deleteRemote(path), let .conflict(path, _): path
        }
    }
}

/// The side whose files a Replace keeps, picked in Settings > Synced folder after another folder or another Mac: the
/// other side ends with the same files. `mac` replaces the iPhone's files with the contents of the Mac's folder, and
/// `iPhone` replaces the contents of the Mac's folder with the iPhone's files.
enum SyncSource: String, Codable, Hashable, Sendable {
    case mac, iPhone
}

/// A sync that would remove many files, held back until someone answers: the files that it would remove from the
/// iPhone and from the Mac.
struct SyncStop: Equatable, Sendable {
    var onIPhone: [String]
    var onMac: [String]

    var count: Int { onIPhone.count + onMac.count }

    /// An answer given for this stop covers `other` when `other` removes no file that this one didn't name.
    func covers(_ other: SyncStop) -> Bool {
        Set(other.onIPhone).isSubset(of: Set(onIPhone)) && Set(other.onMac).isSubset(of: Set(onMac))
    }
}

/// Paths that a listing couldn't read, which hold everything inside them too. A held path is left alone by a sync:
/// it isn't sent, fetched or removed, and gets no tombstone.
struct SyncHeld {
    let paths: Set<String>
    init(_ paths: [String]) { self.paths = Set(paths) }

    func holds(_ path: String) -> Bool {
        guard !paths.isEmpty else { return false }
        var current = path
        while true {
            if paths.contains(current) { return true }
            guard let slash = current.lastIndex(of: "/") else { return false }
            current = String(current[..<slash])
        }
    }
}

/// Decides what a sync does from the files of both sides, the tombstones of both sides, and the hash that each path had
/// on both sides after the last sync (`base`). A file is removed only when the other side has a tombstone for it and
/// the file is still as the last sync left it: a file that changed after the other side removed it, or that came back
/// after the last sync, is sent over again rather than removed.
enum SyncPlanner {
    static let tombstoneAge: TimeInterval = 30 * 24 * 3600
    /// A sync stops and asks before it removes at least this many files of one side, when they are more than
    /// `stopShare` of that side's files. It also stops before it removes any file of a side because the other side
    /// lists no files at all, which is how a folder that is gone or empty by mistake looks.
    static let stopCount = 3
    static let stopShare = 0.1

    static func plan(local: [SyncEntry], remote: [SyncEntry], localTombstones: [SyncTombstone], remoteTombstones: [SyncTombstone],
                     base: [String: String], macName: String, held: [String] = []) -> [SyncAction] {
        let l = Dictionary(local.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let r = Dictionary(remote.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let lt = Dictionary(localTombstones.map { ($0.path, $0) }, uniquingKeysWith: { a, b in a.deleted > b.deleted ? a : b })
        let rt = Dictionary(remoteTombstones.map { ($0.path, $0) }, uniquingKeysWith: { a, b in a.deleted > b.deleted ? a : b })
        let paths = Set(l.keys).union(r.keys)
        // Names that differ only by case are one file on a Mac disk and two files on the iPhone. Such a name is synced
        // only while both sides have it spelled the same, so neither side ever writes one of them over the other.
        // Swift compares names by their accents rather than by how they are written, so `é` and `e` with a combining
        // accent are already one name.
        var spellings: [String: Set<String>] = [:]
        for path in paths { spellings[fold(path), default: []].insert(path) }
        let holds = SyncHeld(held)
        var taken = Set(paths.map(fold))
        var actions: [SyncAction] = []
        for path in paths.sorted() {
            if holds.holds(path) { continue }
            if (spellings[fold(path)]?.count ?? 0) > 1, l[path] == nil || r[path] == nil { continue }
            let b = base[path]
            switch (l[path], r[path]) {
            case let (mine?, theirs?):
                if mine.hash == theirs.hash { continue }
                if b == mine.hash {
                    actions.append(.download(path))
                } else if b == theirs.hash {
                    actions.append(.upload(path))
                } else {
                    let name = conflictName(path, macName: macName) { taken.contains(fold($0)) }
                    taken.insert(fold(name))
                    actions.append(.conflict(path, keptAs: name))
                }
            case let (mine?, nil):
                if rt[path] != nil, let b, mine.hash == b {
                    actions.append(.deleteLocal(path))
                } else {
                    actions.append(.upload(path))
                }
            case let (nil, theirs?):
                if lt[path] != nil, let b, theirs.hash == b {
                    actions.append(.deleteRemote(path))
                } else {
                    actions.append(.download(path))
                }
            case (nil, nil):
                continue
            }
        }
        return actions
    }

    // MARK: Several Macs with one library

    /// What the last syncs with the other Macs of the library tell about a Mac that may be behind them.
    struct Evidence {
        /// The base of this Mac, with what the other Macs' syncs explain filled in, for `plan`.
        var base: [String: String]
        /// Paths that the sync leaves alone for a while: files that differ and that nothing explains, and files that another
        /// Mac of the library removed or renamed, which the sync app between the Macs still has to bring here. The iPhone
        /// never removes the latter itself, since they may be back on the other Mac by now.
        var held: [String]
        /// Held paths that wait only for `grace`, since every Mac of the library keeps a log: one that says otherwise would be
        /// here by then.
        var brief: Set<String> = []
    }

    /// The logs that came with the listing of the Mac `mac`, and the other Macs of the library.
    struct Logs {
        var mac: String
        var all: [String: SyncLog]
        var others: Set<String>
        /// The Macs that are known to keep a log. One with an older Muskey doesn't.
        var loggers: Set<String>

        var own: SyncLog? { all[mac] }
        /// Every Mac of the library keeps a log, so a log that is missing here means that the Macs didn't meet since.
        var complete: Bool { own != nil && others.isSubset(of: loggers) }
    }

    struct Times {
        /// The end of the last sync with this Mac, by the iPhone's clock and by the Mac's.
        var synced: Double?
        var macSynced: Double?
    }

    /// A path that waits for the other Mac of the library does so for this long. A Mac that never comes back explains
    /// nothing, and a song that is there twice, or came back, is better than one that is missing.
    nonisolated(unsafe) static var patience: Double = 7 * 24 * 3600

    /// A path waits this long when every Mac of the library keeps a log, which leaves the sync app between the Macs the time
    /// to bring the log after the files.
    nonisolated(unsafe) static var grace: Double = 3600

    /// A log that wasn't written for this long comes from a Mac that is gone.
    static let logAge: Double = 60 * 24 * 3600
    /// With a larger difference between the clocks, the listing also counts as slow.
    static let clockLimit: Double = 60

    /// The clocks of two devices may differ by this many seconds.
    nonisolated(unsafe) static var clockSlack: Double = 10

    /// Two Macs keep one library in step through another sync app, which takes its time and stops while one of them is
    /// off. So the Mac of this sync may hold an older version of a file, or a file that the library lost since, and
    /// `base` may be older than both sides. `siblings` are the bases of the other Macs, and `older` the hashes that each
    /// path had on the iPhone before.
    ///
    /// - A Mac's file with a content that the iPhone had before is behind, and gets the iPhone's, unless it may have been
    ///   put back.
    /// - A Mac's newer file replaces an iPhone's copy that is still as another Mac's sync left it.
    /// - A removal counts for a file that the last sync with this Mac knew, or that was surely at its path before the
    ///   removal. When the order isn't sure, the file stays and is copied: a song that comes back is better than one that
    ///   is lost. The dates of the files don't tell, since a folder that is moved or put back keeps them.
    static func evidence(base: [String: String], siblings: [[String: String]], older: [String: [String]], local: [SyncEntry], remote: [SyncEntry],
                         localTombstones: [String: SyncTombstone], remoteTombstones: [SyncTombstone], moves: [SyncMove], returned: Set<String>, waiting: Set<String> = [], times: Times,
                         logs: Logs? = nil) -> Evidence {
        var result = Evidence(base: base, held: [])
        guard !siblings.isEmpty else { return result }
        let l = Dictionary(local.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let r = Dictionary(remote.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let rt = Dictionary(remoteTombstones.map { ($0.path, $0) }, uniquingKeysWith: { a, b in a.deleted > b.deleted ? a : b })
        let movesTo = Dictionary(grouping: moves, by: \.to)
        func synced(_ path: String, _ hash: String) -> Bool { siblings.contains { $0[path] == hash } }
        func had(_ path: String, _ hash: String) -> Bool { older[path]?.contains(hash) == true || synced(path, hash) }
        /// The file was at its path before the removal, and the removal is of that content, or of another version while the
        /// iPhone had this one too.
        func covers(_ removal: SyncTombstone, _ file: SyncEntry) -> Bool {
            guard let seen = removal.seen, let origin = file.origin, origin + clockSlack <= seen, let hash = removal.hash else { return false }
            // A version that the iPhone never had isn't removed unseen.
            return hash == file.hash || had(file.path, file.hash) || base[file.path] == file.hash
        }
        /// Another Mac of the library removed what it had at the path, and the iPhone's file may have come there after that. The
        /// sync app then brought an older removal to this Mac.
        func putBack(_ file: SyncEntry) -> Bool {
            guard let logs, let origin = file.origin else { return false }
            // This Mac had the file that was put back, and removed it.
            if let last = logs.own?.past[file.path]?.last, last.hash == file.hash, last.arrived ?? 0 >= origin { return false }
            return logs.all.contains { mac, log in
                mac != logs.mac && log.here[file.path] == nil && log.past[file.path]?.last.map { $0.seen ?? 0 < origin } == true
            }
        }
        /// Another Mac of the library had exactly this content at the path until after it came here, and has nothing there.
        func removedElsewhere(_ file: SyncEntry) -> Bool {
            guard let logs, let origin = file.origin else { return false }
            return logs.all.contains { mac, log in
                mac != logs.mac && log.here[file.path] == nil && log.past[file.path]?.last.map { $0.hash == file.hash && origin + clockSlack <= $0.seen ?? 0 } == true
            }
        }
        func later(_ arrived: Double?, _ sync: Double?) -> Bool {
            guard let arrived, let sync else { return false }
            return arrived > sync
        }
        /// Whether the logs show that the Mac's file is newer than the iPhone's, or older. Nil when they don't tell, or don't
        /// agree.
        func newer(_ mine: SyncEntry, _ theirs: SyncEntry) -> Bool? {
            guard let logs, let own = logs.own else { return nil }
            let path = mine.path
            // Every Mac that went from the iPhone's version to this one did so after the iPhone got its own: a copy that the
            // sync app brought here late has a later date than the change.
            let changes = logs.all.values.filter { $0.here[path]?.hash == theirs.hash && $0.had(path, mine.hash) }.map { $0.here[path]?.arrived ?? 0 }
            let theirsNewer = !changes.isEmpty && changes.allSatisfy { (mine.origin ?? .infinity) + clockSlack <= $0 }
            // The Mac never had the iPhone's version, and nobody put its version there again.
            let mineNewer = !own.had(path, mine.hash) && !own.had(path, theirs.hash) && own.since + clockSlack <= mine.origin ?? 0
                && (older[path]?.contains(theirs.hash) == true || logs.all.values.contains { $0.here[path]?.hash == mine.hash && $0.had(path, theirs.hash) })
            return theirsNewer == mineNewer ? nil : theirsNewer
        }
        /// Leaves a file that differs alone until something tells which side is newer.
        func wait(_ path: String) {
            result.held.append(path)
            if logs?.complete == true { result.brief.insert(path) }
        }
        func hold(_ theirs: SyncEntry, _ removal: SyncTombstone, removes: Bool) {
            let path = theirs.path, hash = theirs.hash
            // Each Mac may keep its recordings outside the folder that the Macs share.
            let shared = removal.told == true && !path.hasPrefix("Recordings/")
            // Without a sign of the removal, the Macs didn't meet since, so nobody put the file back on this Mac from the
            // other one. The removal is made here once the logs had the time to come. If the other Mac changed the file
            // meanwhile, the sync app between the Macs keeps that change.
            // The sync app changes only the dates of a file that someone put back with the same content on the other Mac, so
            // the file must not have been touched since either.
            let untouched = max(theirs.arrived ?? .infinity, theirs.changed ?? .infinity) + clockSlack <= removal.seen ?? 0
            let alone = shared && untouched && logs?.complete == true && logs?.others.contains { logs?.all[$0]?.here[path].map { $0.arrived ?? .infinity > removal.seen ?? 0 } == true } == false
            if removes, shared { result.held.append(path) }
            if removes, alone { result.brief.insert(path) }
            result.base[path] = removes && (!shared || alone) ? hash : nil
        }
        for path in Set(l.keys).union(r.keys) {
            switch (l[path], r[path]) {
            case let (mine?, theirs?):
                guard mine.hash != theirs.hash else { continue }
                let known = waiting.contains(path) || synced(path, mine.hash) || had(path, theirs.hash) ? newer(mine, theirs) : nil
                if waiting.contains(path), base[path] != mine.hash, let known {
                    result.base[path] = known ? mine.hash : theirs.hash
                } else if waiting.contains(path), base[path] != mine.hash {
                    // Held since an earlier sync, until a sync with the other Mac makes both the same.
                    wait(path)
                    result.base[path] = nil
                } else if older[path]?.contains(theirs.hash) == true || base[path] == theirs.hash, base[path] != mine.hash || later(mine.arrived, times.synced) {
                    // The Mac is behind when it had the older version before the newer one was made, or since before the last
                    // sync while only the iPhone has the newer one. Otherwise someone may have put the older one back, and
                    // the other Mac has to tell.
                    let behind = theirs.origin.map { $0 + clockSlack <= mine.modified } ?? true
                    if !behind, later(theirs.arrived, times.macSynced) || synced(path, mine.hash) {
                        if let known {
                            result.base[path] = known ? mine.hash : theirs.hash
                            continue
                        }
                        wait(path)
                        result.base[path] = nil
                    } else {
                        result.base[path] = theirs.hash
                    }
                } else if base[path] == mine.hash {
                    continue
                } else if synced(path, theirs.hash) {
                    result.base[path] = theirs.hash
                } else if synced(path, mine.hash) {
                    if let known {
                        result.base[path] = known ? mine.hash : theirs.hash
                    } else if theirs.modified > mine.modified + min(1, clockSlack) {
                        result.base[path] = mine.hash
                    } else {
                        wait(path)
                    }
                }
            case let (mine?, nil):
                guard let removal = rt[path] else { continue }
                if returned.contains(path) || putBack(mine) {
                    result.base[path] = nil
                    continue
                }
                let known = base[path] == mine.hash
                if known, !later(mine.arrived, times.synced), !later(mine.origin, times.synced) { continue }
                result.base[path] = (known || synced(path, mine.hash)) && (covers(removal, mine) || removedElsewhere(mine)) ? mine.hash : nil
            case let (nil, theirs?):
                guard let removal = localTombstones[path] else { continue }
                if base[path] == theirs.hash, !later(theirs.arrived, times.macSynced) {
                    hold(theirs, removal, removes: true)
                    continue
                }
                // An earlier sync renamed the Mac's file after the iPhone's move, and the iPhone removed the file since.
                let renamed = theirs.hash != removal.hash
                    && movesTo[path]?.contains { $0.fromHash == theirs.hash && $0.date <= removal.deleted } == true
                hold(theirs, removal, removes: renamed || covers(removal, theirs))
            case (nil, nil):
                continue
            }
        }
        return result
    }

    /// Whether a Mac's folder holds the library that `known` (the base of another Mac) describes: at least `share` of its
    /// files are there with the same content. A shared id alone doesn't say so, since a copy of a folder carries the id.
    /// Recordings don't count, which each Mac may keep outside its folder.
    static func sameLibrary(_ known: [String: String], as remote: [SyncEntry], share: Double) -> Bool {
        let known = known.filter { !$0.key.hasPrefix("Recordings/") }
        guard !known.isEmpty else { return false }
        let hashes = Dictionary(remote.map { ($0.path, $0.hash) }, uniquingKeysWith: { a, _ in a })
        return Double(known.filter { hashes[$0.key] == $0.value }.count) >= share * Double(known.count)
    }

    /// A name as a case-insensitive disk compares it.
    static func fold(_ path: String) -> String { path.lowercased() }

    // MARK: Replace

    /// Folders that a Replace leaves alone on both sides: the recordings, which are made on one side and live outside
    /// the Mac's folder when it is in the Music folder, so the syncs after it copy the missing ones both ways.
    static let replaceHeld = ["Recordings"]

    /// What a Replace does: the side that isn't `source` ends with the files of `source`. A file that the other side
    /// lacks or has with other content is copied over, replacing that side's copy, and a file that only the other side
    /// has is removed from it. Tombstones and the last sync don't count. Held paths, and names that differ only by case
    /// while one side lacks the other's spelling, are left alone, as in `plan`.
    static func replace(local: [SyncEntry], remote: [SyncEntry], from source: SyncSource, held: [String] = []) -> [SyncAction] {
        let l = Dictionary(local.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let r = Dictionary(remote.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let paths = Set(l.keys).union(r.keys)
        var spellings: [String: Set<String>] = [:]
        for path in paths { spellings[fold(path), default: []].insert(path) }
        let holds = SyncHeld(held + replaceHeld)
        var actions: [SyncAction] = []
        for path in paths.sorted() {
            if holds.holds(path) { continue }
            if (spellings[fold(path)]?.count ?? 0) > 1, l[path] == nil || r[path] == nil { continue }
            switch (l[path], r[path], source) {
            case let (mine?, theirs?, _) where mine.hash == theirs.hash: continue
            case (_, _?, .mac): actions.append(.download(path))
            case (_?, nil, .mac): actions.append(.deleteLocal(path))
            case (_?, _, .iPhone): actions.append(.upload(path))
            case (nil, _?, .iPhone): actions.append(.deleteRemote(path))
            case (nil, nil, _): continue
            }
        }
        return actions
    }

    /// A Replace was asked for, so it removes as many files as it needs to without asking again, unless the side that
    /// it copies from lists no files at all (outside the held folders): that is how a folder that is gone or empty by
    /// mistake looks, and the Replace would leave the other side empty.
    static func replaceStop(_ actions: [SyncAction], from source: SyncSource, localCount: Int, remoteCount: Int) -> SyncStop? {
        guard (source == .mac ? remoteCount : localCount) == 0 else { return nil }
        let onIPhone = actions.compactMap { if case let .deleteLocal(path) = $0 { path } else { nil } }
        let onMac = actions.compactMap { if case let .deleteRemote(path) = $0 { path } else { nil } }
        return onIPhone.isEmpty && onMac.isEmpty ? nil : SyncStop(onIPhone: onIPhone, onMac: onMac)
    }

    // MARK: Moves

    /// The Mac's moves that the iPhone's copy follows, renaming its file in place of a removal and a download. A move
    /// is followed only while the iPhone has the file at `from` as the last sync left it, or as the Mac had it before
    /// the move, nothing else is at `to` on the iPhone, and the Mac no longer has `from`. Anything else falls back to
    /// the tombstone of the old path and the new file, as before. `local` and `base` give hashes by path; a move of a
    /// file that an earlier move put in place follows it, oldest first.
    static func follow(_ moves: [SyncMove], local: [String: String], remote: Set<String>, base: [String: String]) -> [SyncMove] {
        var local = local, base = base
        var followed: [SyncMove] = []
        for move in moves.sorted(by: { $0.date < $1.date }) where move.from != move.to {
            guard let hash = local[move.from], hash == base[move.from] || hash == move.fromHash, !remote.contains(move.from),
                  !local.keys.contains(where: { $0 != move.from && fold($0) == fold(move.to) })
            else { continue }
            local[move.to] = local.removeValue(forKey: move.from)
            if let old = base.removeValue(forKey: move.from) { base[move.to] = old }
            followed.append(move)
        }
        return followed
    }

    /// Moves that both sides made already, while the answer of the request or the state of the last sync was lost: no
    /// side has `from`, both have `to`, and one of them still holds the content of before the edit. Only the base and
    /// the last listing follow them, so the newer content is copied over the older one instead of both being kept as a
    /// conflict.
    static func settled(_ moves: [SyncMove], local: [String: String], remote: [String: String], base: [String: String]) -> [SyncMove] {
        var base = base
        var settled: [SyncMove] = []
        for move in moves.sorted(by: { $0.date < $1.date }) where move.from != move.to {
            guard let old = base[move.from], base[move.to] == nil, local[move.from] == nil, remote[move.from] == nil,
                  let mine = local[move.to], let theirs = remote[move.to],
                  [old, move.fromHash].contains(mine) || [old, move.fromHash].contains(theirs)
            else { continue }
            base[move.to] = base.removeValue(forKey: move.from)
            settled.append(move)
        }
        return settled
    }

    /// The iPhone's moves that the Mac's copy follows, renaming its file in place of a removal and a new file. A move is
    /// sent only while the Mac has the file at `from` as the last sync left it, or as it was before the move, has
    /// nothing at `to`, and the iPhone no longer has `from`. `remote` and `base` give hashes by path.
    static func send(_ moves: [SyncMove], local: Set<String>, remote: [String: String], base: [String: String]) -> [SyncMove] {
        var remote = remote, base = base
        var names = Dictionary(grouping: remote.keys, by: fold).mapValues(Set.init)
        var sent: [SyncMove] = []
        for move in moves.sorted(by: { $0.date < $1.date }) where move.from != move.to {
            guard !local.contains(move.from), let hash = remote[move.from], hash == base[move.from] || hash == move.fromHash,
                  names[fold(move.to)]?.contains(where: { $0 != move.from }) != true
            else { continue }
            remote[move.to] = remote.removeValue(forKey: move.from)
            names[fold(move.from)]?.remove(move.from)
            names[fold(move.to), default: []].insert(move.to)
            if let old = base.removeValue(forKey: move.from) { base[move.to] = old }
            sent.append(move)
        }
        return sent
    }

    /// Names that the iPhone now spells with other capitals than the Mac, while the Mac's copy is still as the last sync
    /// left it: the iPhone renamed its copy, as a tag edit that changes only capitals does. The plan leaves names that
    /// the two sides spell differently alone, so these moves rename the Mac's copy the same way first, and the iPhone's
    /// content then goes up as a change of it. They cover moves that the iPhone's journal lacks. `local`, `remote` and
    /// `base` give hashes by path.
    static func caseRenames(local: [String: String], remote: [String: String], base: [String: String], now: Date) -> [SyncMove] {
        var mine: [String: [String]] = [:], theirs: [String: [String]] = [:]
        for path in local.keys { mine[fold(path), default: []].append(path) }
        for path in remote.keys { theirs[fold(path), default: []].append(path) }
        var moves: [SyncMove] = []
        for (name, paths) in mine where paths.count == 1 {
            guard let others = theirs[name], others.count == 1 else { continue }
            let to = paths[0], from = others[0]
            guard from != to, local[from] == nil, remote[to] == nil, base[to] == nil, let old = base[from], remote[from] == old else { continue }
            moves.append(SyncMove(from: from, to: to, fromHash: old, toHash: local[to], date: now.timeIntervalSince1970))
        }
        return moves.sorted { $0.to < $1.to }
    }

    /// `Song (Studio Mac).mp3`, or `Song (Studio Mac 2).mp3` when that is taken too, by a name that differs only by
    /// case as well.
    static func conflictName(_ path: String, macName: String, taken: Set<String>) -> String {
        let folded = Set(taken.map(fold))
        return conflictName(path, macName: macName) { folded.contains(fold($0)) }
    }

    private static func conflictName(_ path: String, macName: String, isTaken: (String) -> Bool) -> String {
        let folder = (path as NSString).deletingLastPathComponent
        let file = (path as NSString).lastPathComponent
        let ext = (file as NSString).pathExtension
        var stem = (file as NSString).deletingPathExtension
        let mac = macName.replacingOccurrences(of: "/", with: "-")
        var number = 1
        while true {
            let label = number == 1 ? mac : "\(mac) \(number)"
            var name = "\(stem) (\(label))" + (ext.isEmpty ? "" : ".\(ext)")
            // A file name holds 255 bytes, so a long name gives up the end of its stem.
            while name.utf8.count > 255, !stem.isEmpty {
                stem.removeLast()
                name = "\(stem) (\(label))" + (ext.isEmpty ? "" : ".\(ext)")
            }
            let candidate = folder.isEmpty ? name : "\(folder)/\(name)"
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    /// The tombstones for the files of `previous` that `current` lacks, added to `tombstones`, without those of files
    /// that are back (`scanned` is when `previous` was listed), of `held` files that couldn't be read, and of those older than 30 days.
    /// `removed` are the times of the removals that Muskey made itself.
    static func tombstones(previous: [String: SyncEntry], current: [SyncEntry], held: [String] = [], tombstones: [String: SyncTombstone],
                           scanned: Double? = nil, removed: [String: Double] = [:], now: Date) -> [String: SyncTombstone] {
        var result = tombstones
        let present = Set(current.map(\.path))
        let holds = SyncHeld(held)
        for (path, entry) in previous where !present.contains(path) && result[path] == nil && !holds.holds(path) {
            let seen = [scanned, entry.arrived].compactMap(\.self).max()
            // A song removed twice between the syncs, the second time by another app, has the time of the first one.
            let removal = removed[path].flatMap { $0 >= seen ?? 0 && $0 <= now.timeIntervalSince1970 ? $0 : nil }
            result[path] = SyncTombstone(path: path, deleted: removal ?? now.timeIntervalSince1970, hash: entry.hash, seen: removal ?? seen)
        }
        for path in present { result[path] = nil }
        return result.filter { now.timeIntervalSince1970 - $0.value.deleted < tombstoneAge }
    }

    /// The removals of `actions` when there are too many of them to make without asking, or nil.
    static func stop(_ actions: [SyncAction], localCount: Int, remoteCount: Int) -> SyncStop? {
        var onIPhone: [String] = [], onMac: [String] = []
        for action in actions {
            switch action {
            case let .deleteLocal(path): onIPhone.append(path)
            case let .deleteRemote(path): onMac.append(path)
            default: break
            }
        }
        func tooMany(_ removals: Int, of count: Int, otherSide: Int) -> Bool {
            guard removals > 0 else { return false }
            if otherSide == 0 { return true }
            return removals >= stopCount && Double(removals) > stopShare * Double(count)
        }
        guard tooMany(onIPhone.count, of: localCount, otherSide: remoteCount) || tooMany(onMac.count, of: remoteCount, otherSide: localCount)
        else { return nil }
        return SyncStop(onIPhone: onIPhone, onMac: onMac)
    }
}

/// What the iPhone remembers between syncs: its folder as the last sync left it, the tombstones of files removed from
/// it, and for each Mac the hash of each file that both sides had after the last sync. Kept in Application Support.
struct SyncState: Codable, Sendable {
    var lastLocal: [String: SyncEntry] = [:]
    var tombstones: [String: SyncTombstone] = [:]
    /// By Mac id and the id of its Synced folder, or its name for a Mac too old to give an id.
    var bases: [String: [String: String]] = [:]
    var lastSync: [String: Date] = [:]
    /// The library that each folder of `bases` holds, by the same key: Macs that keep one library in step through another
    /// sync app give the same id. Optional, as the two after it, so that a state from before them still decodes.
    var libraries: [String: String]?
    /// The hashes that each path had on the iPhone before its current one, newest last. A Mac that still holds one of
    /// them is behind the iPhone, rather than changed on its own.
    var older: [String: [String]]?

    static let olderLimit = 8

    /// When the iPhone's folder was last listed for a sync.
    var scanned: Double?
    /// When the last sync with each folder ended, by the iPhone's clock and by the Mac's. What came to a path later isn't
    /// what the base knows, also when the content is the same.
    var synced: [String: Double]?
    var macSynced: [String: Double]?
    /// For each Mac's folder, since when each path waits because nothing explains which side is newer.
    var waiting: [String: [String: Double]]?
    /// Folders that gave the id of a library whose songs they didn't hold, until they do.
    var strangers: Set<String>?
    /// Folders that count to a library by their songs alone, until their Mac names one itself.
    var linked: Set<String>?
    /// For each Mac's folder, the files that came back to the iPhone after a removal that a Mac of the library knows of, by
    /// when. That removal may still be on its way to another Mac, so the first removal of such a file isn't taken from a
    /// Mac: the file is copied there again, and one after that counts.
    var returned: [String: [String: Double]]?
    /// The Macs whose own listing came with a log.
    var loggers: Set<String>?

    mutating func noteReturned(_ entries: [SyncEntry], keys: [String], now: Double) {
        let back = entries.filter { tombstones[$0.path]?.told == true }
        guard !back.isEmpty else { return }
        if returned == nil { returned = [:] }
        for key in keys {
            for entry in back { returned?[key, default: [:]][entry.path] = now }
        }
    }

    /// `path` had the content `hash` on the iPhone, and has `current` now.
    mutating func outdate(_ path: String, _ hash: String, current: String?) {
        let old = older?[path] ?? []
        var hashes = old.filter { $0 != hash && $0 != current }
        if hash != current { hashes.append(hash) }
        guard hashes != old else { return }
        if older == nil { older = [:] }
        older?[path] = hashes.isEmpty ? nil : Array(hashes.suffix(Self.olderLimit))
    }

    /// The versions that a Mac had before the ones that it and the iPhone have now.
    mutating func outdate(by log: SyncLog, _ entries: [SyncEntry]) {
        for entry in entries where log.here[entry.path]?.hash == entry.hash {
            for version in log.past[entry.path] ?? [] { outdate(entry.path, version.hash, current: entry.hash) }
        }
    }

    /// The key of the folder that the Mac synced last, which tells its folder from the ones that it had before.
    func currentKey(of macID: String) -> String? {
        lastSync.filter { $0.key.hasPrefix(macID + "/") }.max { $0.value < $1.value }?.key
    }

    /// The keys of the other Macs' folders that hold the library of the folder at `key` and have synced.
    func siblings(of key: String) -> [String] {
        guard let libraries, let library = libraries[key] else { return [] }
        let mac = key.prefix { $0 != "/" }
        return libraries.filter { $0.value == library && $0.key.prefix { $0 != "/" } != mac && bases[$0.key]?.isEmpty == false }.map(\.key)
            .filter { currentKey(of: String($0.prefix { $0 != "/" })) == $0 }
    }

    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacSync/state.json")
    }

    static func load() -> SyncState {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SyncState.self, from: $0) } ?? SyncState()
    }

    func save() {
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
    }
}

/// The moves that the iPhone made in its own folder after edits of tags, kept for 30 days so that every Mac it syncs
/// with renames its copy too. Kept in Application Support.
enum SyncJournal {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacSync/moves.json")
    }

    static func load(now: Date = Date()) -> [SyncMove] {
        let moves = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([SyncMove].self, from: $0) } ?? []
        return moves.filter { now.timeIntervalSince1970 - $0.date < SyncPlanner.tombstoneAge }
    }

    /// Keeps a move inside the folder `root`. Paths outside it are left out.
    static func record(from: URL, to: URL, fromHash: String?, toHash: String?, root: URL, now: Date = Date()) {
        guard from.path != to.path, let old = relative(from, in: root), let new = relative(to, in: root) else { return }
        var moves = load(now: now)
        moves.append(SyncMove(from: old, to: new, fromHash: fromHash, toHash: toHash, date: now.timeIntervalSince1970))
        if moves.count > 2000 { moves.removeFirst(moves.count - 2000) }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(moves).write(to: url, options: .atomic)
    }

    /// When Muskey removed files of its folder itself, by their paths. A sync that finds a file missing otherwise only knows
    /// that it was there at the last sync, which can be days ago.
    private static var removalsURL: URL { url.deletingLastPathComponent().appendingPathComponent("removals.json") }

    static func removals(now: Date = Date()) -> [String: Double] {
        let all = (try? Data(contentsOf: removalsURL)).flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
        return all.filter { now.timeIntervalSince1970 - $0.value < SyncPlanner.tombstoneAge }
    }

    static func recordRemovals(_ files: [URL], root: URL, now: Date = Date()) {
        let paths = files.compactMap { relative($0, in: root) }
        guard !paths.isEmpty else { return }
        var all = removals(now: now)
        for path in paths { all[path] = now.timeIntervalSince1970 }
        try? FileManager.default.createDirectory(at: removalsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(all).write(to: removalsURL, options: .atomic)
    }

    static func forgetRemovals() { try? FileManager.default.removeItem(at: removalsURL) }

    /// The path of `url` inside the folder `root`, or nil outside it. A tag edit names files by their real path, which
    /// starts with `/private/var` on an iPhone, while the app's folder is named from `/var`, so both spellings count.
    static func relative(_ url: URL, in root: URL) -> String? {
        let roots: [String?] = [root.path, root.standardizedFileURL.path, root.resolvingSymlinksInPath().path, realPath(root.path)]
        let prefixes = Set(roots.compactMap { $0 }).map { $0 + "/" }
        let paths: [String?] = [url.path, url.standardizedFileURL.path, url.resolvingSymlinksInPath().path,
                                realPath(url.deletingLastPathComponent().path).map { $0 + "/" + url.lastPathComponent }]
        for path in Set(paths.compactMap { $0 }) {
            if let prefix = prefixes.first(where: { path.hasPrefix($0) }) { return String(path.dropFirst(prefix.count)) }
        }
        return nil
    }

    /// The path with every link resolved, `/var` written as `/private/var`, or nil when it isn't there.
    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// The files of the iPhone's Muskey folder that a sync sees, and those that it couldn't read.
struct LocalListing: Sendable {
    var files: [SyncEntry]
    /// Files and folders that are there but couldn't be read, which the sync leaves alone this time.
    var held: [String]
}

enum SyncFailure: LocalizedError {
    /// The iPhone's Muskey folder can't be read.
    case unreadable
    /// A file isn't what the listing saw anymore, so it is left as it is.
    case changed
    /// A file from the Mac didn't arrive whole.
    case incomplete
    /// The sync would remove many files and waits for an answer.
    case stopped
    /// The disk lacks the space that a backup before a Replace needs.
    case noRoomForBackup
    /// A Mac that stands in for the one picked for the sync doesn't hold the same library.
    case otherLibrary

    var errorDescription: String? {
        switch self {
        case .unreadable: "The Muskey folder can't be read"
        case .changed: "The file changed since the listing"
        case .incomplete: "The file didn't arrive whole"
        case .stopped: "The sync would remove many files"
        case .noRoomForBackup: "Not enough storage for the backup"
        case .otherLibrary: "The Mac holds another library"
        }
    }
}

enum LocalFolder {
    /// The files of the iPhone's Muskey folder, with hashes reused from the last listing for files whose size, dates
    /// and file number didn't change. Hidden files, the Trash and the Inbox folder that iOS uses for files opened from
    /// other apps are left out. A file or a folder that can't be read is held, so it never reads as removed. Nil when
    /// the folder itself can't be read.
    static func scan(_ root: URL, known: [String: SyncEntry]) -> LocalListing? {
        let fm = FileManager.default
        guard (try? fm.contentsOfDirectory(atPath: root.path)) != nil else { return nil }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .attributeModificationDateKey, .fileIdentifierKey]
        let prefix = root.standardizedFileURL.resolvingSymlinksInPath().path
        // The folders of a path with their links followed, which turns /var into /private/var, but not a link at the
        // path itself.
        func relative(_ url: URL) -> String? {
            let full = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent).path
            guard full == prefix || full.hasPrefix(prefix + "/") else { return nil }
            return String(full.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        final class Errors: @unchecked Sendable { var paths: [String] = [] }
        let errors = Errors()
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                         errorHandler: { url, _ in
                                             errors.paths.append(relative(url) ?? "")
                                             return true
                                         })
        else { return nil }
        var entries: [SyncEntry] = []
        var held: [String] = []
        var arrivals = FileArrivals(now: Date().timeIntervalSince1970)
        for case let url as URL in walker {
            guard let path = relative(url), !path.isEmpty, path != "Inbox", !path.hasPrefix("Inbox/") else { continue }
            // The backups that a Replace makes stay on the iPhone, and the Mac's folder of that name stays on the Mac.
            if path == LocalFolder.backupsName {
                walker.skipDescendants()
                held.append(path)
                continue
            }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                held.append(path)
                continue
            }
            guard values.isRegularFile == true else { continue }
            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            let changed = values.attributeModificationDate?.timeIntervalSince1970
            let inode = values.fileIdentifier
            if let entry = known[path], entry.size == size, entry.modified == modified, entry.changed != nil, entry.changed == changed,
               entry.inode == inode
            {
                var entry = entry
                if entry.arrived == nil { entry.arrived = arrivals.latest(url, changed: changed, depth: walker.level - 1) }
                entries.append(entry.withPrefix(url))
            } else if let hash = ContentHash.of(url) {
                var entry = SyncEntry(path: path, size: size, modified: modified, hash: hash, changed: changed, inode: inode)
                // The same file with other dates isn't a new arrival. Another file with the same content may have been put
                // back since.
                let same = known[path].flatMap { $0.hash == hash && $0.inode == inode ? $0 : nil }
                entry.born = same?.born
                entry.arrived = same?.arrived ?? arrivals.latest(url, changed: changed, depth: walker.level - 1)
                entries.append(entry.withPrefix(url))
            } else {
                held.append(path)
            }
        }
        if errors.paths.contains("") { return nil }
        return LocalListing(files: entries.sorted { $0.path < $1.path }, held: held + errors.paths)
    }

    /// The folder of the iPhone's Muskey folder that holds the backups of a Replace, which the Files app shows. It is
    /// left out of the sync and of the library.
    static let backupsName = "Muskey Backups"

    /// The time in the name of a backup folder: `2026-12-14 15.04.22`, the same in every region.
    static func backupStamp(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return format.string(from: date)
    }

    /// Copies `files` of the folder `root` into a dated folder of Muskey Backups, before a Replace changes them.
    /// Recordings are left out, since a Replace never touches them. Each file is cloned, which takes no storage until
    /// one of the copies changes, or else copied once the disk is known to have room for every file, and checked by
    /// its size before the backup counts as made. Gives the backup folder.
    static func backup(_ files: [SyncEntry], from root: URL, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        let kept = files.filter { entry in !SyncHeld(SyncPlanner.replaceHeld).holds(entry.path) }
        let folder = root.appendingPathComponent(backupsName, isDirectory: true)
        var target = folder.appendingPathComponent(backupStamp(now), isDirectory: true)
        var number = 2
        while fm.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(backupStamp(now)) \(number)", isDirectory: true)
            number += 1
        }
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let total = kept.reduce(Int64(0)) { $0 + $1.size }
        var roomChecked = false
        for entry in kept {
            guard let source = resolve(entry.path, in: root) else { throw SyncFailure.changed }
            let copy = target.appendingPathComponent(entry.path)
            try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            if clonefile(source.path, copy.path, 0) != 0 {
                if !roomChecked {
                    let free = (try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
                    if let free, free < total { throw SyncFailure.noRoomForBackup }
                    roomChecked = true
                }
                try fm.copyItem(at: source, to: copy)
            }
            let size = (try? copy.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
            let original = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
            guard size != nil, size == original else { throw SyncFailure.incomplete }
        }
        log.info("sync: backed up \(kept.count) files of the Muskey folder")
        return target
    }

    /// The files of the folder, for the self-test's log.
    static func list(_ root: URL, known: [String: SyncEntry]) -> [SyncEntry] {
        scan(root, known: known)?.files ?? []
    }

    /// A path from the Mac as a file inside `root`, or nil for one that would lead out of it: no empty, hidden, `.` or
    /// `..` parts, and no link at the path or in its folders.
    static func resolve(_ path: String, in root: URL) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"), path.utf8.count < 1024,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") && $0.utf8.count <= 255 })
        else { return nil }
        let url = root.appendingPathComponent(path)
        var folder = root
        for part in parts {
            folder.appendPathComponent(String(part))
            var info = stat()
            if lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK { return nil }
        }
        return url
    }

    /// The hash of the file at `url`, or nil when nothing is there. Throws for a folder, a link or a file that can't be
    /// read, which a sync never replaces or removes.
    static func currentHash(_ url: URL) throws -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw SyncFailure.unreadable
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw SyncFailure.changed }
        guard let hash = ContentHash.of(url) else { throw SyncFailure.unreadable }
        return hash
    }

    /// Moves a file to the Trash of the Muskey folder, which Muskey empties after 30 days, instead of
    /// deleting it. Gives where it went.
    static func recycle(_ url: URL) throws -> URL? {
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    /// The Trash of the iPhone's Muskey folder, where `recycle` puts the files that a sync or a Delete removes.
    static var trash: URL {
        // The Muskey folder is the app's Documents folder (`Library.folder`, which only the main actor reads).
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: folder, create: false))
            ?? folder.appendingPathComponent(".Trash")
    }

    static let trashDays = 30

    /// Deletes what has been in the Trash for more than 30 days, so the songs that a sync or a Delete removed don't use
    /// the iPhone's storage forever. An item's time in the Trash counts from when it was moved there; an item whose
    /// date can't be read stays. Gives the number of items deleted.
    @discardableResult
    static func emptyTrash(_ trash: URL = LocalFolder.trash, now: Date = Date()) -> Int {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .attributeModificationDateKey]
        guard let items = try? fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: Array(keys)) else { return 0 }
        let limit = now.addingTimeInterval(-Double(trashDays) * 24 * 3600)
        var deleted = 0
        for item in items {
            // The date the item was added to the Trash folder. The date its attributes last changed is the fallback,
            // since a move into the Trash changes it too.
            guard let values = try? item.resourceValues(forKeys: keys),
                  let added = values.addedToDirectoryDate ?? values.attributeModificationDate, added < limit
            else { continue }
            if (try? fm.removeItem(at: item)) != nil { deleted += 1 }
        }
        if deleted > 0 { log.info("Emptied \(deleted) items from the Trash after \(trashDays) days") }
        return deleted
    }

    /// Renames `from` to `to` without ever replacing a file at `to`.
    static func renameExclusive(_ from: URL, to: URL) throws {
        guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Moves a file of the folder to another path inside it, for a move that the Mac made, and removes the folders that
    /// it leaves empty. A file at `to` is never replaced.
    static func move(_ from: URL, to: URL, root: URL) throws {
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        var first = stat(), second = stat()
        if lstat(from.path, &first) == 0, lstat(to.path, &second) == 0, first.st_dev == second.st_dev, first.st_ino == second.st_ino {
            // Another case of the same name, on a disk that ignores case.
            guard rename(from.path, to.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else {
            try renameExclusive(from, to: to)
        }
        var folder = from.deletingLastPathComponent()
        let top = root.standardizedFileURL.path
        while folder.standardizedFileURL.path.hasPrefix(top + "/") {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path), names.allSatisfy({ $0 == ".DS_Store" }) else { break }
            for name in names { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
            guard (try? FileManager.default.removeItem(at: folder)) != nil else { break }
            folder = folder.deletingLastPathComponent()
        }
    }

    /// Puts a file downloaded from the Mac at `target`, once it is checked to be the whole file that the Mac listed.
    /// The file at `target` must still have the hash `previous` that the listing saw (nil for no file), and goes to the
    /// Trash. The new file waits under a hidden name next to its place until the rename, so a target never holds part
    /// of a file.
    static func place(_ file: URL, at target: URL, size: Int64, hash: String, modified: Double, replacing previous: String?,
                      recycle: (URL) throws -> URL?) throws {
        let fm = FileManager.default
        let arrived = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
        guard arrived == size, ContentHash.of(file) == hash else { throw SyncFailure.incomplete }
        guard try currentHash(target) == previous else { throw SyncFailure.changed }
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hidden = target.deletingLastPathComponent().appendingPathComponent(".muskey-sync-\(UUID().uuidString)")
        try fm.moveItem(at: file, to: hidden)
        defer { try? fm.removeItem(at: hidden) }
        if modified > 0 { try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: hidden.path) }
        var recycled: URL?
        if previous != nil { recycled = try recycle(target) }
        do {
            try renameExclusive(hidden, to: target)
        } catch {
            // The old file goes back in its place.
            if let recycled { try? renameExclusive(recycled, to: target) }
            throw error
        }
    }
}

// MARK: Running a sync

/// What a sync asks of the Mac. MacLink sends each as a request to the Mac's WebSync, and the tests call it directly.
@MainActor protocol SyncRemote {
    func list() async throws -> MacWire.SyncListing
    /// The Mac's file at `path`, into `destination`.
    func download(_ path: String, to destination: URL) async throws
    /// Sends `file`, whose content hash is `hash`, to the Mac's `path`. The Mac refuses unless its file there still has
    /// the hash `replaces`, or no file is there when it is nil.
    func upload(_ path: String, from file: URL, modified: Double, hash: String, replaces: String?, born: Double?) async throws
    /// The bytes of the Mac's file at `path` from `offset` to its end, into `destination`. False when the Mac sent the
    /// whole file instead.
    func downloadTail(_ path: String, from offset: Int64, to destination: URL) async throws -> Bool
    /// The Mac clones a file of its folder that has the content hash `hash` to `path`, with the checks of `upload`.
    /// Only for a Mac that lists the `clone` feature.
    func clone(_ path: String, modified: Double, hash: String, replaces: String?, born: Double?) async throws
    /// Sends the bytes of `file` after its first `prefix` bytes, whose content hash is `prefixHash`. The Mac puts them
    /// after a clone of the start of a file of its folder with that prefix identity, with the checks of `upload`. Only
    /// for a Mac that lists the `tail` feature.
    func uploadTail(_ path: String, from file: URL, prefix: Int64, prefixHash: String, modified: Double, hash: String, replaces: String?, born: Double?) async throws
    /// The Mac moves its file at `path` to the Trash, unless it no longer has the hash `hash`.
    func delete(_ path: String, hash: String) async throws
    /// The Mac renames its file at `path`, unless it no longer has the hash `hash` or a file is at `to`.
    func move(_ path: String, to: String, hash: String) async throws
    /// A move that the iPhone made after an edit of the file's tags: the Mac keeps it for its other iPhones and iPads.
    func moveAfterTagEdit(_ path: String, to: String, hash: String) async throws
}

/// The answer to a sync that stopped: remove the files it named, or keep them and copy them back where they're missing.
enum SyncAnswer: Equatable, Sendable {
    case remove(SyncStop)
    case keep(SyncStop)
}

/// What one sync did.
struct SyncReport {
    /// The name of the Mac's Synced folder.
    var folder: String
    var actions: [SyncAction] = []
    var failures: [(action: SyncAction, error: Error)] = []
    /// Set when the sync stopped before doing anything, since it would remove many files.
    var stop: SyncStop?
    /// Files that one side moved after an edit of their tags, and that the other side moved too, by their old and new
    /// paths. The iPhone app carries what it keeps by path to the new paths.
    var moved: [(from: String, to: String)] = []
}

@MainActor
enum SyncRun {
    /// Posted after a sync changed the Recordings folder of the iPhone's Muskey folder, as when it brought a recording
    /// of the Mac, for the list of recordings, which reads that folder only when it is asked to.
    static let recordingsChanged = Notification.Name("MuskeySyncRecordingsChanged")

    /// Runs one sync of the iPhone's folder `root` with the Mac's Synced folder, and updates `state`. Throws when it
    /// can't start: a failed listing, or a folder that can't be read. A sync that would remove many files does nothing
    /// and returns the stop, until an `answer` for it is given.
    ///
    /// Every change is checked against the listings: a file is sent, replaced or removed only while it still has the
    /// hash that the listing saw, a file from the Mac replaces nothing until it is checked whole, and a file replaced
    /// or removed on either side goes to its Trash. Copies run before removals, so a sync cut short leaves a file in
    /// both places rather than in neither.
    ///
    /// Files moved after an edit of their tags are renamed on the other side first: the Mac's moves come with its
    /// listing, and the iPhone's own come from `moves` (`SyncJournal` when nil).
    ///
    /// With `source`, the run is a Replace (`SyncPlanner.replace`): the other side ends with the files of `source`,
    /// and moves, tombstones and the last sync don't count. Its removals stop only when `source` lists no files.
    ///
    /// `alike` names a Mac whose library this Mac's folder may hold too, when the Macs didn't say so themselves: the one
    /// that the folder synced with before another was picked, when its Muskey is too old to name its library. Its folders count as the same library once the listing
    /// shows it (`SyncPlanner.sameLibrary`). `standsInFor` names the picked Mac in a run with another one while the picked
    /// one doesn't answer: it does nothing and throws unless the listing shows the library that the picked Mac synced last.
    ///
    /// `progress` hears of the plan once it is made, and of each file as it starts and ends, for SyncActivity. A run
    /// that is cancelled stops before its next file, and keeps what the files before it did as the base of the next
    /// sync, which goes on from there.
    static func run(root: URL, remote: some SyncRemote, state: inout SyncState, macID: String, macName: String, answer: SyncAnswer? = nil,
                    now: Date = Date(), moves: [SyncMove]? = nil, replacing source: SyncSource? = nil,
                    alike: String? = nil, standsInFor picked: String? = nil,
                    recycle: @escaping (URL) throws -> URL? = LocalFolder.recycle,
                    progress onProgress: (@MainActor (SyncProgress) -> Void)? = nil) async throws -> SyncReport {
        var listing = try await remote.list()
        let clock = Date().timeIntervalSince1970
        let known = state.lastLocal
        guard var scan = await Task.detached(priority: .utility, operation: { LocalFolder.scan(root, known: known) }).value else {
            throw SyncFailure.unreadable
        }
        // The logs of Macs that are gone, and dates of a Mac whose clock is off, tell nothing.
        let adopted = listing.logs?.mapValues { $0.adopted ?? [:] } ?? [:]
        listing.logs = listing.logs?.filter { clock - ($0.value.at ?? clock) < SyncPlanner.logAge }
        if let at = listing.at, abs(clock - at) > SyncPlanner.clockLimit {
            log.notice("sync: the Mac's clock differs by \(Int(clock - at)) seconds")
            listing.logs = nil
            for index in listing.files.indices { listing.files[index].born = nil }
        }
        let key = "\(macID)/\(listing.id ?? listing.name)"
        // What the iPhone knew of the folder by its name, from before the Mac named its folders by id.
        let oldKey = "\(macID)/\(listing.name)"
        if let library = listing.library {
            // Two Macs that each made an id before their folders met settle on one of them, and the Macs already known to
            // share the library go along.
            if let old = state.libraries?[key], old != library, state.linked?.contains(key) != true {
                for (other, id) in state.libraries ?? [:] where id == old { state.libraries?[other] = library }
            }
            state.libraries = (state.libraries ?? [:]).merging([key: library]) { _, new in new }
            state.linked?.remove(key)
        }
        let fresh = (state.bases[key] ?? state.bases[oldKey] ?? [:]).isEmpty
        if let alike, let library = state.libraries?[key], let other = state.currentKey(of: alike), other != key, state.libraries?[other] == nil,
           let known = state.bases[other], known.count >= 10, SyncPlanner.sameLibrary(known, as: listing.files, share: 0.9)
        {
            state.libraries?[other] = library
            state.linked = (state.linked ?? []).union([other])
        }
        // A copy of a folder carries its id, so the first sync with a Mac also looks at the files, and so does each one
        // with a Mac that nobody picked.
        var siblingKeys = state.siblings(of: key)
        if let picked {
            guard let other = siblingKeys.first(where: { $0.hasPrefix(picked + "/") }), let known = state.bases[other],
                  SyncPlanner.sameLibrary(known, as: listing.files, share: 0.5)
            else { throw SyncFailure.otherLibrary }
        } else if fresh || state.strangers?.contains(key) == true, !siblingKeys.isEmpty, !siblingKeys.contains(where: { SyncPlanner.sameLibrary(state.bases[$0] ?? [:], as: listing.files, share: 0.5) }) {
            siblingKeys = []
            state.libraries?[key] = nil
            state.strangers = (state.strangers ?? []).union([key])
        } else if !siblingKeys.isEmpty {
            state.strangers?.remove(key)
        }
        var siblings = siblingKeys.compactMap { state.bases[$0] }
        if source != nil { siblings = [] }
        var base = state.bases[key] ?? (listing.id != nil ? state.bases[oldKey] : nil) ?? [:]
        var moved: [(from: String, to: String)] = []
        var unsent: [String] = []
        // A Replace copies whole files from one side, so no move is made on either side first.
        let ownMoves = source != nil ? [] : moves ?? SyncJournal.load(now: now)
        let macMoves = source != nil ? [] : listing.moves ?? []

        /// Another Mac of the library that is behind still has the old name of a moved file, which is removed there
        /// instead of coming back.
        func leave(_ move: SyncMove, hash: String?) {
            guard !siblings.isEmpty else { return }
            if move.date >= state.tombstones[move.from]?.deleted ?? 0 {
                state.tombstones[move.from] = SyncTombstone(path: move.from, deleted: move.date, hash: hash, seen: move.date)
            }
            // Also when the iPhone noticed that the old name is gone before it told the Mac.
            state.tombstones[move.from]?.told = true
            for old in [move.fromHash, hash].compactMap(\.self) { state.outdate(move.from, old, current: nil) }
        }

        // Moves that went through on both sides before the answer or the state got lost.
        let localBefore = Dictionary(scan.files.map { ($0.path, $0.hash) }, uniquingKeysWith: { a, _ in a })
        let remoteBefore = Dictionary(listing.files.map { ($0.path, $0.hash) }, uniquingKeysWith: { a, _ in a })
        for move in SyncPlanner.settled(macMoves + ownMoves, local: localBefore, remote: remoteBefore, base: base) {
            if let hash = base.removeValue(forKey: move.from) { base[move.to] = hash }
            // What the moved file was before the edit is older than the edit, also when it came from another Mac.
            // The side that made the move may hold other changes under `fromHash`, so only the other side's file counts.
            if let from = move.fromHash, from != move.toHash, (macMoves.contains(move) ? localBefore : remoteBefore)[move.to] == from {
                base[move.to] = from
            }
            leave(move, hash: base[move.to])
            if var entry = state.lastLocal.removeValue(forKey: move.from) {
                entry.path = move.to
                state.lastLocal[move.to] = entry
            }
            state.bases[key] = base
        }

        // The Mac's moves: the iPhone renames its copy, which keeps the path's base and gets no tombstone. With another Mac
        // of the library, the iPhone may have had the moved file from there already and removed it since, and then the
        // old copy is removed too.
        let localHashes = Dictionary(scan.files.map { ($0.path, $0.hash) }, uniquingKeysWith: { a, _ in a })
        let arrivals = Dictionary(scan.files.map { ($0.path, $0.arrived ?? 0) }, uniquingKeysWith: { a, _ in a })
        let followed = siblings.isEmpty ? macMoves : macMoves.filter {
            // Nor is a song renamed that was put back under its old name since.
            (localHashes[$0.to] != nil || state.lastLocal[$0.to] == nil && state.tombstones[$0.to] == nil) && arrivals[$0.from] ?? 0 <= $0.date
        }
        for move in SyncPlanner.follow(followed, local: localHashes, remote: Set(listing.files.map(\.path)), base: base) {
            guard let from = LocalFolder.resolve(move.from, in: root), let to = LocalFolder.resolve(move.to, in: root),
                  let index = scan.files.firstIndex(where: { $0.path == move.from })
            else { continue }
            do {
                try LocalFolder.move(from, to: to, root: root)
            } catch {
                log.error("sync: a move from the Mac failed: \(error.localizedDescription, privacy: .public)")
                continue
            }
            scan.files[index].path = move.to
            // It takes the place that the Mac's file took then, and which the Mac may have emptied since.
            scan.files[index].arrived = move.date
            scan.files[index].born = nil
            if var entry = state.lastLocal.removeValue(forKey: move.from) {
                entry.path = move.to
                state.lastLocal[move.to] = entry
            }
            if let hash = base.removeValue(forKey: move.from) { base[move.to] = hash }
            // The iPhone has what the Mac had before the edit, also when it got it from another Mac.
            if localHashes[move.from] == move.fromHash, let from = move.fromHash { base[move.to] = from }
            leave(move, hash: scan.files[index].hash)
            moved.append((move.from, move.to))
        }
        // The iPhone's moves: the Mac renames its copy, and the iPhone's new content goes up as a change of it.
        let remoteHashes = Dictionary(listing.files.map { ($0.path, $0.hash) }, uniquingKeysWith: { a, _ in a })
        let movedHashes = Dictionary(scan.files.map { ($0.path, $0.hash) }, uniquingKeysWith: { a, _ in a })
        let caseMoves = source != nil ? [] : SyncPlanner.caseRenames(local: movedHashes, remote: remoteHashes, base: base, now: now)
        // A move that one Mac of the library made comes to the others through the sync app between them, apart from one of a
        // recording. A file that came to the old name after the move stays there.
        let theirArrivals = Dictionary(listing.files.map { ($0.path, $0.arrived ?? 0) }, uniquingKeysWith: { a, _ in a })
        let lastListed = state.macSynced?[key] ?? .infinity
        let sendable = siblings.isEmpty ? ownMoves : ownMoves.filter {
            let arrived = theirArrivals[$0.from] ?? 0
            if arrived > $0.date, arrived > lastListed { return false }
            guard let removal = state.tombstones[$0.from], removal.told == true, removal.deleted >= $0.date else { return true }
            return $0.from.hasPrefix("Recordings/")
        }
        for move in SyncPlanner.send(sendable + caseMoves, local: Set(scan.files.map(\.path)), remote: remoteHashes, base: base) {
            guard let index = listing.files.firstIndex(where: { $0.path == move.from }) else { continue }
            do {
                try await remote.moveAfterTagEdit(move.from, to: move.to, hash: listing.files[index].hash)
            } catch {
                log.error("sync: a move on the Mac failed: \(error.localizedDescription, privacy: .public)")
                // The Mac may have moved its copy and lost only the answer, so both paths wait for the next sync, which
                // sees the move on both sides. A move that keeps failing stops holding them after a day.
                if now.timeIntervalSince1970 - move.date < 24 * 60 * 60 { unsent += [move.from, move.to] }
                continue
            }
            listing.files[index].path = move.to
            if var entry = state.lastLocal.removeValue(forKey: move.from) {
                entry.path = move.to
                state.lastLocal[move.to] = entry
            }
            if let hash = base.removeValue(forKey: move.from) { base[move.to] = hash }
            if let from = move.fromHash, listing.files[index].hash == from { base[move.to] = from }
            leave(move, hash: listing.files[index].hash)
            moved.append((move.from, move.to))
        }
        if !moved.isEmpty {
            state.bases[key] = base
            log.info("sync: \(moved.count) files moved after tag edits")
        }

        let original = state
        state.noteReturned(scan.files, keys: [key] + siblingKeys, now: now.timeIntervalSince1970)
        state.tombstones = SyncPlanner.tombstones(previous: state.lastLocal, current: scan.files, held: scan.held + unsent, tombstones: state.tombstones,
                                                  scanned: state.scanned, removed: SyncJournal.removals(now: now), now: now)
        // The versions that the iPhone had before the ones it has now.
        for entry in scan.files {
            if let old = state.lastLocal[entry.path], old.hash != entry.hash { state.outdate(entry.path, old.hash, current: entry.hash) }
        }
        var remoteTombstones = listing.tombstones
        // A Mac that keeps its recordings outside the folder took them out of it, and this one saw them go.
        remoteTombstones.removeAll { removal in
            guard removal.path.hasPrefix("Recordings/") else { return false }
            return adopted.contains { mac, taken in
                mac != macID && taken[removal.path].map { $0.hash == removal.hash && removal.deleted - $0.at < SyncPlanner.patience } == true
            }
        }
        if !siblings.isEmpty {
            // A Mac lists a move without a removal of the old path, which the other Macs of the library may still have.
            let there = Set(listing.files.map(\.path)), gone = Set(listing.tombstones.map(\.path))
            remoteTombstones += macMoves.filter { !there.contains($0.from) && !gone.contains($0.from) }
                .map { SyncTombstone(path: $0.from, deleted: $0.date, hash: $0.fromHash, seen: $0.date) }
            // So does a removal that only the log of another Mac tells, of a file that never reached this one.
            // A log can come before the files that it tells of. A song that moved there is kept until it is at its new place.
            var told: [String: SyncTombstone] = [:]
            let unread = SyncHeld(listing.held ?? [])
            let contents = Dictionary(grouping: scan.files, by: \.hash).mapValues { Set($0.map(\.path)) }
            let present = Dictionary(scan.files.map { ($0.path, $0.hash) }, uniquingKeysWith: { a, _ in a })
            func onlyCopy(_ path: String, _ log: SyncLog) -> Bool {
                guard let hash = present[path], contents[hash] == [path] else { return false }
                if log.moves?.contains(where: { $0.from == path && $0.fromHash == hash && present[$0.to] == nil && !there.contains($0.to) }) == true { return true }
                return log.here.contains { $0.key != path && $0.value.hash == hash }
            }
            for (mac, log) in listing.logs ?? [:] where mac != macID {
                for (path, versions) in log.past where log.here[path] == nil && !there.contains(path) && !gone.contains(path) && !unread.holds(path) {
                    guard let last = versions.last, last.gone > told[path]?.deleted ?? 0, !onlyCopy(path, log) else { continue }
                    told[path] = SyncTombstone(path: path, deleted: last.gone, hash: last.hash, seen: last.seen)
                }
            }
            remoteTombstones += told.values
            // The iPhone passes the removals of one Mac on to the others, also of files that it never had.
            let here = Dictionary(scan.files.map { ($0.path, $0.hash) }, uniquingKeysWith: { a, _ in a })
            for removal in remoteTombstones {
                if let hash = removal.hash { state.outdate(removal.path, hash, current: here[removal.path]) }
                guard here[removal.path] == nil else { continue }
                if removal.seen != nil, removal.deleted > state.tombstones[removal.path]?.deleted ?? 0 { state.tombstones[removal.path] = removal }
                state.tombstones[removal.path]?.told = true
            }
        }
        if source == nil, case let .keep(stop) = answer {
            // The iPhone forgets that it removed these, and takes no removal of these from the Mac, so each file goes
            // back to the side that lacks it.
            for path in stop.onMac { state.tombstones[path] = nil }
            let ignored = Set(stop.onIPhone)
            // The other Macs of the library may report the same removals.
            if !siblings.isEmpty {
                for key in [key] + siblingKeys {
                    if state.returned == nil { state.returned = [:] }
                    for path in ignored { state.returned?[key, default: [:]][path] = now.timeIntervalSince1970 }
                }
            }
            remoteTombstones.removeAll { ignored.contains($0.path) }
        }
        if let own = listing.logs?[macID] {
            state.loggers = (state.loggers ?? []).union([macID])
            state.outdate(by: own, scan.files)
        } else {
            state.loggers?.remove(macID)
        }
        let logs = SyncPlanner.Logs(mac: macID, all: listing.logs ?? [:], others: Set(siblingKeys.map { String($0.prefix { $0 != "/" }) }),
                                    loggers: state.loggers ?? [])
        let evidence = SyncPlanner.evidence(base: base, siblings: siblings, older: state.older ?? [:], local: scan.files, remote: listing.files,
                                            localTombstones: state.tombstones, remoteTombstones: remoteTombstones, moves: ownMoves,
                                            returned: Set((state.returned?[key] ?? [:]).keys),
                                            waiting: Set((state.waiting?[key] ?? [:]).keys), times: .init(synced: state.synced?[key], macSynced: state.macSynced?[key]), logs: logs)
        let waiting = Dictionary(uniqueKeysWithValues: evidence.held.map { ($0, state.waiting?[key]?[$0] ?? now.timeIntervalSince1970) })
        state.waiting = (state.waiting ?? [:]).merging([key: waiting]) { _, new in new }
        let waits = evidence.held.filter { now.timeIntervalSince1970 - (waiting[$0] ?? 0) < (evidence.brief.contains($0) ? SyncPlanner.grace : SyncPlanner.patience) }
        if !waits.isEmpty { log.notice("sync: \(waits.count) files wait for the other Mac of the library") }
        let heldHere = scan.held + unsent, heldThere = listing.held ?? []
        let actions: [SyncAction]
        let stop: SyncStop?
        if let source {
            actions = SyncPlanner.replace(local: scan.files, remote: listing.files, from: source, held: heldHere + heldThere)
            let holds = SyncHeld(heldHere + heldThere + SyncPlanner.replaceHeld)
            stop = SyncPlanner.replaceStop(actions, from: source, localCount: scan.files.filter { !holds.holds($0.path) }.count,
                                           remoteCount: listing.files.filter { !holds.holds($0.path) }.count)
        } else {
            actions = SyncPlanner.plan(local: scan.files, remote: listing.files, localTombstones: Array(state.tombstones.values),
                                       remoteTombstones: remoteTombstones, base: evidence.base, macName: macName,
                                       held: heldHere + heldThere + waits)
            stop = SyncPlanner.stop(actions, localCount: scan.files.count, remoteCount: listing.files.count)
        }
        var report = SyncReport(folder: listing.name, actions: actions)
        report.moved = moved
        if let stop {
            var answered = false
            if case let .remove(given) = answer { answered = given.covers(stop) }
            if !answered {
                state = original
                report.actions = []
                report.stop = stop
                log.notice("sync: stopped before removing \(stop.onIPhone.count) files on the iPhone and \(stop.onMac.count) on the Mac")
                return report
            }
        }

        let l = Dictionary(scan.files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let r = Dictionary(listing.files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        // The hash that each path had on both sides when a copy between them succeeded.
        var transferred: [String: String] = [:]
        // The files that came from the Mac, by their paths on the iPhone.
        var fetched: [String: SyncEntry] = [:]
        // The files that this sync removed, which no side has from then on, also when the listing after it fails.
        var removed: Set<String> = []

        // The files of each side by content hash and by prefix identity, kept up to date as files are copied: a file that
        // the receiving side has already, under another path or with other tags, is cloned there, and only the bytes
        // that differ travel. An album and its deluxe edition often arrive in the same sync.
        var here = SyncIndex(scan.files)
        var there = SyncIndex(listing.files)
        let macClones = listing.features?.contains("clone") == true
        let macTails = listing.features?.contains("tail") == true

        func send(_ path: String, _ mine: SyncEntry, replaces: String?) async throws {
            guard let file = LocalFolder.resolve(path, in: root) else { throw SyncFailure.changed }
            guard try LocalFolder.currentHash(file) == mine.hash else { throw SyncFailure.changed }
            // Any failure of these falls back to sending the whole file.
            if macClones, there.path(hash: mine.hash, other: path) != nil {
                do {
                    try await remote.clone(path, modified: mine.modified, hash: mine.hash, replaces: replaces, born: mine.origin)
                    return
                } catch let error where !Task.isCancelled {
                    log.info("sync: the Mac couldn't clone a file, sending it whole: \(error.localizedDescription, privacy: .public)")
                }
            }
            if macTails, there.base(for: mine) != nil, let prefix = mine.prefix, let prefixHash = mine.prefixHash {
                do {
                    try await remote.uploadTail(path, from: file, prefix: prefix, prefixHash: prefixHash, modified: mine.modified, hash: mine.hash,
                                                replaces: replaces, born: mine.origin)
                    return
                } catch let error where !Task.isCancelled {
                    log.info("sync: the Mac couldn't take the end of a file, sending it whole: \(error.localizedDescription, privacy: .public)")
                }
            }
            try await remote.upload(path, from: file, modified: mine.modified, hash: mine.hash, replaces: replaces, born: mine.origin)
        }

        func fetch(_ path: String, _ theirs: SyncEntry, replacing previous: String?) async throws {
            guard let target = LocalFolder.resolve(path, in: root) else { throw SyncFailure.changed }
            let fm = FileManager.default
            let temporary = fm.temporaryDirectory.appendingPathComponent("sync-\(UUID().uuidString)")
            let tail = temporary.appendingPathExtension("tail")
            defer {
                try? fm.removeItem(at: temporary)
                try? fm.removeItem(at: tail)
            }
            /// The file at `temporary` is the one that the Mac listed. Read from the disk each time, unlike the size of a
            /// URL, which the URL keeps after the first read.
            func whole() -> Bool {
                let size = (try? fm.attributesOfItem(atPath: temporary.path))?[.size] as? NSNumber
                return size?.int64Value == theirs.size && ContentHash.of(temporary) == theirs.hash
            }
            var ready = false
            // The same file under another path of the iPhone: a clone, which takes no transfer and no storage.
            if let source = here.path(hash: theirs.hash, other: path), let url = LocalFolder.resolve(source, in: root) {
                ready = (try? FileClone.clone(url, to: temporary)) != nil && whole()
                if !ready { try? fm.removeItem(at: temporary) }
            }
            // Another version of the song with other tags: the start that a tag edit leaves as it is comes from a clone of
            // the iPhone's file, and only the rest from the Mac.
            if !ready, let base = here.base(for: theirs), let url = LocalFolder.resolve(base, in: root), let prefix = theirs.prefix,
               let prefixHash = theirs.prefixHash
            {
                do {
                    try FileClone.clonePrefix(url, to: temporary, length: prefix, hash: prefixHash)
                    if try await remote.downloadTail(path, from: prefix, to: tail) {
                        try FileClone.append(tail, to: temporary)
                    } else {
                        try fm.removeItem(at: temporary)
                        try fm.moveItem(at: tail, to: temporary)
                    }
                    ready = whole()
                } catch {
                    log.info("sync: the start of a file couldn't be cloned, downloading it whole: \(error.localizedDescription, privacy: .public)")
                }
                if !ready {
                    try? fm.removeItem(at: temporary)
                    try? fm.removeItem(at: tail)
                }
            }
            if !ready { try await remote.download(path, to: temporary) }
            try LocalFolder.place(temporary, at: target, size: theirs.size, hash: theirs.hash, modified: theirs.modified, replacing: previous,
                                  recycle: recycle)
        }

        /// The bytes that cross between the sides for an action, as the listings give them.
        func bytes(_ action: SyncAction) -> Int64 {
            switch action {
            case let .upload(path): l[path]?.size ?? 0
            case let .download(path): r[path]?.size ?? 0
            case .deleteLocal, .deleteRemote: 0
            case let .conflict(path, _): (l[path]?.size ?? 0) + (r[path]?.size ?? 0)
            }
        }
        var progress = SyncProgress(total: actions.count, bytesTotal: actions.reduce(Int64(0)) { $0 + bytes($1) })
        onProgress?(progress)

        for action in actions.filter({ !$0.removes }) + actions.filter(\.removes) {
            guard !Task.isCancelled else { break }
            let size = bytes(action)
            progress.started += 1
            progress.current = size
            onProgress?(progress)
            defer {
                progress.current = 0
                onProgress?(progress)
            }
            do {
                switch action {
                case let .upload(path):
                    guard let mine = l[path] else { continue }
                    try await send(path, mine, replaces: r[path]?.hash)
                    transferred[path] = mine.hash
                    there.add(mine)
                case let .download(path):
                    guard let theirs = r[path] else { continue }
                    try await fetch(path, theirs, replacing: l[path]?.hash)
                    transferred[path] = theirs.hash
                    here.add(theirs)
                    fetched[path] = theirs
                case let .deleteLocal(path):
                    guard let mine = l[path], let file = LocalFolder.resolve(path, in: root) else { continue }
                    guard try LocalFolder.currentHash(file) == mine.hash else { throw SyncFailure.changed }
                    _ = try recycle(file)
                    here.remove(path)
                    removed.insert(path)
                    // The other Macs of the library may still have it, and one that is behind would send it back.
                    if !siblings.isEmpty {
                        // With the times of the Mac's removal, which tell it from a file put back later.
                        var removal = remoteTombstones.filter { $0.path == path }.max { $0.deleted < $1.deleted }
                            ?? SyncTombstone(path: path, deleted: now.timeIntervalSince1970)
                        removal.hash = mine.hash
                        removal.told = true
                        state.tombstones[path] = removal
                    }
                case let .deleteRemote(path):
                    guard let theirs = r[path] else { continue }
                    try await remote.delete(path, hash: theirs.hash)
                    there.remove(path)
                    removed.insert(path)
                    // Done its job: a file that comes back to the Mac later comes down again. With other Macs of the
                    // library, it stays for them, and a file that comes back is told apart by when it came.
                    if siblings.isEmpty { state.tombstones[path] = nil } else { state.tombstones[path]?.told = true }
                case let .conflict(path, keptAs):
                    guard let mine = l[path], let theirs = r[path] else { continue }
                    try await remote.move(path, to: keptAs, hash: theirs.hash)
                    var kept = theirs
                    kept.path = keptAs
                    there.remove(path)
                    there.add(kept)
                    try await fetch(keptAs, kept, replacing: nil)
                    transferred[keptAs] = theirs.hash
                    fetched[keptAs] = kept
                    here.add(kept)
                    try await send(path, mine, replaces: nil)
                    transferred[path] = mine.hash
                    there.add(mine)
                }
                progress.done += 1
                progress.bytesDone += size
            } catch {
                progress.failed += 1
                progress.bytesFailed += size
                report.failures.append((action, error))
                log.error("sync: \(String(describing: action), privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            }
        }

        if actions.contains(where: { $0.path.hasPrefix("Recordings/") }) {
            NotificationCenter.default.post(name: recordingsChanged, object: nil)
        }

        // What both sides hold now is the base of the next sync.
        let merged = known.merging(l) { _, new in new }
        let end = Date().timeIntervalSince1970
        guard var after = await Task.detached(priority: .utility, operation: { LocalFolder.scan(root, known: merged) }).value else { return report }
        for (index, entry) in after.files.enumerated() {
            if let theirs = fetched[entry.path], theirs.hash == entry.hash {
                after.files[index].born = theirs.origin
            } else if let theirs = r[entry.path], theirs.hash == entry.hash, theirs.origin ?? 0 > entry.origin ?? 0 {
                // Put back on the Mac since, with the same content.
                after.files[index].born = theirs.origin
            }
        }
        let remoteAfter: MacWire.SyncListing? = actions.isEmpty ? listing : try? await remote.list()
        let mineAfter = Dictionary(after.files.map { ($0.path, $0.hash) }, uniquingKeysWith: { a, _ in a })
        let theirsAfter = remoteAfter.map { Dictionary($0.files.map { ($0.path, $0.hash) }, uniquingKeysWith: { a, _ in a }) }
        let heldAfter = SyncHeld(heldHere + after.held + heldThere + (remoteAfter?.held ?? []))
        var newBase: [String: String] = [:]
        for path in Set(mineAfter.keys).union(theirsAfter.map { Array($0.keys) } ?? Array(r.keys)) {
            if let mine = mineAfter[path], mine == theirsAfter?[path] {
                newBase[path] = mine
            } else if let copied = transferred[path] {
                // Both sides had this content when it was copied, even if one changed it since.
                newBase[path] = copied
            } else if let mine = l[path]?.hash, mine == r[path]?.hash {
                newBase[path] = mine
            } else if !removed.contains(path), let old = evidence.held.contains(path) ? base[path] : evidence.base[path] {
                // With what this sync found out, also when its copy failed: the next one has less to tell the sides apart by.
                newBase[path] = old
            }
        }
        for (path, hash) in base where newBase[path] == nil && heldAfter.holds(path) { newBase[path] = hash }
        state.bases[key] = newBase
        if key != oldKey { state.bases[oldKey] = nil }
        for entry in after.files {
            if let old = l[entry.path], old.hash != entry.hash { state.outdate(entry.path, old.hash, current: entry.hash) }
        }
        if let own = listing.logs?[macID] { state.outdate(by: own, after.files) }
        var lastLocal = Dictionary(after.files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        for (path, entry) in state.lastLocal where lastLocal[path] == nil && SyncHeld(after.held + unsent).holds(path) { lastLocal[path] = entry }
        state.lastLocal = lastLocal
        state.noteReturned(after.files, keys: siblingKeys, now: now.timeIntervalSince1970)
        state.returned = state.returned?.mapValues { paths in
            paths.filter { mineAfter[$0.key] != nil && now.timeIntervalSince1970 - $0.value < SyncPlanner.patience }
        }
        for path in transferred.keys { state.returned?[key]?[path] = nil }
        state.tombstones = SyncPlanner.tombstones(previous: [:], current: after.files, tombstones: state.tombstones, now: now)
        state.lastSync[key] = now
        state.scanned = end
        state.synced = (state.synced ?? [:]).merging([key: end]) { _, new in new }
        if let at = remoteAfter?.at { state.macSynced = (state.macSynced ?? [:]).merging([key: at]) { _, new in new } }
        if state.older?.isEmpty == false {
            let there = Set(listing.files.map(\.path)), tombstones = state.tombstones
            state.older = state.older?.filter { mineAfter[$0.key] != nil || there.contains($0.key) || tombstones[$0.key] != nil }
        }
        return report
    }
}
