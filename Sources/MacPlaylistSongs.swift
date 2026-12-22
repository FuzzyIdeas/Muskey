import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "PlaylistSongs")

/// Take Out of Playlist, Add to Playlist and Move to Playlist for the songs of the Mac's music folders: from the vinyl cabinet's song
/// lists, and from the iPhone through `/api/playlist-songs`.
@MainActor enum MacPlaylistSongs {
    /// The one folder that holds every song of an album, nil for an album whose songs are in several folders.
    static func folder(of album: MacAlbum) -> URL? {
        let folders = Set(album.songs.map { $0.url.deletingLastPathComponent().standardizedFileURL.path })
        guard folders.count == 1, let path = folders.first else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func isPlaylist(_ album: MacAlbum) -> Bool {
        album.shelf == nil && !album.untagged && PlaylistSongs.isPlaylist(album.source) && folder(of: album) != nil
    }

    /// The playlist albums that songs can be added to, by title, without `except`.
    static func playlists(_ albums: [MacAlbum], except: String? = nil) -> [MacAlbum] {
        albums.filter { $0.id != except && isPlaylist($0) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// The songs of `albums` as `PlaylistSongs` compares them, with the artist that each song's own tags name.
    static func copies(_ albums: [MacAlbum]) -> [PlaylistSongs.Copy] {
        albums.flatMap { album in
            album.songs.map { song in
                let artist = song.keyName.flatMap { $0.count > 1 ? $0[1] : nil } ?? album.artist
                return PlaylistSongs.Copy(url: song.url, title: song.title, artist: artist, duration: song.duration, link: song.source,
                                          albumCover: song.albumCover)
            }
        }
    }

    struct Outcome: Sendable {
        /// Where each song went: its new place for a song taken out, the clone for a song added.
        var files: [URL] = []
        /// Songs taken out that the library had in another album already, so their playlist copy went to the Trash.
        var trashed = 0
        /// Songs that the playlist had already.
        var already = 0
        var failed = 0
    }

    /// Takes songs out of a playlist album. A song that the library keeps in another album too loses only its
    /// playlist copy, which goes to the Trash; every other song keeps its file, with the playlist's tags replaced by
    /// those of the album that Noiseblend knows it from, or none, in one step of Undo.
    static func takeOut(_ files: [URL], of playlist: MacAlbum, library: [MacAlbum]) async -> Outcome {
        let others = copies(library.filter { $0.id != playlist.id && !isPlaylist($0) })
        var outcome = Outcome()
        var edits: [TagEdit.Edit] = []
        var videos: [String] = []
        for file in files {
            guard let tags = try? await TagEdit.read(file) else {
                outcome.failed += 1
                continue
            }
            if let video = PlaylistFeed.videoID(of: tags.link) { videos.append(video) }
            let song = PlaylistSongs.Copy(url: file, title: tags.title ?? TagSuggest.fileName(file, track: nil).title, artist: tags.artist,
                                          duration: tags.duration, link: tags.link)
            // The comparison reads a block of each file with the same title, away from the main thread.
            if let twin = await Task.detached(priority: .userInitiated, operation: { PlaylistSongs.twin(of: song, among: others) }).value {
                do {
                    try trashFile(file)
                    outcome.trashed += 1
                    outcome.files.append(twin)
                    log.info("playlist: a song's other copy stays, its playlist copy went to the Trash")
                } catch {
                    outcome.failed += 1
                    log.error("playlist: a song's playlist copy couldn't be moved to the Trash: \(error.localizedDescription, privacy: .public)")
                }
                continue
            }
            let found = await PlaylistSongs.foundAlbum(of: file, tags: tags)
            edits.append(TagEdit.Edit(url: file, change: PlaylistSongs.takeOut(found: found)))
        }
        // A playlist left with one song keeps being an album, in the same step of Undo.
        let taken = Set(files.map { TagEdit.resolved($0).path })
        let left = playlist.songs.filter { !taken.contains(TagEdit.resolved($0.url).path) }
        let kept = left.count == 1 && !edits.isEmpty ? left.first.map { TagEdit.resolved($0.url).path } : nil
        if let kept { edits.append(TagEdit.Edit(url: URL(fileURLWithPath: kept), change: PlaylistSongs.keepsAlbum)) }
        if !edits.isEmpty {
            let result = await TagEdit.apply(edits)
            outcome.files += result.done.filter { TagEdit.resolved($0.from).path != kept }.map(\.to)
            outcome.failed += result.failed.filter { TagEdit.resolved($0.url).path != kept }.count
        }
        // A synced playlist counts the songs taken out as known, so the next sync doesn't download them again.
        if let link = playlist.source, !videos.isEmpty { PlaylistSyncer.shared.take(videos: videos, link: link) }
        log.info("playlist: \(files.count) songs taken out, \(outcome.trashed) of them kept in their other album, \(outcome.failed) failed")
        return outcome
    }

    /// Adds songs to a playlist album as clones with its tags, after its last track. The songs stay where they were.
    static func add(_ files: [URL], to playlist: MacAlbum) async -> Outcome {
        guard let folder = folder(of: playlist), let link = playlist.source else { return Outcome(failed: files.count) }
        let target = PlaylistSongs.Target(title: playlist.title, artist: playlist.artist, link: link, folder: folder)
        let result = await PlaylistSongs.add(files, to: target, has: copies([playlist]))
        log.info("playlist: \(result.written.count) songs added, \(result.already) there already, \(result.failed) failed")
        return Outcome(files: result.written, already: result.already, failed: result.failed)
    }

    /// Moves songs into a playlist album: adds them as Add to Playlist does, then moves each original to the Trash. A
    /// song that the playlist lists already only loses its original. A playlist that a song leaves counts its video as
    /// taken out, and keeps being an album with the one song that it may have left.
    static func move(_ files: [URL], to playlist: MacAlbum, library: [MacAlbum]) async -> Outcome {
        guard let folder = folder(of: playlist), let link = playlist.source else { return Outcome(failed: files.count) }
        let target = PlaylistSongs.Target(title: playlist.title, artist: playlist.artist, link: link, folder: folder)
        let result = await PlaylistSongs.add(files, to: target, has: copies([playlist]))
        var outcome = Outcome(already: result.own, failed: result.failed)
        var gone = Set<String>()
        let roots = TagEdit.host.roots().map(TagEdit.resolved)
        for (from, to) in result.placed {
            do {
                try trashFile(from)
                gone.insert(TagEdit.resolved(from).path)
                outcome.files.append(to)
                let path = TagEdit.resolved(from).path
                TagMover.removeEmptyFolders(from: from.deletingLastPathComponent(), upTo: roots.first { path.hasPrefix($0.path + "/") })
            } catch {
                // The song is in the playlist now, and its original stays where it was.
                outcome.failed += 1
                log.error("playlist: a moved song's original couldn't be moved to the Trash: \(error.localizedDescription, privacy: .public)")
            }
        }
        // The other playlists that songs left.
        var edits: [TagEdit.Edit] = []
        for source in library where source.id != playlist.id && isPlaylist(source) {
            let left = source.songs.filter { !gone.contains(TagEdit.resolved($0.url).path) }
            guard left.count < source.songs.count else { continue }
            let videos = source.songs.filter { gone.contains(TagEdit.resolved($0.url).path) }.compactMap { PlaylistFeed.videoID(of: $0.source) }
            if let link = source.source, !videos.isEmpty { PlaylistSyncer.shared.take(videos: videos, link: link) }
            if left.count == 1, let kept = left.first { edits.append(TagEdit.Edit(url: kept.url, change: PlaylistSongs.keepsAlbum)) }
        }
        if !edits.isEmpty { _ = await TagEdit.apply(edits) }
        log.info("playlist: \(outcome.files.count) songs moved, \(result.own) there already, \(outcome.failed) failed")
        return outcome
    }

    /// Moves a playlist copy to the Trash. The self-test deletes it instead.
    static var trashFile: (URL) throws -> Void = { try trash($0) }

    /// The Trash, through the folder sync for a file of the synced folder, which keeps a tombstone so the iPhone's
    /// copy goes too instead of coming back.
    private static func trash(_ file: URL) throws {
        if let root = WebSync.folder?.resolvingSymlinksInPath().standardizedFileURL.path {
            let path = file.resolvingSymlinksInPath().standardizedFileURL.path
            if path.hasPrefix(root + "/") { return try WebSync.delete(String(path.dropFirst(root.count + 1))) }
        }
        try FileManager.default.trashItem(at: file, resultingItemURL: nil)
    }
}
