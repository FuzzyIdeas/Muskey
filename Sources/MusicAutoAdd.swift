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
        if let add { countWaiting(in: add) }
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
            try Self.copy(song, into: add)
            log.info("handed to Music: \(song.path, privacy: .public)")
        } catch {
            log.error("couldn't hand a song to Music: \(error.localizedDescription, privacy: .public)")
        }
        countWaiting(in: add)
    }

    /// Copies a song into the Automatically Add folder in one step, so Music never takes a file that is half written:
    /// the copy is made with the song's date in a temporary folder on the same disk, then moved in. The temporary
    /// folder is outside the Music folder, which a sync app may be watching.
    nonisolated static func copy(_ url: URL, into add: URL) throws {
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
    }

    private func countWaiting(in add: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(at: add, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        let count = files.filter { Self.formats.contains($0.pathExtension.lowercased()) }.count
        if count != waiting { waiting = count }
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

/// The tags that the Music app files a song by, and the place it gives the song inside its media folder. The rules
/// were checked against Music in macOS 27 by adding songs through the Automatically Add folder: the album artist (or
/// the artist) and the album name the folders, the disc and track number start the file's name, and `/\:*?"<>|`
/// become `_`. A name that Music might treat in a way that wasn't checked gives no place, so the song is left alone.
struct MusicPlace: Equatable {
    var title: String?
    var artist: String?
    var albumArtist: String?
    var album: String?
    var track = 0
    var disc = 0
    var discs = 0
    var compilation = false
    /// The app that wrote the file, which Muskey sets on its downloads.
    var encoder: String?

    var fromMuskey: Bool { encoder?.hasPrefix(AlbumNames.encoder) == true }

    /// Characters that Music writes as `_` in file and folder names. Besides the ones that macOS or old file systems
    /// refuse, Music replaces curly quotes, and keeps dashes, ellipses, emoji, symbols and no-break spaces.
    private static let replaced = Set("/\\:*?\"<>|\u{2018}\u{2019}\u{201C}\u{201D}\u{201E}")

    static func read(_ url: URL) async -> MusicPlace? {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return nil }
        var tags = MusicPlace()
        for item in items {
            guard let identifier = item.identifier else { continue }
            switch identifier {
            case .iTunesMetadataSongName, .id3MetadataTitleDescription:
                tags.title = try? await item.load(.stringValue)
            case .iTunesMetadataArtist, .id3MetadataLeadPerformer:
                tags.artist = try? await item.load(.stringValue)
            case .iTunesMetadataAlbumArtist, .id3MetadataBand:
                tags.albumArtist = try? await item.load(.stringValue)
            case .iTunesMetadataAlbum, .id3MetadataAlbumTitle:
                tags.album = try? await item.load(.stringValue)
            case .iTunesMetadataTrackNumber, .id3MetadataTrackNumber:
                (tags.track, _) = await pair(item)
            case .iTunesMetadataDiscNumber, .id3MetadataPartOfASet:
                (tags.disc, tags.discs) = await pair(item)
            case .iTunesMetadataEncodingTool, .id3MetadataEncodedWith:
                tags.encoder = try? await item.load(.stringValue)
            default:
                if identifier.rawValue == "itsk/cpil" || identifier.rawValue == "id3/TCMP" {
                    let number = try? await item.load(.numberValue)
                    let text = try? await item.load(.stringValue)
                    let data = try? await item.load(.dataValue)
                    tags.compilation = number?.intValue == 1 || text == "1" || data?.last == 1
                }
            }
        }
        if tags.title == nil {
            let common = (try? await asset.load(.commonMetadata)) ?? []
            if let item = AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierTitle).first {
                tags.title = try? await item.load(.stringValue)
            }
        }
        return tags
    }

    /// A number and a count: iTunes keeps them as big-endian 16-bit values after two bytes of padding, ID3 as `3/12`.
    private static func pair(_ item: AVMetadataItem) async -> (Int, Int) {
        if let data = try? await item.load(.dataValue), data.count >= 6, item.identifier?.rawValue.hasPrefix("itsk") == true {
            let bytes = [UInt8](data)
            return (Int(bytes[2]) << 8 | Int(bytes[3]), Int(bytes[4]) << 8 | Int(bytes[5]))
        }
        if let text = try? await item.load(.stringValue) {
            let parts = text.split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
            return (parts.first ?? 0, parts.count > 1 ? parts[1] : 0)
        }
        if let number = try? await item.load(.numberValue) { return (number.intValue, 0) }
        return (0, 0)
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    private static func clean(_ text: String) -> String {
        String(text.map { replaced.contains($0) ? "_" : $0 })
    }

    /// A folder's name as Music writes it: a dot at either end becomes `_`. Spaces at the ends weren't checked.
    private static func folder(_ text: String) -> String? {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines) == text, text.utf8.count <= 150, !text.contains(where: \.isNewline) else { return nil }
        var name = clean(text)
        if name.hasPrefix(".") { name = "_" + name.dropFirst() }
        if name.hasSuffix(".") { name = name.dropLast() + "_" }
        return name
    }

    /// `Album Artist/Album/01 Title.m4a`, `Compilations/Album/1-01 Title.m4a`, or nil when the place isn't certain.
    func place(ext: String) -> String? {
        guard let title = Self.nonEmpty(title), title.trimmingCharacters(in: .whitespacesAndNewlines) == title,
              title.utf8.count <= 150, !title.contains(where: \.isNewline), (0 ... 99).contains(track)
        else { return nil }
        let owner = compilation ? "Compilations" : Self.nonEmpty(albumArtist) ?? Self.nonEmpty(artist) ?? "Unknown Artist"
        guard let artistFolder = Self.folder(owner), let albumFolder = Self.folder(Self.nonEmpty(album) ?? "Unknown Album") else { return nil }
        var number = ""
        if track > 0 {
            if disc > 1 || discs > 1 {
                guard disc > 0 else { return nil }
                number = "\(disc)-" + String(format: "%02d ", track)
            } else {
                number = String(format: "%02d ", track)
            }
        } else if title.hasPrefix(".") {
            return nil
        }
        return artistFolder + "/" + albumFolder + "/" + number + Self.clean(title) + "." + ext
    }
}
