import CryptoKit
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "tags")

/// What the iPhone keeps by a song's id, path, content hash, album or name, carried to the song after an edit of its
/// tags. An edit always changes the file's content hash, and an edit that moves the file changes its id too.
///
/// Carried for each song:
/// - Recents and the Queue (song ids), and the song that plays, which plays on under its new id
/// - the play counts of the vinyl cabinet, the albums of the top shelf and the track numbers read from an album's page
///   (album ids), when every song of the album moved to the new album
/// - Hidden songs (id and hash) and hidden albums
/// - the key shifts of each song (`SongMemoryStore`) and the melody ranges of Voice range detection (memory key)
/// - the keys and tempos that Analyze found (id and size)
/// - lyrics, which are kept by title, artist, album and length
/// - the stems that the iPhone separated, renamed to the new memory key, and the stems copied from a Mac
/// - the copies of Mac songs (`MacCache`, by song id)
/// - the covers of the songs, which are read again
///
/// Notes and waveforms are kept in memory only, by song id, and are made again for the new id.
@MainActor
enum TagRekey {
    struct Pair: Equatable {
        let old: Song
        let new: Song
    }

    /// The stores of the app, which tests replace with their own.
    struct Stores {
        var library: Library
        var settings: AppSettings?
        var memory: SongMemoryStore?
        var voice: MyVoice?
        var analysis: SongAnalysisStore?
        var lyrics: LyricsCache?
        var stems: URL?
        var macCache: MacCache?
        var player: Player?
        var artwork: ArtworkStore?
        var accurate: AccurateStems?

        static func of(_ model: AppModel) -> Stores {
            Stores(library: model.library, settings: model.settings, memory: model.player.memory, voice: model.voice, analysis: .shared,
                   lyrics: (model.lyricsService as? LiveLyricsService)?.cache, stems: StemsCacheFile.folder, macCache: (model.mac as? MacLink)?.cache,
                   player: model.player, artwork: model.artwork, accurate: model.accurate)
        }
    }

    /// The last carry of local edits, which a save waits for before it reads the songs again.
    static var pending: Task<Void, Never>?

    /// Follows the edits of the iPhone's own files: the songs before the edit are read from the library, which reads
    /// the edited files again, and what was kept by the old songs is carried to the new ones.
    static func install(_ model: AppModel) {
        NotificationCenter.default.addObserver(forName: TagEditPhone.changed, object: nil, queue: nil) { [weak model] note in
            guard let done = note.object as? [TagEdit.Done] else { return }
            MainActor.assumeIsolated {
                guard let model else { return }
                let previous = pending
                pending = Task { @MainActor in
                    await previous?.value
                    await followLocal(done, model: model)
                }
            }
        }
    }

    static func followLocal(_ done: [TagEdit.Done], model: AppModel) async {
        let library = model.library
        let olds: [(Song, URL)] = done.compactMap { change in
            guard let path = relative(change.from) else { return nil }
            return library.song(id: "local:" + path).map { ($0, change.to) }
        }
        await library.scanLocal()
        let pairs = olds.compactMap { old, to -> Pair? in
            guard let path = relative(to), let new = library.song(id: "local:" + path) else { return nil }
            return Pair(old: old, new: new)
        }
        carry(pairs, stores: .of(model))
        model.coverEdits += 1
    }

    /// A file's path inside the Muskey folder, with links followed on both sides (`/var` is `/private/var`).
    static func relative(_ url: URL, root: URL? = nil) -> String? {
        let base = (root ?? Library.folder).resolvingSymlinksInPath().standardizedFileURL.path
        let full = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent(url.lastPathComponent).path
        guard full.hasPrefix(base + "/") else { return nil }
        return String(full.dropFirst(base.count + 1))
    }

    // MARK: Carrying

    static func carry(_ pairs: [Pair], stores: Stores) {
        let pairs = pairs.filter { $0.old != $0.new }
        guard !pairs.isEmpty else { return }
        let library = stores.library
        let ids = Dictionary(pairs.map { ($0.old.id, $0.new.id) }, uniquingKeysWith: { a, _ in a })
        let recents = mapped(library.recentIDs, ids)
        if recents != library.recentIDs { library.recentIDs = recents }
        let queue = mapped(library.queueIDs, ids)
        if queue != library.queueIDs { library.queueIDs = queue }

        let albums = movedAlbums(pairs, remaining: library.allSongs)
        if !albums.isEmpty {
            let plays = movedCounts(library.albumPlays, albums)
            if plays != library.albumPlays { library.albumPlays = plays }
            var times = library.albumPlayTimes
            for (old, new) in albums {
                if let time = times.removeValue(forKey: old), times[new] == nil { times[new] = time }
            }
            if times != library.albumPlayTimes { library.albumPlayTimes = times }
            // The album's place on the top shelf or among the hidden albums goes with it, and the Mac gets both ids.
            var marks = library.shelfMarks
            for (old, new) in albums { marks.carry(from: old, to: new) }
            if marks != library.shelfMarks {
                library.shelfMarks = marks
                library.shelfMarked?()
            }
            var hints = library.trackHints
            for (old, new) in albums { if let hint = hints.removeValue(forKey: old), hints[new] == nil { hints[new] = hint } }
            if hints != library.trackHints { library.trackHints = hints }
        }

        if let settings = stores.settings, !settings.hidden.isEmpty {
            let hidden = rekeyHidden(settings.hidden, pairs, albums: albums)
            if hidden != settings.hidden {
                settings.hidden = hidden
                library.hidden = HiddenSet(hidden)
            }
        }

        for pair in pairs {
            let old = pair.old, new = pair.new
            if old.memoryKey != new.memoryKey {
                stores.memory?.rekey(from: old.memoryKey, to: new.memoryKey)
                LyricsShift.rekey(from: old.memoryKey, to: new.memoryKey)
                stores.voice?.rekey(from: old.memoryKey, to: new.memoryKey)
                if let folder = stores.stems {
                    renameStems(from: old.memoryKey, to: new.memoryKey, in: folder)
                    renameAccurateStems(from: old.memoryKey, to: new.memoryKey, in: folder)
                }
                rekeyMacStems(from: old.memoryKey, to: new.memoryKey)
            }
            stores.accurate?.retagged(from: old, to: new)
            stores.analysis?.rekey(from: old, to: new)
            let oldLyrics = LyricsCache.key(LiveLyricsService.query(old)), newLyrics = LyricsCache.key(LiveLyricsService.query(new))
            stores.lyrics?.move(oldLyrics, to: newLyrics)
            if !old.isLocal { stores.macCache?.rekey(from: old.id, to: new.id, hash: new.contentHash) }
            stores.player?.retagged(from: old, to: new)
            (stores.player?.engine as? LiveEngine)?.retagged(from: old.id, to: new.id)
            for id in old.coverIDs.union(new.coverIDs) { stores.artwork?.forget(id) }
        }
        log.info("tags: carried what the iPhone keeps for \(pairs.count) songs")
    }

    /// Ids with the edited songs' new ids in their place, in the same order.
    static func mapped(_ list: [String], _ ids: [String: String]) -> [String] {
        list.map { ids[$0] ?? $0 }
    }

    /// The albums that the edit renamed as a whole: every song of the old album moved to one new album, and no
    /// other song is left in the old one. By old and new album id.
    static func movedAlbums(_ pairs: [Pair], remaining: [Song]) -> [String: String] {
        var targets: [String: Set<String>] = [:]
        for pair in pairs where pair.old.albumID != pair.new.albumID { targets[pair.old.albumID, default: []].insert(pair.new.albumID) }
        let edited = Set(pairs.map(\.new.id))
        var moved: [String: String] = [:]
        for (old, news) in targets where news.count == 1 {
            let left = remaining.contains { $0.albumID == old && !edited.contains($0.id) }
            if !left, let new = news.first { moved[old] = new }
        }
        return moved
    }

    /// Counts kept by album id, with the renamed albums' counts added to their new ids.
    static func movedCounts(_ counts: [String: Int], _ albums: [String: String]) -> [String: Int] {
        var result = counts
        for (old, new) in albums {
            guard let count = result.removeValue(forKey: old) else { continue }
            result[new, default: 0] += count
        }
        return result
    }

    static func rekeyHidden(_ items: [HiddenItem], _ pairs: [Pair], albums: [String: String]) -> [HiddenItem] {
        items.map { item in
            var item = item
            switch item.kind {
            case .song:
                if let pair = pairs.first(where: { $0.old.id == item.key || (item.hash != nil && $0.old.contentHash == item.hash) }) {
                    item.key = pair.new.id
                    item.hash = pair.new.contentHash
                    item.name = pair.new.title
                    item.detail = pair.new.artist
                }
            case .album:
                if let new = albums[item.key] { item.key = new }
            case .artist, .folder:
                break
            }
            return item
        }
    }

    // MARK: Stems

    /// Renames the stems that the iPhone separated for a song to the song's new key. A stems file is named by a hash
    /// of the key and the song's length in frames, which its header holds, so each header is read to find it.
    @discardableResult
    static func renameStems(from old: String, to new: String, in folder: URL) -> Bool {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return false }
        var renamed = false
        for name in names where name.hasSuffix(".stems") {
            let url = folder.appendingPathComponent(name)
            guard let frames = stemsFrames(url) else { continue }
            guard StemsCacheFile.url(key: old, frames: frames).lastPathComponent == name else { continue }
            let target = folder.appendingPathComponent(StemsCacheFile.url(key: new, frames: frames).lastPathComponent)
            guard !fm.fileExists(atPath: target.path) else { continue }
            if (try? fm.moveItem(at: url, to: target)) != nil { renamed = true }
        }
        return renamed
    }

    /// The stems of the Mac's accurate separation are named by a hash of the song's key alone.
    @discardableResult
    static func renameAccurateStems(from old: String, to new: String, in folder: URL) -> Bool {
        let fm = FileManager.default
        let url = StemsCacheFile.accurateURL(key: old, in: folder), target = StemsCacheFile.accurateURL(key: new, in: folder)
        guard fm.fileExists(atPath: url.path), !fm.fileExists(atPath: target.path) else { return false }
        return (try? fm.moveItem(at: url, to: target)) != nil
    }

    /// The length in frames that a stems file's header gives.
    static func stemsFrames(_ url: URL) -> Int? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 24), header.count == 24, header.prefix(8).elementsEqual(Array("MSKSTEMS".utf8)) else { return nil }
        let frames = header[16 ..< 24].withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        return frames > 0 && frames < UInt64(Int32.max) ? Int(frames) : nil
    }

    /// The stems copied from a Mac are found by the song's memory key.
    static func rekeyMacStems(from old: String, to new: String, defaults: UserDefaults = .standard) {
        var kept = defaults.dictionary(forKey: "macStemsFiles") as? [String: String] ?? [:]
        guard let name = kept.removeValue(forKey: old) else { return }
        if kept[new] == nil { kept[new] = name }
        defaults.set(kept, forKey: "macStemsFiles")
    }
}
