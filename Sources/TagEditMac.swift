import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "TagEdit")

/// The Mac's side of tag edits: the music folders of Settings > Library that songs move inside of, and everything
/// that follows an edit or a move, whichever screen made it (the tag table, the web remote, `muskey tags`).
///
/// After each change:
/// - the keys of full listens, the half or double tempos, and the lyrics with their timings follow the song to its new
///   title, artist and album (`KeyCache`, `bpmScales`, `LyricsStore`); Noiseblend's answers stay with the old name,
///   since the new name is looked up again;
/// - the caches named by the file's path, size and date follow the file: stems, notes, waveforms, and the stems file
///   that lyric timings and melody ranges were read from;
/// - the library listing reads the file again and keeps its key, tempo and melody range (`WebLibrary`), and the ids of
///   the web remote, which hash the path, are made again;
/// - Recents and the play counts of the vinyl cabinet follow a moved file, and so does Muskey Player's queue, whose
///   song that plays gets its new title in Now Playing without a new listen;
/// - Add to Music doesn't hand a moved song to Music again, and the folder sync tells the iPhone about the move;
/// - `changed` is posted with the `[TagEdit.Done]`, for screens that show tags.
@MainActor enum TagEditMac {
    static let changed = Notification.Name("muskey.tags.changed")

    /// The app's own stores, which the app hands over at launch.
    struct Stores {
        let keyCache: KeyCache
        let lyrics: LyricsStore
        let player: FilePlayer?
        let nowPlaying: NowPlaying?
    }

    private static var stores: Stores?

    static func install(_ stores: Stores) {
        self.stores = stores
        TagEdit.host = TagEdit.Host(
            roots: { Preferences.shared.remoteFolders.map { URL(fileURLWithPath: realPath($0), isDirectory: true) } },
            skips: { url in MusicAutoAdd.inOtherApp(url) || inRecordings(url) },
            isPlaying: { url in stores.player?.current.map { TagEdit.samePath(realPath($0.path), url.path) } ?? false },
            willMove: { from, to in MusicAutoAdd.shared.moved(from: from.path, to: to.path) },
            didChange: { done in carry(done, stores: stores) }
        )
    }

    /// The recordings that sync with the iPhone, which keep the names that they were given: in the Recordings folder of
    /// a music folder, and in the folder that the folder sync keeps them in, which is outside the synced folder when that
    /// is in the Music folder.
    static func inRecordings(_ url: URL) -> Bool {
        var folders = Preferences.shared.remoteFolders.map { realPath($0) + "/" + WebSync.recordingsName }
        if let synced = RecordingShelf.phoneFolder { folders.append(realPath(synced.path)) }
        return folders.contains { url.path.hasPrefix($0 + "/") }
    }

    /// The title, artist and album that Muskey Player reports for a file with these tags, which the keys and lyrics
    /// are kept by. A file without a title is named after the file, and `Artist - Title` gives both.
    static func song(_ tags: TagEdit.Tags, url: URL) -> [String?] {
        var title = tags.title, artist = tags.artist
        if title == nil {
            let name = url.deletingPathExtension().lastPathComponent
            if artist == nil, let dash = name.range(of: " - ") {
                artist = name[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
                title = name[dash.upperBound...].trimmingCharacters(in: .whitespaces)
            } else {
                title = name
            }
        }
        return [title, artist, tags.album]
    }

    /// The tempo with the half or double chosen for each song, by `KeyCache.id`.
    static var bpmScales: [String: Double] {
        get { UserDefaults.standard.dictionary(forKey: "bpmScales") as? [String: Double] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "bpmScales") }
    }

    static func carry(_ done: [TagEdit.Done], stores: Stores) {
        let stemsNames = carryStores(done, stores: stores)
        for change in done {
            WebSync.recordMove(from: change.from, to: change.to, fromHash: change.oldHash, toHash: change.newHash)
            log.info("tags: \(change.undo ? "undid" : "edited", privacy: .public) a song\(change.moved ? " and moved it" : "", privacy: .public)")
        }
        let library = done.map { WebLibrary.Retag(from: $0.from.path, to: $0.to) }
        // At once, so the list that the web remote asks for right after a save has the new paths and covers.
        WebRemote.shared.forgetFolderIndex()
        WebRemote.shared.forgetCovers()
        Task { @MainActor in
            await WebLibrary.shared.retagged(library, stems: stemsNames)
            NotificationCenter.default.post(name: changed, object: done)
        }
    }

    /// What the app keeps by a song's name or by its file's path, carried to the new name and path. Gives the old
    /// and new name of each stems file that was renamed.
    @discardableResult
    static func carryStores(_ done: [TagEdit.Done], stores: Stores) -> [String: String] {
        var stemsNames: [String: String] = [:]
        for change in done {
            if let renamed = Caches.carry(change) { stemsNames[renamed.old] = renamed.new }
            let old = song(change.before, url: change.from), new = song(change.after, url: change.to)
            if old != new {
                stores.keyCache.rename(from: old, to: new)
                if let from = KeyCache.id(old), let to = KeyCache.id(new) {
                    var scales = bpmScales
                    if let scale = scales.removeValue(forKey: from) {
                        if scales[to] == nil { scales[to] = scale }
                        bpmScales = scales
                    }
                }
                stores.lyrics.rename(from: lyricsID(old, duration: change.before.duration), to: lyricsID(new, duration: change.after.duration))
                if stores.player?.current.map({ TagEdit.samePath(realPath($0.path), change.from.path) }) == true {
                    stores.nowPlaying?.expectRename(from: old, to: new)
                }
            }
            if change.moved {
                RecentSongs.moved(from: change.from, to: change.to)
                SongPlays.moved(from: change.from, to: change.to)
            }
            stores.player?.retagged(from: change.from, to: change.to, song: new)
        }
        if !stemsNames.isEmpty { stores.lyrics.renameFiles(stemsNames) }
        return stemsNames
    }

    /// The id that `LyricsFinder.id` gives a song with this title, artist and album, and this length.
    static func lyricsID(_ song: [String?], duration: Double) -> String {
        (song.map { $0 ?? "" } + [String(Int(duration.rounded()))]).joined(separator: "\u{1F}")
    }

    /// The iPhone moved a song of the synced folder after an edit of its tags, and the Mac moved its copy to match.
    /// The new tags arrive with the file right after, which the library reads as a changed file.
    static func followed(from: URL, to: URL) {
        MusicAutoAdd.shared.moved(from: from.path, to: to.path)
        RecentSongs.moved(from: from, to: to)
        SongPlays.moved(from: from, to: to)
        stores?.player?.moved(from: from, to: to)
    }

    /// The caches of a file that are named by its path, size and date.
    enum Caches {
        /// Renames the stems, notes and waveform of the file before the change to the names of the file after it.
        /// Gives the old and new name of the stems file, which lyric timings and melody ranges name.
        @discardableResult
        static func carry(_ change: TagEdit.Done) -> (old: String, new: String)? {
            let fm = FileManager.default
            var stems: (old: String, new: String)?
            if let old = StemsCache.url(for: change.from.path, size: Int(change.oldSize), date: change.oldModified),
               let new = StemsCache.url(for: change.to.path), old != new
            {
                if move(old, to: new) { stems = (old.lastPathComponent, new.lastPathComponent) }
                // Notes are named by the stems file, with the stem after it.
                let oldID = old.deletingPathExtension().lastPathComponent, newID = new.deletingPathExtension().lastPathComponent
                for name in (try? fm.contentsOfDirectory(atPath: NotesStore.folder.path)) ?? [] where name.hasPrefix(oldID + "-") {
                    move(NotesStore.folder.appending(path: name), to: NotesStore.folder.appending(path: newID + name.dropFirst(oldID.count)))
                }
            }
            if let old = WaveformStore.key(file: change.from.path, size: Int(change.oldSize), date: change.oldModified),
               let new = WaveformStore.key(file: change.to.path), old != new
            {
                move(WaveformStore.folder.appending(path: old + ".json"), to: WaveformStore.folder.appending(path: new + ".json"))
            }
            return stems
        }

        @discardableResult
        private static func move(_ from: URL, to: URL) -> Bool {
            let fm = FileManager.default
            guard fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) else { return false }
            return (try? fm.moveItem(at: from, to: to)) != nil
        }
    }
}
