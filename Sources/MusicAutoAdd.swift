import AVFoundation
import Combine
import CoreServices
import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "MusicAutoAdd")

/// Add downloads to Apple Music: songs that Muskey downloaded (Add Album or a link, on this Mac, another Mac or the iPhone)
/// and that land in the music folders of Settings > Library are handed to the Music app through its "Automatically Add
/// to Music" folder, which Music watches and adds to its library. Muskey never talks to Music and never reads its
/// library.
///
/// A download is known by the encoder in its tags (`AlbumNames.encoder`). Songs that Music copied into its media folder
/// itself, or that another Mac's Music put there, are already in the library: handed over again, Music would list them
/// twice.
///
/// Music moves every file it takes from that folder into its media folder, as `Album Artist/Album/01 Title.m4a`, and
/// replaces any file that is already at that place, even a different song. So a song is handed over only when it
/// already sits at the place that Music gives it: Music then replaces it with an identical copy, and its library gets
/// the song where it is. A song anywhere else inside the media folder, like a link download at the top of the folder,
/// would end up there twice, so it is moved to that place first, unless another file is there. A song outside the
/// media folder is copied in, as Add to Library does.
///
/// A copy waits in that folder until Music runs, which can be days later. When its song is renamed, edited or removed
/// meanwhile, by Muskey or by a sync app that carries an edit made on another Mac, the copy is taken back: Music would
/// file it at the place its old tags give, so a renamed song would come back under its old name and a song edited in
/// place would lose the edit. A song that is still there is handed over again as it is now.
///
/// The songs that were in the folders when the setting was turned on, or when a folder was added, are never handed
/// over: only the ones that arrive after.
@MainActor final class MusicAutoAdd: ObservableObject {
    static let shared = MusicAutoAdd()

    /// Songs in the Automatically Add folder, which Music takes the next time it runs.
    @Published private(set) var waiting = 0
    /// The setting is on but the Music app's Automatically Add folder wasn't found.
    @Published private(set) var missingFolder = false

    /// The formats that Music adds. Anything else would land in its Not Added folder.
    nonisolated static let formats: Set<String> = ["m4a", "mp3", "aac", "aif", "aiff", "wav"]

    private struct State: Codable {
        /// The folders that were walked for songs that were there before.
        var roots: [String] = []
        /// Every song that was seen, by its path in the form that `key` gives.
        var known: Set<String> = []
        /// The copies in the Automatically Add folder that Music hasn't taken yet, by their file name there. Nil in the
        /// state of a version that didn't follow its copies.
        var handed: [String: Handed]?
    }

    /// A copy in the Automatically Add folder: the song it was copied from, with the size and date that the song had
    /// then, and the song's new path after Muskey moved it.
    private struct Handed: Codable {
        var song: String
        var size: Int
        var modified: Double
        var movedTo: String?
    }

    private var state = State()
    private var stream: FSEventStreamRef?
    private var watched: [String] = []
    /// The Automatically Add folder that was found when the watch started.
    private var add: URL?
    /// Songs that appeared, with the size and date they had when last looked at, until they stay the same for a while.
    private var settling: [String: (size: Int, modified: Date, since: Date)] = [:]
    private var timer: Timer?
    private var dirty = false
    private var generation = 0

    private init() {}

    private static var stateFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Muskey/music-auto-add.json")
    }

    // MARK: Folders of the Music app

    /// The Automatically Add folder of the Music app, looked for in the places where Music keeps its media folder.
    /// Music's preferences aren't read: they are private to Music, and a library that was moved keeps an old address
    /// there. The home folder comes first: with the media folder there, Music files songs straight into the Music
    /// folder, and an older Automatically Add folder may still be left in the Music folder. The Music folder comes
    /// before the Music library, which macOS guards with the Media & Apple Music permission.
    nonisolated static func addFolder() -> URL? {
        let fm = FileManager.default
        let music = fm.urls(for: .musicDirectory, in: .userDomainMask)[0]
        for media in [fm.homeDirectoryForCurrentUser, music, music.appending(path: "Music/Media.localized"), music.appending(path: "Music/Media")] {
            for name in ["Automatically Add to Music.localized", "Automatically Add to Music"] {
                var folder: ObjCBool = false
                let url = media.appending(path: name)
                if fm.fileExists(atPath: url.path, isDirectory: &folder), folder.boolValue { return url }
            }
        }
        return nil
    }

    /// Looks into the folder of the Music library, which makes macOS ask for the Media & Apple Music permission the first
    /// time, and waits for the answer.
    nonisolated static func askForLibrary() {
        let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
        _ = try? FileManager.default.contentsOfDirectory(atPath: music.appending(path: "Music").path)
    }

    // MARK: Turning it on and off

    /// Starts or stops the watch after a change of the setting or of the Music folders.
    func update() {
        generation += 1
        let prefs = Preferences.shared
        stop()
        guard prefs.addToMusic else {
            add = nil
            missingFolder = false
            waiting = 0
            if FileManager.default.fileExists(atPath: Self.stateFile.path) { try? FileManager.default.removeItem(at: Self.stateFile) }
            state = State()
            return
        }
        let roots = prefs.remoteFolders.map { URL(fileURLWithPath: realPath($0), isDirectory: true).path }
        let run = generation
        loadState()
        let fresh = roots.filter { !state.roots.contains($0) }
        let old = roots.filter { state.roots.contains($0) }
        Task { @MainActor in
            // A look inside the Music library waits while macOS asks for the Media & Apple Music permission, so the
            // folders are looked at off the main thread.
            let add = await Task.detached { Self.addFolder() }.value
            guard run == self.generation else { return }
            guard let add else {
                self.missingFolder = true
                return log.info("no Automatically Add to Music folder")
            }
            self.missingFolder = false
            // Songs of a folder walked for the first time were there before: they are only remembered. Songs of a
            // folder walked before that weren't seen yet arrived while Muskey wasn't running. A folder that can't be
            // read (a drive that isn't connected, or a folder that macOS keeps closed) isn't walked: its songs would
            // all count as new once it can be read.
            let opened = await Task.detached { fresh.filter(Self.readable) }.value
            let before = await Task.detached { Self.songs(in: opened) }.value
            let now = await Task.detached { Self.songs(in: old) }.value
            guard run == self.generation else { return }
            self.state.known.formUnion(before.map(Self.key))
            self.state.roots = old + opened
            self.dirty = true
            self.saveState()
            if !opened.isEmpty { log.info("remembered \(before.count) songs that were in the Music folders before") }
            for root in fresh where !opened.contains(root) { log.info("a Music folder can't be read: \(root, privacy: .public)") }
            self.watch(old + opened, add: add)
            if self.state.handed == nil { await self.followOldCopies(in: add, songs: before + now) }
            guard run == self.generation else { return }
            let arrived = now.filter { !self.state.known.contains(Self.key($0)) }
            if !arrived.isEmpty { log.info("\(arrived.count) songs arrived while Muskey wasn't running") }
            for path in arrived { self.noticed(path) }
        }
    }

    /// Follows the setting and the Music folders from launch on.
    private var observers: [Any] = []

    func start() {
        let prefs = Preferences.shared
        observers = [
            prefs.$addToMusic.removeDuplicates().dropFirst().sink { _ in Task { @MainActor in MusicAutoAdd.shared.update() } },
            prefs.$remoteFolders.removeDuplicates().dropFirst().sink { _ in Task { @MainActor in MusicAutoAdd.shared.update() } },
        ]
        update()
    }

    private func stop() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        timer?.invalidate()
        timer = nil
        settling = [:]
    }

    private func watch(_ roots: [String], add: URL) {
        watched = roots
        self.add = add
        countWaiting(in: add)
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { MusicAutoAdd.shared.tick() }
        }
        guard !roots.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, _, count, paths, flags, _ in
            guard let list = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            var changed: [String] = []
            for i in 0 ..< count {
                let flag = Int(flags[i])
                guard flag & kFSEventStreamEventFlagItemIsFile != 0,
                      flag & (kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemModified) != 0
                else { continue }
                changed.append(list[i])
            }
            guard !changed.isEmpty else { return }
            MainActor.assumeIsolated { for path in changed { MusicAutoAdd.shared.noticed(path) } }
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        guard let created = FSEventStreamCreate(nil, callback, &context, roots as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1, flags)
        else { return log.error("couldn't watch the Music folders") }
        stream = created
        FSEventStreamSetDispatchQueue(created, .main)
        FSEventStreamStart(created)
        log.info("watching \(roots.count) Music folders for new songs")
    }

    // MARK: New songs

    /// A song file appeared or changed. A song that was seen before is left alone, which also covers the copy that
    /// Music puts back in place.
    private func noticed(_ path: String) {
        let url = URL(fileURLWithPath: path)
        guard Self.formats.contains(url.pathExtension.lowercased()), !Self.hidden(url), !Self.inOtherApp(url),
              watched.contains(where: { path.hasPrefix($0 + "/") }), !state.known.contains(Self.key(path))
        else { return }
        if settling[path] == nil { settling[path] = (-1, .distantPast, Date()) }
    }

    /// A sync app or a download writes a song for a while, so a song is handed over once its size and date stayed
    /// the same for a few seconds.
    private func tick() {
        if let add {
            withdrawStale(in: add)
            countWaiting(in: add)
        }
        guard !settling.isEmpty else { return }
        for (path, seen) in settling {
            guard let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize, let modified = values.contentModificationDate
            else {
                settling[path] = nil
                continue
            }
            if size != seen.size || modified != seen.modified {
                settling[path] = (size, modified, Date())
            } else if Date().timeIntervalSince(seen.since) >= 4, Date().timeIntervalSince(modified) >= 4 {
                settling[path] = nil
                state.known.insert(Self.key(path))
                dirty = true
                let url = URL(fileURLWithPath: path)
                Task { @MainActor in await self.handOver(url) }
            }
        }
        saveState()
    }

    private func handOver(_ url: URL) async {
        guard let add else { return }
        let media = add.deletingLastPathComponent().appending(path: "Music")
        guard let tags = await MusicPlace.read(url) else {
            return log.info("not added to Music, its tags couldn't be read: \(url.lastPathComponent, privacy: .public)")
        }
        guard tags.fromMuskey else {
            return log.info("not added to Music, it isn't a download of Muskey: \(url.lastPathComponent, privacy: .public)")
        }
        guard let place = tags.place(ext: url.pathExtension) else {
            return log.info("not added to Music, it has a name whose place in Music isn't known: \(url.lastPathComponent, privacy: .public)")
        }
        let target = media.appending(path: place)
        let inside = Self.key(url.path).hasPrefix(Self.key(realPath(media.path)) + "/")
        var song = url
        if inside, Self.key(url.path) != Self.key(realPath(target.path)) {
            // Handed over where it is, the song would be filed a second time at the place that Music gives it, so it
            // is moved there first. A file that is already there, even another song, is never replaced.
            let fm = FileManager.default
            guard !fm.fileExists(atPath: target.path) else {
                return log.info("not added to Music, another file is at its place: \(target.path, privacy: .public)")
            }
            state.known.insert(Self.key(target.path))
            do {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: url, to: target)
                song = target
                log.info("moved to the place Music gives it: \(url.path, privacy: .public) to \(place, privacy: .public)")
            } catch {
                return log.error("couldn't move a song to the place Music gives it: \(error.localizedDescription, privacy: .public)")
            }
        }
        state.known.insert(Self.key(target.path))
        dirty = true
        saveState()
        do {
            let name = try Self.copy(song, into: add)
            if let stamp = Self.stamp(of: song) {
                var handed = state.handed ?? [:]
                handed[name] = Handed(song: song.path, size: stamp.size, modified: stamp.modified)
                state.handed = handed
                dirty = true
                saveState()
            }
            log.info("handed to Music: \(song.path, privacy: .public)")
        } catch {
            log.error("couldn't hand a song to Music: \(error.localizedDescription, privacy: .public)")
        }
        countWaiting(in: add)
    }

    /// Muskey moved a song itself, after an edit of its tags or a move from the iPhone. A song that was seen at its old
    /// place stays known at the new one, so it isn't handed to Music a second time.
    func moved(from: String, to: String) {
        // A copy of the song that waits for Music still has the tags that gave it the old place.
        if var handed = state.handed {
            let old = [Self.key(from), Self.key(realPath(from))]
            for (name, copy) in handed where old.contains(Self.key(copy.song)) || copy.movedTo.map({ old.contains(Self.key($0)) }) == true {
                handed[name]?.movedTo = to
            }
            state.handed = handed
            dirty = true
        }
        guard state.known.contains(Self.key(from)) || state.known.contains(Self.key(realPath(from))) else { return saveState() }
        state.known.insert(Self.key(to))
        state.known.insert(Self.key(realPath(to)))
        settling[to] = nil
        dirty = true
        saveState()
    }

    /// Copies a song into the Automatically Add folder in one step, so Music never takes a file that is half written:
    /// the copy is made with the song's date in a temporary folder on the same disk, then moved in. The temporary
    /// folder is outside the Music folder, which a sync app may be watching.
    /// Gives the name of the copy in the Automatically Add folder.
    @discardableResult nonisolated static func copy(_ url: URL, into add: URL) throws -> String {
        let fm = FileManager.default
        let scratch = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: add, create: true)
        defer { try? fm.removeItem(at: scratch) }
        let temporary = scratch.appending(path: "song.\(url.pathExtension)")
        try fm.copyItem(at: url, to: temporary)
        if let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
            try? fm.setAttributes([.modificationDate: modified], ofItemAtPath: temporary.path)
        }
        var name = url.lastPathComponent
        var n = 2
        while fm.fileExists(atPath: add.appending(path: name).path) {
            name = url.deletingPathExtension().lastPathComponent + " \(n)." + url.pathExtension
            n += 1
        }
        try fm.moveItem(at: temporary, to: add.appending(path: name))
        return name
    }

    private func countWaiting(in add: URL) {
        let count = Self.waitingNames(in: add).count
        if count != waiting { waiting = count }
    }

    // MARK: Copies that wait for Music

    /// Takes back the copies whose song changed, moved or went away after it was handed over, and hands the song over
    /// again where it is now. Copies that Music took are forgotten.
    private func withdrawStale(in add: URL) {
        guard var handed = state.handed, !handed.isEmpty else { return }
        let names = Self.waitingNames(in: add)
        let taken = handed.keys.filter { !names.contains($0) }
        for name in taken { handed[name] = nil }
        var changed = !taken.isEmpty
        for (name, copy) in handed {
            let now = copy.movedTo ?? copy.song
            let stamp = Self.stamp(of: URL(fileURLWithPath: now))
            if copy.movedTo == nil, let stamp, stamp.size == copy.size, abs(stamp.modified - copy.modified) < 0.001 { continue }
            withdraw(name, in: add)
            handed[name] = nil
            changed = true
            // Handed over again once it stays the same for a few seconds, like a song that arrives.
            if stamp != nil, settling[now] == nil { settling[now] = (-1, .distantPast, Date()) }
        }
        guard changed else { return }
        state.handed = handed
        dirty = true
        saveState()
    }

    /// Copies that a version which didn't follow its copies left in the Automatically Add folder. A copy is followed
    /// from now on while a song of the folders still has its size and date, which the copy was given. Otherwise its
    /// song changed or went away, and the copy is taken back. Files that aren't Muskey's downloads are left alone.
    private func followOldCopies(in add: URL, songs: [String]) async {
        let names = Self.waitingNames(in: add)
        var found: [String: Handed] = [:]
        if !names.isEmpty {
            let index = await Task.detached { () -> [String: String] in
                var index: [String: String] = [:]
                for path in songs {
                    if let stamp = Self.stamp(of: URL(fileURLWithPath: path)) { index[stamp.key] = path }
                }
                return index
            }.value
            for name in names.sorted() where state.handed?[name] == nil {
                let url = add.appending(path: name)
                guard let tags = await MusicPlace.read(url), tags.fromMuskey, let stamp = Self.stamp(of: url) else { continue }
                if let song = index[stamp.key] {
                    found[name] = Handed(song: song, size: stamp.size, modified: stamp.modified)
                } else {
                    withdraw(name, in: add)
                }
            }
        }
        state.handed = (state.handed ?? [:]).merging(found) { recorded, _ in recorded }
        dirty = true
        saveState()
    }

    /// Moves a copy to the Trash, unless Music took it already.
    private func withdraw(_ name: String, in add: URL) {
        do {
            try FileManager.default.trashItem(at: add.appending(path: name), resultingItemURL: nil)
            log.info("took back a copy that waited for Music, its song changed or went away: \(name, privacy: .public)")
        } catch {
            log.info("a copy that waited for Music is gone already: \(name, privacy: .public)")
        }
    }

    /// The songs in the Automatically Add folder, by file name.
    nonisolated static func waitingNames(in add: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: add.path)) ?? []
        return Set(names.filter { !$0.hasPrefix(".") && formats.contains(($0 as NSString).pathExtension.lowercased()) })
    }

    /// A file's size and date, and a key made of both.
    nonisolated static func stamp(of url: URL) -> (size: Int, modified: Double, key: String)? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]), let size = values.fileSize,
              let modified = values.contentModificationDate?.timeIntervalSince1970
        else { return nil }
        return (size, modified, "\(size):\(Int((modified * 1000).rounded()))")
    }

    // MARK: Helpers

    /// A path in the form that two spellings of one file share: the disk ignores case and the form of accents.
    nonisolated static func key(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// A folder whose list of files can be read.
    nonisolated static func readable(_ path: String) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: path)) != nil
    }

    nonisolated static func hidden(_ url: URL) -> Bool {
        url.pathComponents.contains { $0.hasPrefix(".") }
    }

    /// The songs in the folders, skipping hidden files and packages.
    /// A song inside a folder of another app in the Music folder, like a song that waits in the Automatically Add
    /// folder. Handed over, it would be moved out of the folder before Music takes it.
    nonisolated static func inOtherApp(_ url: URL) -> Bool {
        var folder = url.deletingLastPathComponent()
        while folder.path.count > 1 {
            if MusicFolderApps.skips(folder) { return true }
            folder = folder.deletingLastPathComponent()
        }
        return false
    }

    nonisolated static func songs(in roots: [String]) -> [String] {
        var found: [String] = []
        for root in roots {
            guard let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: root, isDirectory: true), includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants])
            else { continue }
            for case let url as URL in walker {
                if MusicFolderApps.skips(url) {
                    walker.skipDescendants()
                } else if formats.contains(url.pathExtension.lowercased()) {
                    found.append(url.path)
                }
            }
        }
        return found
    }

    private func loadState() {
        guard state.roots.isEmpty, let data = try? Data(contentsOf: Self.stateFile),
              let decoded = try? JSONDecoder().decode(State.self, from: data)
        else { return }
        state = decoded
    }

    private func saveState() {
        guard dirty else { return }
        dirty = false
        try? FileManager.default.createDirectory(at: Self.stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: Self.stateFile, options: .atomic)
    }
}
