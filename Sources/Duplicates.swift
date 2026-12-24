import AudioToolbox
import AVFoundation
import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "Duplicates")

// The duplicate finder: songs of the music folders that are the same file, or the same recording in another file, as
// when two albums or playlists that share a song were downloaded. The checks go from the cheapest to the dearest, and a
// song only reaches the next one when it still has a candidate:
//
// 1. Length: only songs whose lengths differ by at most a second are compared. Nothing else of a song is read.
// 2. Same file: songs of the same size are hashed whole with XXH3. No audio is decoded for it.
// 3. Same recording: the two songs are decoded and their fingerprints compared along their whole length
//    (AudioPrint), so another encoding matches and another edit, intro, take or master doesn't.
//
// What each check finds is kept in the cache by path, size and date, so a later scan only reads the songs that are new
// or changed.
//
// Songs that share their audio blocks on disk are clones of one file: the same song stored once in several albums on
// purpose, each clone with tags of its own. They are never duplicates of each other, so a group keeps one of them and
// lists the others as its clones.

/// One copy of a song that the music folders hold more than once.
struct DuplicateCopy: Codable, Hashable, Sendable, Identifiable {
    let path: String
    /// The music folder's name, then the folders inside it, like `Music/Mira Vale/Harbour Lights`.
    let folder: String
    /// AAC, MP3, ALAC, FLAC, WAV, AIFF, Opus, or the extension.
    let format: String
    let lossless: Bool
    /// Kilobits a second of the audio, 0 when the file doesn't say.
    let bitrate: Int
    let size: Int64
    let modified: Double
    /// The song has an album tag and a track number.
    let inAlbum: Bool
    /// Other songs of the music folders that share this copy's audio blocks: the same song stored once in other albums,
    /// which the group leaves out. Moving this copy to the Trash frees next to nothing while they stay.
    var clones: [String]? = nil

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
}

/// Copies of one song, the copy to keep first.
struct DuplicateGroup: Codable, Hashable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable {
        /// Every copy is the same file, byte for byte.
        case sameFile
        /// The copies hold the same recording, encoded differently or tagged differently.
        case sameRecording
    }

    let id: String
    let kind: Kind
    let title: String
    let artist: String?
    /// Lossless before lossy, then a higher bitrate, then the copy that is in an album, then the one added first.
    let copies: [DuplicateCopy]

    /// What the copies take on disk besides the one that is kept. A copy with clones shares its audio with them, so it
    /// counts for nothing.
    var extraSize: Int64 { copies.dropFirst().reduce(0) { $0 + ($1.clones == nil ? $1.size : 0) } }
}

/// A song of the music folders, with what the library knows of it.
struct DuplicateCandidate: Sendable {
    let url: URL
    let added: Date
    /// The music folder's name, then the folders inside it.
    let folder: String
    var title: String?
    var artist: String?
    var inAlbum = false
}

/// What the duplicate finder read from each file, by path, with the fingerprints in files of their own.
final class DuplicateCache: @unchecked Sendable {
    struct Entry: Codable {
        var size: Int64
        var modified: Double
        /// Nil when the file can't be read as audio.
        var duration: Double?
        /// The audio format of the file (`kAudioFormatMPEG4AAC` and the others).
        var format: UInt32?
        /// XXH3 of the whole file, read once a song of the same size needs it.
        var hash: String?
        /// A fingerprint is kept in `prints`.
        var printed: Bool?
        /// The audio couldn't be decoded, so the song has no fingerprint.
        var undecodable: Bool?
    }

    let folder: URL
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var loaded = false
    private var dirty = false

    init(folder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey/Duplicates")) {
        self.folder = folder
    }

    private var file: URL { folder.appending(path: "files.json") }
    private var prints: URL { folder.appending(path: "prints") }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: file), let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) { entries = decoded }
    }

    /// The size and date of a file, or nil when it isn't there. Read from the disk each time, unlike the resource values
    /// of a URL, which the URL keeps after the first read.
    static func stat(_ url: URL) -> (size: Int64, modified: Double)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular, let size = (attributes[.size] as? NSNumber)?.int64Value
        else { return nil }
        return (size, (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
    }

    /// What is known of a file, with its length read when it is new or changed. Nil when the file isn't there.
    func entry(for url: URL) -> Entry? {
        guard let (size, modified) = Self.stat(url) else { return nil }
        lock.lock()
        load()
        if let known = entries[url.path], known.size == size, known.modified == modified {
            lock.unlock()
            return known
        }
        lock.unlock()
        var entry = Entry(size: size, modified: modified)
        if let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0, file.length > 0 {
            entry.duration = Double(file.length) / file.fileFormat.sampleRate
            entry.format = file.fileFormat.streamDescription.pointee.mFormatID
        }
        update(url) { $0 = entry }
        return entry
    }

    private func update(_ url: URL, _ change: (inout Entry) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        load()
        guard var entry = entries[url.path] ?? Self.stat(url).map({ Entry(size: $0.size, modified: $0.modified) }) else { return }
        change(&entry)
        entries[url.path] = entry
        dirty = true
    }

    /// XXH3 of the whole file, kept while its size and date stay the same. `made` is set when the file was read for it.
    func hash(_ url: URL, made: inout Bool) -> String? {
        guard let entry = entry(for: url) else { return nil }
        if let hash = entry.hash { return hash }
        guard let hash = Self.wholeHash(url) else { return nil }
        made = true
        update(url) { $0.hash = hash }
        return hash
    }

    func hash(_ url: URL) -> String? {
        var made = false
        return hash(url, made: &made)
    }

    /// XXH3 of a file, read a megabyte at a time.
    static func wholeHash(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let state = XXH3_createState() else { return nil }
        defer { XXH3_freeState(state) }
        XXH3_64bits_reset(state)
        do {
            while try autoreleasepool(invoking: {
                guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
                chunk.withUnsafeBytes { _ = XXH3_64bits_update(state, $0.baseAddress, $0.count) }
                return true
            }) {}
        } catch {
            return nil
        }
        return String(format: "%016llx", XXH3_64bits_digest(state))
    }

    /// The fingerprint file of a version of a file, named by its path, size and date.
    private func printFile(_ url: URL, _ entry: Entry) -> URL {
        let key = "\(url.path)\u{1F}\(entry.size)\u{1F}\(entry.modified)"
        let hash = key.utf8CString.withUnsafeBufferPointer { XXH3_64bits($0.baseAddress, $0.count - 1) }
        return prints.appending(path: String(format: "%016llx.print", hash))
    }

    /// The fingerprint of a song, decoded and kept the first time. Nil when the file can't be decoded. `made` is set when
    /// the song was decoded for it.
    func fingerprint(_ url: URL, made: inout Bool) -> AudioPrint? {
        guard let entry = entry(for: url), entry.duration != nil, entry.undecodable != true else { return nil }
        let file = printFile(url, entry)
        if entry.printed == true, let data = try? Data(contentsOf: file), let print = AudioPrint(data: data) { return print }
        let print: AudioPrint
        do {
            print = try autoreleasepool { try AudioPrint.read(url) }
        } catch {
            log.error("duplicates: \(url.lastPathComponent, privacy: .public) can't be decoded: \(error.localizedDescription, privacy: .public)")
            update(url) { $0.undecodable = true }
            return nil
        }
        made = true
        try? FileManager.default.createDirectory(at: prints, withIntermediateDirectories: true)
        if let data = print.data, (try? data.write(to: file, options: .atomic)) != nil {
            update(url) { $0.printed = true }
        }
        return print
    }

    func fingerprint(_ url: URL) -> AudioPrint? {
        var made = false
        return fingerprint(url, made: &made)
    }

    /// Writes what changed. With `keeping`, the files that aren't in it any more are forgotten, and so are their
    /// fingerprints.
    func save(keeping paths: Set<String>? = nil) {
        lock.lock()
        load()
        if let paths {
            let before = entries.count
            entries = entries.filter { paths.contains($0.key) }
            if entries.count != before { dirty = true }
        }
        guard dirty else { return lock.unlock() }
        dirty = false
        let snapshot = entries
        lock.unlock()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: file, options: .atomic) }
        guard paths != nil else { return }
        // Fingerprints of files that changed or went away.
        let kept = Set(snapshot.compactMap { path, entry in entry.printed == true ? printFile(URL(fileURLWithPath: path), entry).lastPathComponent : nil })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: prints.path)) ?? [] where !kept.contains(name) {
            try? FileManager.default.removeItem(at: prints.appending(path: name))
        }
    }
}

enum DuplicateFinder {
    /// Songs are compared only when their lengths differ by at most this many seconds.
    static let lengthTolerance = 1.0

    static let cache = DuplicateCache()

    /// What a scan did, for the log and the self-test.
    struct Counts: Sendable {
        var songs = 0
        var unreadable = 0
        var pairs = 0
        var hashed = 0
        var printed = 0
        var compared = 0
    }

    // MARK: Scanning

    /// The groups of duplicates among `songs`. Reads and decodes files on the thread that calls it, so it runs in a
    /// background task. `stopped` ends it early with what it found.
    static func scan(_ songs: [DuplicateCandidate], cache: DuplicateCache = cache, progress: (Double) -> Void = { _ in },
                     stopped: () -> Bool = { false }) -> (groups: [DuplicateGroup], counts: Counts) {
        let started = Date()
        // A file that two music folders list, as a folder inside another or a link to one, is one song.
        var seen = Set<String>()
        let songs = songs.filter { seen.insert(realPath($0.url.path)).inserted }
        var tally = Counts(songs: songs.count)

        // 1. Lengths, which a scan before keeps.
        var known: [(song: DuplicateCandidate, entry: DuplicateCache.Entry, duration: Double)] = []
        for (k, song) in songs.enumerated() {
            if k % 200 == 0 {
                if stopped() { return ([], tally) }
                progress(0.1 * Double(k) / Double(max(songs.count, 1)))
            }
            guard let entry = cache.entry(for: song.url), let duration = entry.duration else {
                tally.unreadable += 1
                continue
            }
            known.append((song, entry, duration))
        }
        known.sort { $0.duration < $1.duration }
        log.info("duplicates: \(known.count) of \(songs.count) songs have a length, read in \(String(format: "%.1f", Date().timeIntervalSince(started)), privacy: .public) s")

        var parent = Array(known.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        func join(_ a: Int, _ b: Int) { parent[root(a)] = root(b) }

        // 2. Same file: the same size and nearly the same length, then the same hash.
        for i in known.indices {
            var j = i + 1
            while j < known.count, known[j].duration - known[i].duration <= lengthTolerance {
                if known[i].entry.size == known[j].entry.size, root(i) != root(j) {
                    var madeA = false, madeB = false
                    let a = cache.hash(known[i].song.url, made: &madeA), b = cache.hash(known[j].song.url, made: &madeB)
                    tally.hashed += (madeA ? 1 : 0) + (madeB ? 1 : 0)
                    if let a, a == b { join(i, j) }
                }
                j += 1
            }
        }

        // 3. Same recording: each song against the ones after it that are at most a second longer. The fingerprints of
        // the songs in that window are held, and dropped once the window moves past them.
        var held: [Int: AudioPrint] = [:]
        var lastPercent = 0
        func fingerprint(_ i: Int) -> AudioPrint? {
            if let print = held[i] { return print }
            var made = false
            let print = cache.fingerprint(known[i].song.url, made: &made)
            if made { tally.printed += 1 }
            if let print { held[i] = print }
            return print
        }
        for i in known.indices {
            if stopped() { break }
            let percent = (100 * i) / max(known.count, 1)
            if percent > lastPercent {
                lastPercent = percent
                progress(0.1 + 0.9 * Double(i) / Double(known.count))
                if percent % 10 == 0 {
                    log.info("duplicates: \(percent)% of \(known.count) songs, \(tally.printed) fingerprinted, \(tally.compared) pairs compared")
                }
            }
            for k in held.keys where k < i { held[k] = nil }
            var j = i + 1
            while j < known.count, known[j].duration - known[i].duration <= lengthTolerance {
                defer { j += 1 }
                tally.pairs += 1
                guard root(i) != root(j), let a = fingerprint(i), let b = fingerprint(j) else { continue }
                tally.compared += 1
                if a.compare(with: b).sameRecording { join(i, j) }
            }
            // A song without a candidate is never decoded: the loop above only reaches it with one.
        }
        cache.save(keeping: Set(songs.map(\.url.path)))
        progress(1)

        var members: [Int: [Int]] = [:]
        for i in known.indices { members[root(i), default: []].append(i) }
        // The entries again, which have the hashes that this scan read. Clones of one song are left in a group as one
        // copy, so a group of clones alone isn't a group.
        let groups = members.values.filter { $0.count > 1 }.map { indices in
            group(indices.map { known[$0].song }, entries: indices.map { cache.entry(for: known[$0].song.url) ?? known[$0].entry })
        }.filter { $0.copies.count > 1 }.sorted { a, b in
            let artists = (a.artist ?? "").localizedStandardCompare(b.artist ?? "")
            if artists != .orderedSame { return artists == .orderedAscending }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
        log.info("""
        duplicates: \(songs.count) songs scanned in \(String(format: "%.1f", Date().timeIntervalSince(started)), privacy: .public) s: \
        \(groups.count) groups, \(tally.pairs) pairs of similar length, \(tally.hashed) files hashed, \(tally.printed) fingerprinted, \
        \(tally.compared) compared, \(tally.unreadable) unreadable
        """)
        return (groups, tally)
    }

    /// The groups again, with the titles and albums of `songs`, which were read after the scan began.
    static func regroup(_ groups: [DuplicateGroup], songs: [DuplicateCandidate], cache: DuplicateCache = cache) -> [DuplicateGroup] {
        let byPath = Dictionary(songs.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
        return groups.map { group in
            let pairs = group.copies.compactMap { copy -> (DuplicateCandidate, DuplicateCache.Entry)? in
                guard let song = byPath[copy.path], let entry = cache.entry(for: copy.url) else { return nil }
                return (song, entry)
            }
            guard pairs.count == group.copies.count else { return group }
            // The clones that the scan left out stay with their copies.
            let clones = Dictionary(group.copies.compactMap { copy in copy.clones.map { (copy.path, $0) } }, uniquingKeysWith: { a, _ in a })
            return Self.group(pairs.map(\.0), entries: pairs.map(\.1), clones: clones)
        }
    }

    /// A group of copies, the copy to keep first. Copies that share their audio blocks are clones of one song, of which
    /// only the one worth keeping stays in the group, with the others as its `clones`, so the group can end up with a
    /// single copy. `clones` gives the ones that an earlier scan left out, by the path of their copy.
    static func group(_ songs: [DuplicateCandidate], entries: [DuplicateCache.Entry], clones known: [String: [String]] = [:]) -> DuplicateGroup {
        let added = Dictionary(songs.map { ($0.url.path, $0.added) }, uniquingKeysWith: { a, _ in a })
        var all = zip(songs, entries).map { song, entry in copy(song, entry) }
        for k in all.indices { all[k].clones = known[all[k].path] }
        var parent = Array(all.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { i = parent[i] }
            return i
        }
        for i in all.indices {
            for j in all.indices where j > i && root(i) != root(j) && storedOnce(all[i].url, all[j].url) { parent[root(j)] = root(i) }
        }
        var copies: [DuplicateCopy] = []
        var hashes = Set<String>()
        for members in Dictionary(grouping: all.indices, by: root).values {
            guard let best = members.min(by: { better(all[$0], all[$1], addedA: added[all[$0].path], addedB: added[all[$1].path]) }) else { continue }
            var copy = all[best]
            let others = members.filter { $0 != best }.flatMap { [all[$0].path] + (all[$0].clones ?? []) }
            if !others.isEmpty { copy.clones = (copy.clones ?? []) + others }
            copies.append(copy)
            hashes.insert(entries[best].hash ?? UUID().uuidString)
        }
        let ordered = copies.sorted { a, b in better(a, b, addedA: added[a.path], addedB: added[b.path]) }
        let best = songs.first { $0.url.path == ordered[0].path } ?? songs[0]
        let title = best.title ?? songs.lazy.compactMap(\.title).first ?? best.url.deletingPathExtension().lastPathComponent
        let id = String(format: "%016llx", ordered.map(\.path).sorted().joined(separator: "\n").utf8CString.withUnsafeBufferPointer {
            XXH3_64bits($0.baseAddress, $0.count - 1)
        })
        return DuplicateGroup(id: id, kind: hashes.count == 1 ? .sameFile : .sameRecording, title: title,
                              artist: best.artist ?? songs.lazy.compactMap(\.artist).first, copies: ordered)
    }

    /// The copy that is worth keeping: lossless, then a bitrate higher by more than a tenth, then the one with clones,
    /// whose audio stays on disk anyway, then the one in an album, then the one that was in the library first.
    static func better(_ a: DuplicateCopy, _ b: DuplicateCopy, addedA: Date? = nil, addedB: Date? = nil) -> Bool {
        if a.lossless != b.lossless { return a.lossless }
        if !a.lossless, a.bitrate > 0, b.bitrate > 0, Double(max(a.bitrate, b.bitrate)) > 1.1 * Double(min(a.bitrate, b.bitrate)) {
            return a.bitrate > b.bitrate
        }
        if (a.clones != nil) != (b.clones != nil) { return a.clones != nil }
        if a.inAlbum != b.inAlbum { return a.inAlbum }
        if let addedA, let addedB, addedA != addedB { return addedA < addedB }
        return a.path.localizedStandardCompare(b.path) == .orderedAscending
    }

    private static func copy(_ song: DuplicateCandidate, _ entry: DuplicateCache.Entry) -> DuplicateCopy {
        let format = entry.format ?? 0
        let lossless = [kAudioFormatAppleLossless, kAudioFormatFLAC, kAudioFormatLinearPCM].contains(format)
        var bitrate = 0
        var file: AudioFileID?
        if AudioFileOpenURL(song.url as CFURL, .readPermission, 0, &file) == noErr, let file {
            var bits: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioFileGetProperty(file, kAudioFilePropertyBitRate, &size, &bits) == noErr { bitrate = Int((Double(bits) / 1000).rounded()) }
            AudioFileClose(file)
        }
        // A file that doesn't say, by its size over its length, which counts its tags and cover too.
        if bitrate == 0, let duration = entry.duration, duration > 0 { bitrate = Int((Double(entry.size) * 8 / duration / 1000).rounded()) }
        return DuplicateCopy(path: song.url.path, folder: song.folder, format: formatName(format, ext: song.url.pathExtension), lossless: lossless,
                             bitrate: bitrate, size: entry.size, modified: entry.modified, inAlbum: song.inAlbum)
    }

    /// Two songs that share their audio blocks on disk: clones of one file, as the same song stored once in several
    /// albums is. The block is read in the middle of the audio, which a tag write leaves alone.
    static func storedOnce(_ a: URL, _ b: URL) -> Bool {
        guard let offset = FileClone.audioOffset(a) else { return false }
        return FileClone.sharesBlock(a, b, at: offset)
    }

    static func formatName(_ format: AudioFormatID, ext: String) -> String {
        switch format {
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD: "AAC"
        case kAudioFormatMPEGLayer3: "MP3"
        case kAudioFormatAppleLossless: "ALAC"
        case kAudioFormatFLAC: "FLAC"
        case kAudioFormatOpus: "Opus"
        case kAudioFormatLinearPCM:
            switch ext.lowercased() {
            case "aif", "aiff": "AIFF"
            case "caf": "CAF"
            default: "WAV"
            }
        default: ext.uppercased()
        }
    }

    // MARK: At add time

    /// The song of the music folders, or of `also`, that `file` duplicates: the same file, or the same recording. The
    /// music folders are read as the iPhone and the vinyl cabinet list them. Decodes only the songs whose length is
    /// within a second of the file's.
    /// The copies in the folder `first` are tried before the others.
    static func libraryCopy(of file: URL, also extra: [URL] = [], first: URL? = nil) async -> URL? {
        let index = await WebRemote.shared.folderIndex()
        let urls = index.songs.map(\.url) + extra
        return await Task.detached(priority: .userInitiated) {
            guard let first else { return findCopy(of: file, among: urls) }
            return findCopy(of: file, among: AlbumNames.songFiles(in: first)) ?? findCopy(of: file, among: urls)
        }.value
    }

    /// The song of `urls` that `file` duplicates, or nil. Runs on the calling thread.
    static func findCopy(of file: URL, among urls: [URL], cache: DuplicateCache = cache) -> URL? {
        let started = Date()
        guard let (size, _) = DuplicateCache.stat(file), let audio = try? AVAudioFile(forReading: file), audio.fileFormat.sampleRate > 0 else {
            log.error("duplicates: \(file.lastPathComponent, privacy: .public) can't be read as audio, so it isn't checked against the library")
            return nil
        }
        let duration = Double(audio.length) / audio.fileFormat.sampleRate
        let own = realPath(file.path)
        let candidates = urls.compactMap { url -> (url: URL, entry: DuplicateCache.Entry, gap: Double)? in
            guard let entry = cache.entry(for: url), let length = entry.duration, abs(length - duration) <= lengthTolerance,
                  url.path != file.path, realPath(url.path) != own, !storedOnce(file, url)
            else { return nil }
            return (url, entry, abs(length - duration))
        }.sorted { $0.gap < $1.gap }
        defer { cache.save() }
        guard !candidates.isEmpty else { return nil }

        if candidates.contains(where: { $0.entry.size == size }), let hash = DuplicateCache.wholeHash(file) {
            for candidate in candidates where candidate.entry.size == size && cache.hash(candidate.url) == hash {
                log.info("duplicates: \(file.lastPathComponent, privacy: .public) is the same file as \(candidate.url.lastPathComponent, privacy: .public)")
                return candidate.url
            }
        }
        guard let print = try? AudioPrint.read(file) else {
            log.error("duplicates: \(file.lastPathComponent, privacy: .public) can't be decoded, so it isn't checked against the library")
            return nil
        }
        for candidate in candidates {
            guard let other = cache.fingerprint(candidate.url) else { continue }
            let comparison = print.compare(with: other)
            if comparison.sameRecording {
                log.info("duplicates: \(file.lastPathComponent, privacy: .public) is the same recording as \(candidate.url.lastPathComponent, privacy: .public) (\(comparison.description, privacy: .public))")
                return candidate.url
            }
        }
        log.info("duplicates: \(file.lastPathComponent, privacy: .public) matches none of \(candidates.count) songs of similar length, checked in \(String(format: "%.1f", Date().timeIntervalSince(started)), privacy: .public) s")
        return nil
    }

    // MARK: Moving copies to the Trash

    struct TrashResult: Sendable {
        var moved: [String] = []
        /// Copies left where they are, with the reason.
        var left: [(path: String, reason: String)] = []
    }

    /// Moves every copy of `group` but `keep` with `move`, which is the Trash. Each copy is checked first: it and the
    /// kept copy still have the size and date that the scan saw, and the copy matches the kept copy itself, not only
    /// through a third copy of the group.
    static func trash(_ group: DuplicateGroup, keep: String, cache: DuplicateCache = cache,
                      move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> TrashResult {
        var result = TrashResult()
        let others = group.copies.filter { $0.path != keep }
        func unchanged(_ copy: DuplicateCopy) -> Bool {
            guard let now = DuplicateCache.stat(copy.url) else { return false }
            return now.size == copy.size && now.modified == copy.modified
        }
        guard let kept = group.copies.first(where: { $0.path == keep }), unchanged(kept) else {
            result.left = others.map { ($0.path, "The copy to keep changed or moved since the scan") }
            return result
        }
        let keptPrint = group.kind == .sameFile ? nil : cache.fingerprint(kept.url)
        let keptFile = realPath(kept.path)
        for copy in others {
            guard realPath(copy.path) != keptFile else {
                result.left.append((copy.path, "The same file as the copy to keep"))
                continue
            }
            // A clone of the kept copy that was made after the scan: the same song in another album on purpose.
            guard !storedOnce(copy.url, kept.url) else {
                result.left.append((copy.path, "Shares its audio with the copy to keep"))
                continue
            }
            guard unchanged(copy) else {
                result.left.append((copy.path, "Changed or moved since the scan"))
                continue
            }
            var same = copy.size == kept.size && cache.hash(copy.url) != nil && cache.hash(copy.url) == cache.hash(kept.url)
            if !same, let keptPrint, let print = cache.fingerprint(copy.url) { same = keptPrint.compare(with: print).sameRecording }
            guard same else {
                result.left.append((copy.path, "Doesn't match the copy to keep"))
                continue
            }
            do {
                try move(copy.url)
                result.moved.append(copy.path)
                log.info("duplicates: moved \(copy.name, privacy: .public) to the Trash, keeping \(kept.name, privacy: .public)")
            } catch {
                result.left.append((copy.path, error.localizedDescription))
                log.error("duplicates: \(copy.name, privacy: .public) couldn't be moved to the Trash: \(error.localizedDescription, privacy: .public)")
            }
        }
        cache.save()
        return result
    }
}
