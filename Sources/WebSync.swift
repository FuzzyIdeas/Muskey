import CryptoKit
import Darwin
import Foundation
#if os(macOS)
    import IOKit
#endif
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "WebSync")

/// The music folder with Two-way sync in Settings > Library, which the iPhone app syncs with its Muskey folder in both
/// directions. The Mac lists its files with a content hash, and keeps a tombstone for 30 days for each file that was
/// removed, whether from the iPhone or in Finder, so the iPhone removes its copy instead of sending it back. The iPhone
/// decides what goes where: the Mac only lists, sends, receives, moves and removes files inside the folder.
///
/// The folder is usually a real music library, so every change is checked against what the iPhone saw: a file is
/// replaced, moved or removed only while it still has the hash that the iPhone's listing had, and a replaced or
/// removed file goes to the Trash, never away for good.
enum WebSync {
    static let folderKey = "remoteSyncFolder"
    static let tombstoneAge: TimeInterval = 30 * 24 * 3600

    /// Tests point the sync at temporary folders, and move what would go to the Trash into a folder of their own.
    nonisolated(unsafe) static var testFolder: URL?
    nonisolated(unsafe) static var testStateFile: URL?
    /// Moves a file to the Trash and gives where it went.
    nonisolated(unsafe) static var moveToTrash: (URL) throws -> URL? = { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    static var folder: URL? {
        if let testFolder { return testFolder }
        return UserDefaults.standard.string(forKey: folderKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// The iPhone keeps its recordings in the Recordings folder of its synced folder. When the Mac's synced folder is
    /// the Music folder, or a folder inside it, they're kept in ~/Audio/Recordings instead, because the Music folder
    /// holds the music library. The paths stay the same for the iPhone.
    static let recordingsName = "Recordings"
    nonisolated(unsafe) static var testRecordingsFolder: URL?
    static var recordingsFolder: URL? {
        guard let folder else { return testRecordingsFolder }
        return recordingsFolder(for: folder)
    }

    /// Where the recordings of `folder` would be kept if it were the synced folder.
    static func recordingsFolder(for folder: URL) -> URL? {
        if let testRecordingsFolder { return testRecordingsFolder }
        #if os(macOS)
            let path = folder.standardizedFileURL.path
            let music = MusicFolderApps.musicFolder
            guard path == music || path.hasPrefix(music + "/") else { return nil }
            return FileManager.default.homeDirectoryForCurrentUser.appending(path: "Audio/Recordings", directoryHint: .isDirectory)
        #else
            return nil
        #endif
    }

    /// The folder that holds a path of the listing, and the path inside that folder.
    private static func place(of relative: String) -> (folder: URL, path: String)? {
        guard let folder else { return nil }
        guard let recordings = recordingsFolder else { return (folder, relative) }
        if relative.hasPrefix(recordingsName + "/") { return (recordings, String(relative.dropFirst(recordingsName.count + 1))) }
        // The synced folder's own Recordings is left out of the listing.
        if relative == recordingsName { return nil }
        return (folder, relative)
    }

    /// Recordings that are still in the synced folder's own Recordings, from an older Muskey or another Mac, are moved
    /// to the recordings folder under the same names, so the iPhone sees them where they were. A name that is taken
    /// there stays where it is.
    private static func adoptRecordings(_ folder: URL, into recordings: URL, in state: inout State, now: Double) {
        let fm = FileManager.default
        let stray = folder.appending(path: recordingsName, directoryHint: .isDirectory)
        guard fm.fileExists(atPath: stray.path),
              let walker = fm.enumerator(at: stray, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return }
        let root = stray.standardizedFileURL.path
        var moved = 0
        while let url = walker.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let inside = String(url.standardizedFileURL.path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let target = recordings.appending(path: inside)
            do {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try renameExclusive(url, to: target)
                moved += 1
                // The Macs that keep the folder in step with this one see a removal.
                if let hash = ContentHash.of(target) {
                    if state.adopted == nil { state.adopted = [:] }
                    state.adopted?[recordingsName + "/" + inside] = Adopted(hash: hash, at: now)
                }
            } catch {
                log.info("sync: a recording stays in the synced folder: \(error.localizedDescription, privacy: .public)")
            }
        }
        if moved > 0 { log.info("sync: moved \(moved) recordings out of the synced folder") }
    }

    /// Copies a recording of the Mac's microphone into the folder that the iPhone's Recordings sync with
    /// (`recordingsFolder`, or the synced folder's own Recordings), so the next sync takes it to the iPhone. The copy is
    /// a file like any other there, which stays until someone removes it on the Mac or on the iPhone. Muskey's own
    /// recordings folder never syncs, since its cache cleanup would remove the iPhone's copies too.
    ///
    /// Nothing is ever replaced: the copy waits under a name that starts with a dot until it is checked whole, and a
    /// name that another file takes gets a number after it. The same recording under its own name is left as it is.
    /// Gives the copy, or nil without a synced folder.
    static func addRecording(_ song: URL) throws -> URL? {
        guard folder != nil else { return nil }
        guard let hash = ContentHash.of(song) else { throw Failure("The recording can't be read") }
        return try lock.withLock {
            guard let folder else { return nil }
            guard (try? folder.checkResourceIsReachable()) == true else { throw Failure("The synced folder can't be reached") }
            let fm = FileManager.default
            let target = recordingsFolder ?? folder.appending(path: recordingsName, directoryHint: .isDirectory)
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            let temporary = target.appending(path: ".muskey-sync-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: temporary) }
            // A clone on the same disk takes no space until one of the files changes.
            if clonefile(song.path, temporary.path, 0) != 0 { try fm.copyItem(at: song, to: temporary) }
            guard ContentHash.of(temporary) == hash else { throw Failure("The copy of the recording is incomplete") }
            // The iPhone lists the copy by its date, which stays the time the recording was written.
            if let date = (try? song.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                try? fm.setAttributes([.modificationDate: date], ofItemAtPath: temporary.path)
            }
            let stem = song.deletingPathExtension().lastPathComponent, ext = song.pathExtension
            for number in 1 ... 100 {
                let name = (number == 1 ? stem : "\(stem) \(number)") + (ext.isEmpty ? "" : "." + ext)
                let candidate = target.appending(path: name)
                // A folder, a link or a file that can't be read takes the name too.
                let existing: String?
                do { existing = try currentHash(candidate) } catch { continue }
                if existing == hash { return candidate }
                guard existing == nil else { continue }
                do {
                    try renameExclusive(temporary, to: candidate)
                    log.info("sync: copied a recording of the Mac into the recordings folder")
                    return candidate
                } catch let error as POSIXError where error.code == .EEXIST {
                    continue
                }
            }
            throw Failure("Every name for the recording is taken")
        }
    }

    struct File: Codable, Sendable {
        var path: String
        var size: Int64
        /// Seconds since 1970.
        var modified: Double
        var hash: String
        /// When the file's attributes last changed, and its file number. With the size and the date, they tell whether
        /// the hash of the last listing still holds: a tag editor that keeps the date still changes them.
        var changed: Double?
        var inode: UInt64?
        /// For an M4A, the length of the bytes before its `moov` atom when that atom is the last one, and their content
        /// hash (`FileClone.prefix`), which the clones of one song with tags of their own share. 0 and no hash for an
        /// M4A laid out otherwise; nil for other files and for an M4A that a listing didn't look at yet.
        var prefix: Int64?
        var prefixHash: String?
        /// When this content came to this path at the latest (`FileArrivals`), by the first listing that found it.
        var arrived: Double?
        /// When this content came to this path on the first device that had it, for a file that an iPhone sent. `arrived`
        /// counts without one.
        var born: Double?
    }

    struct Tombstone: Codable, Sendable {
        let path: String
        let deleted: Double
        let hash: String?
        /// The last time that the file was known to be there, so the removal came after it. `deleted` is when a listing
        /// noticed it, which can be much later. Nil for a removal that an iPhone asked for, which knows its own times.
        var seen: Double?
        /// When a device got this removal first. The 30 days count from then, not from a listing that the Mac made for
        /// itself while no device was near.
        var served: Double?
    }

    /// A file that Muskey moved inside the folder after an edit of its tags, with its hash before and after the edit.
    struct Move: Codable, Sendable, Equatable {
        let from: String
        let to: String
        let fromHash: String?
        let toHash: String?
        /// Seconds since 1970.
        let date: Double
    }

    struct Listing: Encodable, Sendable {
        let name: String
        /// Made when the setting points at a folder, so the iPhone keeps what it knows of each folder apart, even of
        /// two folders with the same name.
        let id: String
        let files: [File]
        let tombstones: [Tombstone]
        /// Files and folders that are there but couldn't be read this time. The iPhone leaves them alone.
        let held: [String]
        /// The moves of the last 30 days, oldest first, so the iPhone renames its copy instead of removing it and
        /// downloading it again. The old path still gets its tombstone, for iPhone apps that don't read the moves.
        let moves: [Move]
        /// What this Mac can do beyond the first sync: `clone` (`receiveClone`) and `tail` (`receiveTail`). The iPhone
        /// sends whole files to a Mac that doesn't list them.
        let features: [String]
        /// The library that the folder holds (`libraryID`), or nil when the folder takes no file.
        let library: String?
        /// When the listing was made, by the Mac's clock.
        let at: Double
        /// What this Mac saw happen in the folder, and what the other Macs of the library wrote about it (`Log`), by the
        /// id of each Mac.
        let logs: [String: Log]?
    }

    static let features = ["clone", "tail"]

    /// The files as the last listing found them, which tells the removed ones apart, and the tombstones.
    private struct State: Codable {
        var folder: String
        var id: String?
        var files: [String: File] = [:]
        var tombstones: [String: Tombstone] = [:]
        var moves: [Move]?
        /// The library id that the folder had at the last listing.
        var library: String?
        /// When the last listing was made.
        var listed: Double?
        /// The contents that each path had and lost, oldest first, and since when they are kept.
        var past: [String: [Version]]?
        var since: Double?
        var adopted: [String: Adopted]?
    }

    /// A content that was at a path until another one replaced it or the file was removed.
    struct Version: Codable, Sendable, Equatable {
        let hash: String
        /// `born` of the file, or else `arrived`.
        let arrived: Double?
        /// The last time that it was known to be there, and when a listing or a change noticed that it was gone.
        let seen: Double?
        let gone: Double
    }

    /// The contents that the paths of the folder had on one Mac. Each Mac writes its own into `logsFolder`, which the sync
    /// app between the Macs copies, so a Mac can tell what another one knew when they last met. Only paths where
    /// something changed in the last 60 days are in it, and no Mac writes another one's file.
    struct Log: Codable, Sendable, Equatable {
        struct File: Codable, Sendable, Equatable {
            let hash: String
            let arrived: Double?
        }

        var since: Double
        var past: [String: [Version]]
        /// What is at the paths of `past` now, and the files that came in the last 60 days.
        var here: [String: File]
        /// The recordings that this Mac took out of the shared folder (`adoptRecordings`), which the other Macs see removed.
        var adopted: [String: Adopted]?
        /// When the log was written, at least once a day, so one of a Mac that is gone can be told.
        var at: Double?
        /// The Mac that writes the log. A Mac set up from another one has its id, and two that write one file would go on
        /// for good.
        var host: String?
        /// The files that Muskey moved after an edit of their tags, which have another content at their new place.
        var moves: [Move]?

        func same(as other: Log?) -> Bool {
            guard let other else { return false }
            return since == other.since && past == other.past && here == other.here && adopted == other.adopted && host == other.host && moves == other.moves
        }
    }

    struct Adopted: Codable, Sendable, Equatable {
        let hash: String
        let at: Double
    }

    /// Changes with the Mac, unlike everything that a move to a new Mac copies.
    nonisolated(unsafe) static var host: String? = {
        #if os(macOS)
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
            defer { IOObjectRelease(service) }
            guard let id = IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String else { return nil }
            return SHA256.hash(data: Data(id.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        #else
            return nil
        #endif
    }()

    static let logsFolder = ".muskey"
    static let pastAge: TimeInterval = 60 * 24 * 3600
    static let pastLimit = 16
    /// At most this many paths of each kind in a log, the latest ones.
    nonisolated(unsafe) static var logLimit = 4000

    /// The id that the iPhone knows this Mac by, which names its log. No log is kept without one.
    nonisolated(unsafe) static var deviceID: String?

    private static func retire(_ path: String, _ hash: String, arrived: Double?, seen: Double? = nil, in state: inout State, now: Double) {
        var versions = state.past?[path] ?? []
        versions.append(Version(hash: hash, arrived: arrived, seen: seen ?? [state.listed, arrived].compactMap(\.self).max(), gone: now))
        if state.past == nil { state.past = [:] }
        state.past?[path] = Array(versions.suffix(pastLimit))
    }

    /// Writes this Mac's log when it changed, and reads the others. A file that the sync app brought here from another Mac
    /// takes the date that it has there, unless something was removed or replaced at its path here since: then someone
    /// may have put it back.
    private static func logs(_ state: inout State, in folder: URL, now: Double) -> [String: Log]? {
        guard let id = deviceID, let since = state.since else { return nil }
        let fm = FileManager.default, place = folder.appending(path: logsFolder, directoryHint: .isDirectory)
        var result: [String: Log] = [:]
        for name in (try? fm.contentsOfDirectory(atPath: place.path)) ?? [] {
            let url = place.appending(path: name)
            let other = String(name.dropLast(5))
            guard name.hasSuffix(".json"), other != id, (1 ... 64).contains(other.count), other.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
                  let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 8 << 20,
                  let data = try? Data(contentsOf: url), let log = try? JSONDecoder().decode(Log.self, from: data)
            else { continue }
            result[other] = log
        }
        let ownFile = place.appending(path: id + ".json")
        let written = (try? Data(contentsOf: ownFile)).flatMap { try? JSONDecoder().decode(Log.self, from: $0) }
        // Another Mac with this id writes the log, so this one keeps none until that one is gone for a few days.
        if let written, written.host != host, now - (written.at ?? 0) < 3 * 24 * 3600 { return nil }
        // The recordings may lie outside the folder, where each Mac has its own.
        var past = (state.past ?? [:]).filter { !$0.key.hasPrefix(recordingsName + "/") }, whole = since
        // In one order also for files of one date, or the log would change at each listing.
        if past.count > logLimit {
            past = Dictionary(uniqueKeysWithValues: past.sorted { ($0.value.last?.gone ?? 0, $0.key) > ($1.value.last?.gone ?? 0, $1.key) }.prefix(logLimit).map { ($0.key, $0.value) })
            // What is left out counts as not known.
            whole = max(since, past.values.compactMap { $0.last?.gone }.min() ?? since)
        }
        let start = max(since, now - pastAge)
        var here: [String: Log.File] = [:]
        for (path, var file) in state.files where (past[path] != nil || file.arrived ?? 0 > start) && !path.hasPrefix(recordingsName + "/") {
            if file.arrived ?? 0 > since {
                let before = state.past?[path] ?? []
                // A version that replaced another one at once, and that wasn't here before, comes from the sync app too.
                let replaced = before.last.map { $0.gone >= file.arrived ?? 0 } == true && !before.contains { $0.hash == file.hash }
                let last = replaced ? 0 : before.last?.gone ?? 0
                // A file that an iPhone sent came with its date.
                if file.born == nil {
                    file.born = result.values.compactMap { log in
                        log.here[path].flatMap { $0.hash == file.hash ? $0.arrived : nil }
                    }.filter { last < $0 && $0 < file.arrived ?? 0 }.min()
                }
                state.files[path] = file
            }
            here[path] = Log.File(hash: file.hash, arrived: file.born ?? file.arrived)
        }
        if here.count > past.count + logLimit {
            let latest = here.filter { past[$0.key] == nil }.sorted { ($0.value.arrived ?? 0, $0.key) > ($1.value.arrived ?? 0, $1.key) }.prefix(logLimit)
            here = here.filter { past[$0.key] != nil }.merging(latest.map { ($0.key, $0.value) }) { kept, _ in kept }
        }
        var own = Log(since: whole, past: past, here: here, adopted: state.adopted, at: now, host: host, moves: state.moves)
        if let written, own.same(as: written), now - (written.at ?? 0) < 24 * 3600 {
            own.at = written.at
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            do {
                try fm.createDirectory(at: place, withIntermediateDirectories: true)
                try encoder.encode(own).write(to: ownFile, options: .atomic)
            } catch { log.info("sync: the log wasn't written: \(error.localizedDescription, privacy: .public)") }
        }
        result[id] = own
        return result
    }

    /// The moves kept, at most this many.
    static let movesLimit = 2000

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// The answer when a file isn't what the iPhone's listing saw, which the iPhone tells apart from other failures.
    static let changedText = "The file changed on the Mac"

    /// Every change to the folder and to the state, one at a time.
    private static let lock = NSLock()

    private static var stateFile: URL {
        if let testStateFile { return testStateFile }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Muskey/sync.json")
    }

    private static func loadState(_ folder: URL) -> State {
        if let data = try? Data(contentsOf: stateFile), var state = try? JSONDecoder().decode(State.self, from: data), state.folder == folder.path {
            if state.id == nil { state.id = newID() }
            return state
        }
        return State(folder: folder.path, id: newID())
    }

    private static func newID() -> String { UUID().uuidString.lowercased() }

    private static func saveState(_ state: State) {
        try? FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
    }

    // MARK: Library

    /// The file at the top of the Synced folder that names its library. Another sync app, such as Syncthing, copies it
    /// with the songs, so every Mac that keeps the folder in step gives the iPhone the same id, and the iPhone syncs with
    /// whichever of them answers. The listing leaves it out, as every hidden file. Two Macs that each made one before
    /// their folders met end with the one that the sync app keeps.
    static let libraryFile = ".muskey-library"

    private struct LibraryFile: Codable { var id: String }

    /// The library of the Synced folder as the last listing found it. The hello gives it, so nothing here waits for the
    /// folder, which may be on a drive that is slow or gone.
    static var library: String? { known.withLock { $0.folder == folder?.path ? $0.id : nil } }
    private static let known = OSAllocatedUnfairLock(initialState: (folder: String?, id: String?)(nil, nil))

    /// Reads the id in `folder`, and makes one when there is no file yet. A file that is there but can't be read is never
    /// replaced: the id of the last listing holds meanwhile.
    private static func libraryID(in folder: URL, last: String?) -> String? {
        let url = folder.appending(path: libraryFile)
        func read() -> String? {
            guard let data = try? Data(contentsOf: url), let id = try? JSONDecoder().decode(LibraryFile.self, from: data).id,
                  (8 ... 64).contains(id.count), id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            else { return nil }
            return id
        }
        if let id = read() { return id }
        // A file that went missing comes back with the id that it had.
        let id = last ?? newID()
        guard let data = try? JSONEncoder().encode(LibraryFile(id: id)) else { return last }
        do {
            try data.write(to: url, options: .withoutOverwriting)
            return id
        } catch {
            return read() ?? last
        }
    }

    #if os(macOS)
        /// Lists the folder a few seconds after something changes in it, and every half an hour, from a minute after launch.
        /// The Mac then knows which files were removed, and when, also while the iPhone synced with another Mac of the
        /// library, and its hashes are ready for the first sync. New files are read before the lock is taken, so nothing that
        /// waits for it waits for them. A folder on another drive is left to the iPhone's own requests.
        static func keepListed(after delay: Double = 60) {
            let timer = DispatchSource.makeTimerSource(queue: watchQueue)
            timer.schedule(deadline: .now() + delay, repeating: 1800, leeway: .seconds(delay < 60 ? 0 : 60))
            timer.setEventHandler {
                let before = stream?.paths
                watch()
                if stream?.paths == before { listChanges() }
            }
            timer.resume()
            listTimer = timer
        }

        /// Follows the synced folder after another one is picked.
        static func folderChanged() { watchQueue.async { if listTimer != nil { watch() } } }

        nonisolated(unsafe) private static var listTimer: DispatchSourceTimer?
        private static let watchQueue = DispatchQueue(label: "com.lowtechguys.Muskey.sync-folder", qos: .utility)
        nonisolated(unsafe) private static var stream: (paths: [String], ref: FSEventStreamRef)?
        /// When the first change since the last listing came, and whether a listing waits to be made. On `watchQueue`.
        nonisolated(unsafe) private static var firstChange: Double?
        nonisolated(unsafe) private static var lastListing: (end: Double, took: Double) = (0, 0)
        nonisolated(unsafe) private static var listWaits = false
        /// How long the changes of the folder are gathered before Muskey hears of them.
        private static let eventLatency = 2.0
        nonisolated(unsafe) static var listPause = 10.0

        private static func watch() {
            let paths = folder.flatMap { $0.path.hasPrefix("/Volumes/") ? nil : [$0.path, recordingsFolder?.path].compactMap(\.self) } ?? []
            guard stream?.paths ?? [] != paths else { return }
            if let ref = stream?.ref {
                FSEventStreamStop(ref)
                FSEventStreamInvalidate(ref)
                FSEventStreamRelease(ref)
                stream = nil
            }
            firstChange = nil
            // The changes from before are not known, so the next listing starts over.
            lastListing = (0, 0)
            defer { if stream != nil, listTimer != nil { watchQueue.async { listChanges() } } }
            guard !paths.isEmpty else { return }
            guard let ref = FSEventStreamCreate(nil, { _, _, _, _, _, _ in WebSync.noteChange() }, nil, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                                eventLatency, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return }
            FSEventStreamSetDispatchQueue(ref, watchQueue)
            guard FSEventStreamStart(ref) else {
                FSEventStreamInvalidate(ref)
                FSEventStreamRelease(ref)
                return
            }
            stream = (paths, ref)
        }

        /// Something changed: the folder is listed soon, and after a pause while the changes go on, as when an album is copied.
        private static func noteChange() {
            let now = Date().timeIntervalSince1970
            if firstChange == nil {
                firstChange = now - eventLatency - 1
                // An event of a change made during the last listing waited for it to end.
                if now - lastListing.end < eventLatency + 2 { firstChange = min(now - eventLatency - 1, lastListing.end - lastListing.took) }
            }
            guard !listWaits else { return }
            listWaits = true
            watchQueue.asyncAfter(deadline: .now() + max(1, lastListing.end + max(listPause, lastListing.took * 20) - now)) {
                listWaits = false
                listChanges()
            }
        }

        private static func listChanges() {
            guard let folder, !folder.path.hasPrefix("/Volumes/") else { return }
            let start = Date().timeIntervalSince1970, change = firstChange
            firstChange = nil
            do {
                _ = try list(served: false, warmed: warm(folder), quiet: lastListing.end > 0 ? change : nil)
            } catch {
                log.info("sync: the folder wasn't listed: \(error.localizedDescription, privacy: .public)")
                firstChange = change
                return
            }
            let end = Date().timeIntervalSince1970
            lastListing = (end, end - start)
        }

        private static func warm(_ folder: URL) throws -> [String: File] {
            let known = lock.withLock { loadState(folder).files }
            let recordings = recordingsFolder
            var files = try scan(folder, known: known, skipping: recordings == nil ? nil : recordingsName).files
            if let recordings, let more = try? scan(recordings, known: known, prefix: recordingsName) { files.merge(more.files) { kept, _ in kept } }
            return files
        }
    #endif

    // MARK: Listing

    /// Lists the folder, and adds a tombstone for each file that the last listing had and this one doesn't. A folder
    /// that can't be reached or read throws, so a drive that isn't plugged in or a folder that Muskey lost access to
    /// never reads as every file removed. A file or a folder inside that can't be read is held: it gets no tombstone,
    /// and the iPhone leaves it alone.
    ///
    /// `served` is false for a listing that no device asked for, and `warmed` are files read for it just before. Nothing
    /// in the folder changed between the last listing and `quiet`, so a file that is missing was there until then.
    static func list(now: Date = Date(), served: Bool = true, warmed: [String: File] = [:], quiet: Double? = nil) throws -> Listing {
        try lock.withLock {
            guard let folder else { throw Failure("No synced folder on the Mac") }
            guard (try? folder.checkResourceIsReachable()) == true else { throw Failure("The synced folder can't be reached") }
            guard (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil else { throw Failure("The synced folder can't be read") }
            var state = loadState(folder)
            let recordings = recordingsFolder
            if let recordings { adoptRecordings(folder, into: recordings, in: &state, now: now.timeIntervalSince1970) }
            state.adopted = state.adopted?.filter { now.timeIntervalSince1970 - $0.value.at < pastAge }
            // A warmed entry holds only while the file has the dates that it was read with.
            let before = state.files.merging(warmed) { _, new in new }
            var scan = try scan(folder, known: before, skipping: recordings == nil ? nil : recordingsName)
            if let recordings, FileManager.default.fileExists(atPath: recordings.path) {
                if let more = try? Self.scan(recordings, known: before, prefix: recordingsName) {
                    scan.files.merge(more.files) { kept, _ in kept }
                    scan.held += more.held
                } else {
                    scan.held.append(recordingsName)
                }
            }
            let held = HeldPaths(scan.held)
            var kept = scan.files
            let time = now.timeIntervalSince1970
            if state.since == nil { state.since = time }
            /// The last time that the file of the last listing was known to be there. A removal changes the date of the folder
            /// around it, so the file wasn't there later than that date, as after a sleep of the Mac, which holds events back.
            func last(_ file: File) -> Double? {
                var known = [state.listed, file.arrived].compactMap(\.self).max()
                // Another Mac may take a recording out of the shared folder, which isn't a removal.
                if let quiet, !file.path.hasPrefix(recordingsName + "/"), let listed = state.listed, quiet > listed, let around = place(of: file.path) {
                    var parent = around.folder.appending(path: around.path).deletingLastPathComponent(), info = stat()
                    while lstat(parent.path, &info) != 0, parent.path.count > around.folder.path.count { parent = parent.deletingLastPathComponent() }
                    known = max(known ?? 0, min(quiet, Double(info.st_mtimespec.tv_sec) - 1))
                }
                return known
            }
            // The same content that came again was put back, and the one before it is over.
            for (path, file) in state.files {
                guard let current = scan.files[path], current.hash != file.hash || file.arrived != nil && current.arrived != file.arrived else { continue }
                retire(path, file.hash, arrived: file.born ?? file.arrived, seen: last(file), in: &state, now: time)
            }
            for (path, file) in state.files where kept[path] == nil {
                // A file that couldn't be read keeps what the last listing knew of it, so it can still be told apart
                // later from one that was removed.
                if held.holds(path) {
                    kept[path] = file
                } else {
                    retire(path, file.hash, arrived: file.born ?? file.arrived, seen: last(file), in: &state, now: time)
                    state.tombstones[path] = Tombstone(path: path, deleted: now.timeIntervalSince1970, hash: file.hash,
                                                       seen: last(file))
                }
            }
            for path in scan.files.keys { state.tombstones[path] = nil }
            if served {
                for (path, removal) in state.tombstones where removal.served == nil { state.tombstones[path]?.served = now.timeIntervalSince1970 }
            }
            state.tombstones = state.tombstones.filter { now.timeIntervalSince1970 - ($0.value.served ?? now.timeIntervalSince1970) < tombstoneAge }
            state.listed = now.timeIntervalSince1970
            state.past = state.past?.compactMapValues { versions in
                let kept = versions.filter { time - $0.gone < pastAge }
                return kept.isEmpty ? nil : kept
            }
            state.files = kept
            state.moves = state.moves?.filter { now.timeIntervalSince1970 - $0.date < tombstoneAge }
            let library = libraryID(in: folder, last: state.library)
            state.library = library
            known.withLock { $0 = (folder.path, library) }
            let logs = logs(&state, in: folder, now: time)
            saveState(state)
            return Listing(name: folder.lastPathComponent, id: state.id ?? "", files: scan.files.keys.compactMap { state.files[$0] }.sorted { $0.path < $1.path },
                           tombstones: state.tombstones.values.sorted { $0.path < $1.path }, held: scan.held.sorted(), moves: state.moves ?? [],
                           features: features, library: library, at: now.timeIntervalSince1970, logs: logs)
        }
    }

    // MARK: Size

    /// A folder's files by their sizes alone, as the iPhone shows them before it asks for a sync.
    struct Size: Encodable, Sendable {
        struct File: Encodable, Sendable {
            let path: String
            let size: Int64
        }

        let name: String
        let bytes: Int64
        let count: Int
        /// Each file with its size, when the iPhone asks for them to tell the files that it has already.
        let files: [File]?
    }

    /// The files that a first sync of `target`, or of the synced folder for nil, would list, with the recordings that
    /// the listing adds. Nothing is hashed and the sync state stays as it is, so a folder that may become the synced
    /// folder is measured the same way.
    static func size(of target: URL?, files wanted: Bool) throws -> Size {
        guard let folder = target ?? folder else { throw Failure("No synced folder on the Mac") }
        guard (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil else { throw Failure("The folder can't be read") }
        let recordings = recordingsFolder(for: folder)
        var files = sizes(in: folder, skipping: recordings == nil ? nil : recordingsName)
        if let recordings, FileManager.default.fileExists(atPath: recordings.path) { files += sizes(in: recordings, prefix: recordingsName) }
        return Size(name: folder.lastPathComponent, bytes: files.reduce(0) { $0 + $1.size }, count: files.count, files: wanted ? files : nil)
    }

    /// The regular files that `scan` would list in `folder`, with the same folders skipped.
    private static func sizes(in folder: URL, prefix: String = "", skipping: String? = nil) -> [Size.File] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        let root = folder.standardizedFileURL.path
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        var files: [Size.File] = []
        while let url = walker.nextObject() as? URL {
            let inside = String(url.standardizedFileURL.path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !inside.isEmpty else { continue }
            if let skipping, inside == skipping {
                walker.skipDescendants()
                continue
            }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            guard values.isRegularFile == true else {
                if MusicFolderApps.skips(url) { walker.skipDescendants() }
                continue
            }
            files.append(Size.File(path: prefix.isEmpty ? inside : prefix + "/" + inside, size: Int64(values.fileSize ?? 0)))
        }
        return files
    }

    // MARK: Backup

    /// The name of the folder that holds the backups, on the Mac and on the iPhone.
    static let backupsName = "Muskey Backups"

    /// Where the backups go: Muskey Backups in the Music folder, or else in the home folder, or else in Muskey's
    /// Application Support folder. A place inside the Synced folder or inside a music folder of Settings > Library
    /// is skipped, since the backup would sync back to the iPhone or show in the library twice.
    static func backupsRoot(home: URL, avoiding folders: [String]) -> URL {
        // A folder that doesn't exist yet is named through the real path of its parent: /var is /private/var.
        let avoided = folders.map { path in
            FileManager.default.fileExists(atPath: path) ? realPathOf(path)
                : realPathOf((path as NSString).deletingLastPathComponent) + "/" + (path as NSString).lastPathComponent
        }
        let candidates = [
            home.appending(path: "Music", directoryHint: .isDirectory),
            home,
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Muskey", directoryHint: .isDirectory),
        ]
        for parent in candidates {
            let root = realPathOf(parent.path) + "/" + backupsName
            if !avoided.contains(where: { root == $0 || root.hasPrefix($0 + "/") }) { return URL(fileURLWithPath: root, isDirectory: true) }
        }
        return URL(fileURLWithPath: realPathOf(candidates[2].path) + "/" + backupsName, isDirectory: true)
    }

    /// The time in the name of a backup folder: `2026-12-14 15.04.22`, the same in every region.
    static func backupStamp(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return format.string(from: date)
    }

    #if os(macOS)
        /// Copies the files that the listing lists into a dated folder of `backupsRoot`, before the iPhone replaces the
        /// folder's contents with its own files. Recordings are left out, since a replace never touches them. A file on
        /// the same APFS disk is cloned, which takes no disk space until one of the copies changes; a full copy happens
        /// only once the disk is known to have room for every file. Each copy is checked by its size before the backup
        /// counts as made. Gives the backup folder.
        static func backup(musicFolders: [String], home: URL = FileManager.default.homeDirectoryForCurrentUser, now: Date = Date()) throws -> URL {
            let files = try list(now: now).files.filter { $0.path != recordingsName && !$0.path.hasPrefix(recordingsName + "/") }
            return try lock.withLock {
                guard let folder else { throw Failure("No synced folder on the Mac") }
                let fm = FileManager.default
                var avoided = musicFolders + [folder.path]
                if let recordingsFolder { avoided.append(recordingsFolder.path) }
                let root = backupsRoot(home: home, avoiding: avoided)
                var target = root.appending(path: "\(folder.lastPathComponent) \(backupStamp(now))", directoryHint: .isDirectory)
                var number = 2
                while fm.fileExists(atPath: target.path) {
                    target = root.appending(path: "\(folder.lastPathComponent) \(backupStamp(now)) \(number)", directoryHint: .isDirectory)
                    number += 1
                }
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                let total = files.reduce(Int64(0)) { $0 + $1.size }
                var roomChecked = false
                for file in files {
                    guard let source = resolve(file.path) else { throw Failure("That path isn't in the synced folder") }
                    let copy = target.appending(path: file.path)
                    try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if clonefile(source.path, copy.path, 0) != 0 {
                        if !roomChecked {
                            let free = (try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
                            if let free, free < total { throw Failure("Not enough disk space for the backup") }
                            roomChecked = true
                        }
                        try fm.copyItem(at: source, to: copy)
                    }
                    let size = (try? copy.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
                    let original = (try? source.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
                    guard size != nil, size == original else { throw Failure("The backup of a file is incomplete") }
                }
                log.info("sync: backed up \(files.count) files of the synced folder")
                return target
            }
        }
    #endif

    /// Finder gives a file this creation date while it copies it (kMagicBusyCreationDate, in seconds since 1904).
    static let busyDate = Date(timeIntervalSince1970: 0x4F3A_FDB0 - 2_082_844_800)

    struct Scan {
        var files: [String: File] = [:]
        var held: [String] = []
    }

    /// The files of `folder` with their hashes, reusing the hash of `known` for a file whose size, dates and file
    /// number didn't change. Hidden files, and files that Finder is still copying, are left out. `prefix` goes before
    /// every path, and the item at the path `skipping` is left out with everything inside it.
    static func scan(_ folder: URL, known: [String: File], prefix: String = "", skipping: String? = nil) throws -> Scan {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .attributeModificationDateKey,
                                      .fileIdentifierKey, .creationDateKey]
        let root = folder.standardizedFileURL.path
        func relative(_ url: URL) -> String {
            let inside = String(url.standardizedFileURL.path.dropFirst(root.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !prefix.isEmpty else { return inside }
            return inside.isEmpty ? prefix : prefix + "/" + inside
        }
        final class Errors: @unchecked Sendable { var paths: [String] = [] }
        let errors = Errors()
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                          errorHandler: { url, _ in
                                                              errors.paths.append(relative(url))
                                                              return true
                                                          })
        else { throw Failure("The synced folder can't be read") }
        var result = Scan()
        var arrivals = FileArrivals(now: Date().timeIntervalSince1970)
        while let url = walker.nextObject() as? URL {
            let path = relative(url)
            guard !path.isEmpty else { continue }
            if let skipping, path == skipping {
                walker.skipDescendants()
                continue
            }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                result.held.append(path)
                continue
            }
            guard values.isRegularFile == true else {
                if MusicFolderApps.skips(url) { walker.skipDescendants() }
                continue
            }
            if let created = values.creationDate, abs(created.timeIntervalSince(busyDate)) < 1 {
                result.held.append(path)
                continue
            }
            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            let changed = values.attributeModificationDate?.timeIntervalSince1970
            let inode = values.fileIdentifier
            if let entry = known[path], entry.size == size, entry.modified == modified, entry.changed != nil, entry.changed == changed,
               entry.inode == inode
            {
                var entry = entry
                if entry.arrived == nil { entry.arrived = arrivals.latest(url, changed: changed, depth: walker.level - 1) }
                result.files[path] = withPrefix(entry, url)
            } else if let hash = ContentHash.of(url) {
                var file = File(path: path, size: size, modified: modified, hash: hash, changed: changed, inode: inode)
                // The same file with a date or a tag of Finder that changed isn't a new arrival. Another file with the same
                // content may have been put back since.
                let same = known[path].flatMap { $0.hash == hash && $0.inode == inode ? $0 : nil }
                file.born = same?.born
                file.arrived = same?.arrived ?? arrivals.latest(url, changed: changed, depth: walker.level - 1)
                result.files[path] = withPrefix(file, url)
            } else {
                result.held.append(path)
            }
        }
        // The folder itself failed: nothing in it can be told apart from removed.
        if errors.paths.contains("") { throw Failure("The synced folder can't be read") }
        result.held += errors.paths
        return result
    }

    /// An M4A with its prefix identity, read once: an entry of the last listing keeps it while the file stays the same.
    static func withPrefix(_ file: File, _ url: URL) -> File {
        guard file.prefix == nil, FileClone.isMP4(file.path) else { return file }
        var file = file
        let prefix = FileClone.prefix(of: url)
        file.prefix = prefix?.length ?? 0
        file.prefixHash = prefix?.hash
        return file
    }

    /// Paths that a listing couldn't read, which hold everything inside them too.
    struct HeldPaths {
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

    // MARK: Paths

    /// A path sent by the iPhone as a file inside the folder, or nil: no empty, hidden, `.` or `..` parts, no link at
    /// the path itself, and no link inside the folder that leads out of it.
    static func resolve(_ relative: String) -> URL? {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains("\0"), relative.utf8.count < 1024 else { return nil }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && $0.utf8.count <= 255 }) else { return nil }
        guard let (folder, inside) = place(of: relative), !inside.isEmpty else { return nil }
        let url = folder.appending(path: inside).standardizedFileURL
        let root = folder.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        // The deepest folder of the path that exists already, with its links followed, must lie inside the folder. The
        // recordings folder may not exist yet, and then the walk stops at it.
        let top = folder.standardizedFileURL.path.count
        var existing = url.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: existing.path), existing.path.count > top { existing = existing.deletingLastPathComponent() }
        guard (existing.resolvingSymlinksInPath().path + "/").hasPrefix(root) else { return nil }
        // A link at the path would be followed by a read, out of the folder.
        var info = stat()
        if lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK { return nil }
        return url
    }

    /// The hash of the file at `url`, or nil when nothing is there. Throws for a folder, a link or a file that can't be
    /// read, which a sync never replaces or removes. A name that differs only by case or by how its accents are
    /// written finds the same file on a Mac disk, so it counts as taken.
    static func currentHash(_ url: URL) throws -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw Failure("The file can't be read")
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure("Something other than a file is there") }
        guard let hash = ContentHash.of(url) else { throw Failure("The file can't be read") }
        return hash
    }

    /// Renames `from` to `to` without ever replacing a file at `to`.
    static func renameExclusive(_ from: URL, to: URL) throws {
        if renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        // Some disks (FAT, network shares) can't rename exclusively: check, then rename.
        guard code == ENOTSUP || code == EINVAL else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        var info = stat()
        guard lstat(to.path, &info) != 0, errno == ENOENT else { throw POSIXError(.EEXIST) }
        guard rename(from.path, to.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    // MARK: Changes

    /// Puts a file that the iPhone sent at `relative`, with its date. `hash` is the content hash of the file that the
    /// iPhone sent, and `replaces` the hash of the Mac's file that the iPhone's listing had at that path, or `none` for
    /// no file. When the folder holds something else there now (a file changed or added after the listing, or a name
    /// that differs only by case), nothing is written. A file that is replaced goes to the Trash.
    ///
    /// The file arrives under a hidden name next to its place and is checked before it is renamed, so a copy that
    /// fails halfway never leaves part of a file under the real name. Without `hash` and `replaces`, from an iPhone app
    /// made before these checks, the file is still written whole and the old one still goes to the Trash.
    static func receive(_ upload: URL, at relative: String, modified: Double?, hash: String? = nil, replaces: String? = nil, born: Double? = nil) throws -> File {
        try lock.withLock {
            guard folder != nil, resolve(relative) != nil else { throw Failure("That path isn't in the synced folder") }
            if let hash, ContentHash.of(upload) != hash { throw Failure("The file didn't arrive whole") }
            return try put(at: relative, modified: modified, hash: hash, replaces: replaces, born: born) { temporary in
                try FileManager.default.moveItem(at: upload, to: temporary)
            }
        }
    }

    /// Puts a clone of a file of the folder that has the content hash `hash` at `relative`, for an iPhone that has the
    /// same song under another path, so the iPhone sends no bytes. The checks are those of `receive`. Throws when no
    /// file of the last listing still has that hash.
    static func receiveClone(hash: String, at relative: String, modified: Double?, replaces: String?, born: Double? = nil) throws -> File {
        try lock.withLock {
            guard let folder else { throw Failure("No synced folder on the Mac") }
            let paths = loadState(folder).files.values.filter { $0.hash == hash && $0.path != relative }.map(\.path).sorted()
            guard let source = paths.lazy.compactMap({ resolve($0) }).first(where: { (try? currentHash($0)) == hash }) else {
                throw Failure("No file with that content on the Mac")
            }
            let file = try put(at: relative, modified: modified, hash: hash, replaces: replaces, born: born) { temporary in
                try FileClone.clone(source, to: temporary)
            }
            log.info("sync: cloned a file that the synced folder has under another path")
            return file
        }
    }

    /// Puts at `relative` another version of a song that the folder has, which differs only after its first `prefix`
    /// bytes, like an M4A with other tags: a file of the last listing whose prefix identity is `prefix` and
    /// `prefixHash` is cloned and cut to that length, and `tail`, the rest of the iPhone's file, is added after it.
    /// The file at `relative` itself is tried first, since a tag edit keeps the path. The result must have the
    /// content hash `hash`, and the other checks are those of `receive`.
    static func receiveTail(_ tail: URL, prefix: Int64, prefixHash: String, at relative: String, modified: Double?, hash: String,
                            replaces: String?, born: Double? = nil) throws -> File {
        try lock.withLock {
            guard let folder else { throw Failure("No synced folder on the Mac") }
            let candidates = loadState(folder).files.values.filter { $0.prefix == prefix && $0.prefixHash == prefixHash }
            let paths: [String] = candidates.map(\.path).sorted { a, b in
                if (a == relative) != (b == relative) { return a == relative }
                return a < b
            }
            guard prefix > 0, let base = paths.lazy.compactMap({ resolve($0) }).first(where: {
                (try? currentHash($0)) != nil && ContentHash.of($0, length: prefix) == prefixHash
            }) else {
                throw Failure("No file on the Mac starts like that one")
            }
            let file = try put(at: relative, modified: modified, hash: hash, replaces: replaces, born: born) { temporary in
                try FileClone.clonePrefix(base, to: temporary, length: prefix, hash: prefixHash)
                try FileClone.append(tail, to: temporary)
            }
            log.info("sync: received the tail of a file that shares its start with another file of the synced folder")
            return file
        }
    }

    /// What `receive`, `receiveClone` and `receiveTail` share, with the lock held. `fill` writes the new file under a
    /// hidden name next to its place, and the file is checked against `hash` before it is renamed into place.
    private static func put(at relative: String, modified: Double?, hash: String?, replaces: String?, born: Double?, fill: (URL) throws -> Void) throws -> File {
        guard let folder, let target = resolve(relative) else { throw Failure("That path isn't in the synced folder") }
        let fm = FileManager.default
        let existing = try currentHash(target)
        switch replaces {
        case "none"?:
            guard existing == nil else { throw Failure(changedText) }
        case let expected?:
            guard existing == expected else { throw Failure(changedText) }
        case nil:
            break
        }
        var state = loadState(folder)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = target.deletingLastPathComponent().appending(path: ".muskey-sync-\(UUID().uuidString)")
        do {
            try fill(temporary)
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
        if let hash, ContentHash.of(temporary) != hash {
            try? fm.removeItem(at: temporary)
            throw Failure("The file didn't arrive whole")
        }
        if let modified, modified.isFinite, modified > 0 {
            try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: temporary.path)
        }
        var trashed: URL?
        if existing != nil {
            do {
                trashed = try moveToTrash(target)
            } catch {
                try? fm.removeItem(at: temporary)
                throw error
            }
        }
        do {
            try renameExclusive(temporary, to: target)
        } catch {
            // The old file goes back in its place.
            if let trashed { try? renameExclusive(trashed, to: target) }
            try? fm.removeItem(at: temporary)
            throw error
        }
        var file = try entry(target, path: relative)
        // A date in the future, from a device whose clock is wrong, says nothing.
        file.born = born.flatMap { $0.isFinite && $0 > 0 && $0 <= file.arrived ?? 0 ? $0 : nil }
        if let existing { retire(relative, existing, arrived: state.files[relative].flatMap { $0.born ?? $0.arrived }, in: &state, now: file.arrived ?? 0) }
        state.files[relative] = file
        state.tombstones[relative] = nil
        saveState(state)
        log.info("sync: received a file of \(file.size) bytes")
        return file
    }

    /// Moves a file removed on the iPhone to the Trash, so nothing the iPhone removes is lost for good, and keeps its
    /// tombstone. With `hash`, a file that changed since the iPhone's listing stays.
    static func delete(_ relative: String, hash: String? = nil, now: Date = Date()) throws {
        try lock.withLock {
            guard let folder, let target = resolve(relative) else { throw Failure("That path isn't in the synced folder") }
            var state = loadState(folder)
            let existing = try currentHash(target)
            if let hash, let existing, existing != hash { throw Failure(changedText) }
            if existing != nil { _ = try moveToTrash(target) }
            state.tombstones[relative] = Tombstone(path: relative, deleted: now.timeIntervalSince1970, hash: existing ?? state.files[relative]?.hash)
            if let existing { retire(relative, existing, arrived: state.files[relative].flatMap { $0.born ?? $0.arrived }, in: &state, now: now.timeIntervalSince1970) }
            state.files[relative] = nil
            saveState(state)
            log.info("sync: moved a file to the Trash")
        }
    }

    /// Renames the Mac's copy of a file, before the iPhone sends its own copy of a file that changed on both sides, or
    /// after the iPhone moved its copy when its tags were edited. With `hash`, a file that changed since the iPhone's
    /// listing stays where it is. Nothing at `to` is ever replaced, apart from the file itself when only the case of
    /// its name changes.
    /// With `record`, the move came from an edit of the file's tags on an iPhone, and is listed for the other ones.
    static func move(_ from: String, to: String, hash: String? = nil, record: Bool = false, now: Date = Date()) throws -> File {
        try lock.withLock {
            guard let folder, let source = resolve(from), let target = resolve(to) else { throw Failure("That path isn't in the synced folder") }
            guard let existing = try currentHash(source) else { throw Failure("The file isn't there") }
            if let hash, existing != hash { throw Failure(changedText) }
            let caseOnly = sameName(from, to) && sameFile(source, target)
            if !caseOnly, try currentHash(target) != nil { throw Failure("A file is already there") }
            var state = loadState(folder)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if caseOnly {
                guard rename(source.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            } else {
                try renameExclusive(source, to: target)
            }
            let file = try entry(target, path: to)
            retire(from, existing, arrived: state.files[from].flatMap { $0.born ?? $0.arrived }, in: &state, now: now.timeIntervalSince1970)
            state.files[from] = nil
            state.files[to] = file
            state.tombstones[to] = nil
            if record {
                var moves = state.moves ?? []
                moves.append(Move(from: from, to: to, fromHash: existing, toHash: existing, date: now.timeIntervalSince1970))
                if moves.count > movesLimit { moves.removeFirst(moves.count - movesLimit) }
                state.moves = moves
                // A song moved to the place of its new tags leaves its old album folder behind.
                let top = folder.standardizedFileURL.path + "/"
                var parent = source.deletingLastPathComponent()
                while parent.standardizedFileURL.path.hasPrefix(top),
                      let names = try? FileManager.default.contentsOfDirectory(atPath: parent.path), names.allSatisfy({ $0 == ".DS_Store" }) {
                    for name in names { try? FileManager.default.removeItem(at: parent.appendingPathComponent(name)) }
                    guard (try? FileManager.default.removeItem(at: parent)) != nil else { break }
                    parent = parent.deletingLastPathComponent()
                }
            }
            saveState(state)
            return file
        }
    }

    /// Two paths that a Mac disk takes for one file: they differ only by case or by how their accents are written.
    static func sameName(_ a: String, _ b: String) -> Bool {
        a.precomposedStringWithCanonicalMapping.lowercased() == b.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Both paths name the same file, as two spellings of a name do on a disk that ignores case.
    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        var first = stat(), second = stat()
        guard lstat(a.path, &first) == 0, lstat(b.path, &second) == 0 else { return false }
        return first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    /// Keeps a move that Muskey made inside the folder after an edit of a song's tags, for the next listings. Paths
    /// outside the folder, and edits that didn't move the file, are left out.
    static func recordMove(from: URL, to: URL, fromHash: String?, toHash: String?, now: Date = Date()) {
        guard from.path != to.path else { return }
        lock.withLock {
            guard let folder else { return }
            // The folder and the file may be named with or without the links that macOS puts in paths, like /private.
            let roots = Set([folder.path, folder.standardizedFileURL.path, realPathOf(folder.path)]).map { $0 + "/" }
            func inside(_ url: URL) -> String? {
                for path in Set([url.path, url.standardizedFileURL.path]) {
                    guard let root = roots.first(where: { path.hasPrefix($0) }) else { continue }
                    let relative = String(path.dropFirst(root.count))
                    return relative.isEmpty || relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }) ? nil : relative
                }
                return nil
            }
            guard let old = inside(from), let new = inside(to) else { return }
            var state = loadState(folder)
            var moves = state.moves ?? []
            moves.append(Move(from: old, to: new, fromHash: fromHash, toHash: toHash, date: now.timeIntervalSince1970))
            moves.removeAll { now.timeIntervalSince1970 - $0.date >= tombstoneAge }
            if moves.count > movesLimit { moves.removeFirst(moves.count - movesLimit) }
            state.moves = moves
            saveState(state)
        }
    }

    private static func realPathOf(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func entry(_ url: URL, path: String) throws -> File {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .attributeModificationDateKey, .fileIdentifierKey])
        guard let hash = ContentHash.of(url) else { throw Failure("The file can't be read") }
        return withPrefix(File(path: path, size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0,
                               hash: hash, changed: values.attributeModificationDate?.timeIntervalSince1970, inode: values.fileIdentifier,
                               arrived: Date().timeIntervalSince1970), url)
    }
}
