import AVFoundation
import Foundation

/// `--playlist-songs-selftest`: Take Out of Playlist and Add to Playlist on real files in a temporary music folder.
/// It checks where each song taken out lands (Singles, Live, or the other album that has it too), that the playlist
/// stays a playlist, and the clone that Add to Playlist writes. Noiseblend isn't asked, and nothing goes to the Trash.
/// Exits before the app starts.
enum PlaylistSongsSelfTest {
    static let link = "https://www.youtube.com/playlist?list=PLmuskeyselftest02"

    static func run() -> Int32 {
        let report = TagEditSelfTest.Report()
        // Only in this process: the switch of the Noiseblend integration reads off.
        UserDefaults.standard.setVolatileDomain([OnlineLinks.allowedKey: false], forName: UserDefaults.argumentDomain)
        final class Flag: @unchecked Sendable { var done = false }
        let flag = Flag()
        Task.detached {
            let folder = FileManager.default.temporaryDirectory.appending(path: "muskey-playlist-selftest-\(UUID().uuidString.prefix(8))")
            defer { try? FileManager.default.removeItem(at: folder) }
            do {
                try await runAll(folder, report)
            } catch {
                report.check(false, "self-test stopped: \(error)")
            }
            DispatchQueue.main.async { flag.done = true }
        }
        // The edits ask the main thread for the music folders, so it keeps running while they wait.
        let deadline = Date().addingTimeInterval(120)
        while !flag.done, Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        if !flag.done { report.check(false, "self-test didn't finish in 2 minutes") }
        print(report.failures == 0 ? "playlist songs: every check passed" : "playlist songs: \(report.failures) checks failed")
        return report.failures
    }

    private static func runAll(_ folder: URL, _ report: TagEditSelfTest.Report) async throws {
        // Resolved once it exists, as /var of the temporary folder is a link to /private/var.
        try FileManager.default.createDirectory(at: folder.appending(path: "Music"), withIntermediateDirectories: true)
        let root = TagEdit.resolved(folder.appending(path: "Music"))
        await MainActor.run {
            TagEdit.host = TagEdit.Host(roots: { [root] })
            MacPlaylistSongs.trashFile = { try FileManager.default.removeItem(at: $0) }
        }
        // Road Mix by Kite, made from a playlist, with songs of three artists.
        let mix = [("Open Road", "June Harlow"), ("Harbour", "Mira Vale"), ("Night Ferry (Live)", "Fen Ashby"), ("Paper Lanterns", "Fen Ashby")]
        for (i, (title, artist)) in mix.enumerated() {
            try await song(root, "Kite/Road Mix/0\(i + 1) \(title).m4a", TagEdit.Change(
                title: title, artist: artist, albumArtist: "Kite", album: "Road Mix", track: i + 1, trackCount: mix.count,
                link: "https://www.youtube.com/watch?v=mixsong000\(i + 1)", albumLink: link
            ))
        }
        // Mira Vale's album Open Water, which has Harbour too, and a single of Ola Brandt.
        for (i, title) in ["Low Tide", "Harbour", "Glass Coast", "Slow Signal"].enumerated() {
            try await song(root, "Mira Vale/Open Water/0\(i + 1) \(title).m4a",
                           TagEdit.Change(title: title, artist: "Mira Vale", album: "Open Water", track: i + 1, trackCount: 4))
        }
        let single = try await song(root, "Ola Brandt/Unknown Album/Coast Road.m4a", TagEdit.Change(title: "Coast Road", artist: "Ola Brandt"))
        // For Move to Playlist: another single, and a second copy of Open Road outside the playlist, as a song that
        // was downloaded twice.
        let lights = try await song(root, "Ola Brandt/Unknown Album/Harbour Lights.m4a", TagEdit.Change(title: "Harbour Lights", artist: "Ola Brandt"))
        let stray = try await song(root, "June Harlow/Unknown Album/Open Road.m4a", TagEdit.Change(
            title: "Open Road", artist: "June Harlow", link: "https://www.youtube.com/watch?v=mixsong0001"
        ))

        var albums = try await grouped(root)
        guard let playlist = albums.first(where: { $0.title == "Road Mix" }) else { return report.check(false, "the playlist shows as an album") }
        let isPlaylist = await MainActor.run { MacPlaylistSongs.isPlaylist(playlist) }
        report.check(isPlaylist && playlist.songs.count == 4, "the album made from a playlist link counts as a playlist (\(playlist.songs.count) songs)")
        let open = albums.first { $0.title == "Open Water" }
        let others = await MainActor.run { MacPlaylistSongs.playlists(albums) }.map(\.title)
        report.check(others == ["Road Mix"], "Add to Playlist offers only the playlist (\(others))")

        // Take out Harbour, Night Ferry (Live) and Paper Lanterns.
        let picked = playlist.songs.filter { $0.title != "Open Road" }.map(\.url)
        let out = await MacPlaylistSongs.takeOut(picked, of: playlist, library: albums)
        report.check(out.failed == 0 && out.trashed == 1 && out.files.count == 3,
                     "take out: 3 songs, one of them kept in its other album (\(out.files.count) done, \(out.trashed) kept, \(out.failed) failed)")
        report.check(!FileManager.default.fileExists(atPath: root.appending(path: "Kite/Road Mix/02 Harbour.m4a").path),
                     "take out: the playlist copy of a song that Open Water has too is gone")
        albums = try await grouped(root)
        let mixAfter = albums.first { $0.title == "Road Mix" }
        let stillPlaylist = await MainActor.run { mixAfter.map(MacPlaylistSongs.isPlaylist) ?? false }
        report.check(mixAfter?.songs.map(\.title) == ["Open Road"] && stillPlaylist,
                     "take out: the playlist keeps its other song and stays a playlist (\(mixAfter?.songs.map(\.title) ?? []))")
        report.check(albums.first { $0.title == "Open Water" }?.songs.count == open?.songs.count, "take out: Open Water keeps its 4 songs")
        let live = albums.first { $0.id == AlbumShelves.id(artist: "Fen Ashby", shelf: .live) }
        report.check(live?.songs.map(\.title) == ["Night Ferry (Live)"], "take out: a live title goes to its artist's Live (\(live?.songs.map(\.title) ?? []))")
        let singles = albums.first { $0.id == AlbumShelves.id(artist: "Fen Ashby", shelf: .singles) }
        report.check(singles?.songs.map(\.title) == ["Paper Lanterns"], "take out: a song goes to its artist's Singles (\(singles?.songs.map(\.title) ?? []))")
        let taken = live?.songs.first.map(\.url)
        let tags = if let taken { try await TagEdit.read(taken) } else { TagEdit.Tags?.none }
        report.check(tags?.album == nil && tags?.albumArtist == nil && tags?.albumLink == nil && tags?.track == nil && tags?.artist == "Fen Ashby",
                     "take out: the song loses the album, its artist, number and link, and keeps its own artist")
        report.check(taken.map { !$0.path.contains("/Kite/") } ?? false, "take out: the file moves out of the playlist's folder (\(taken?.path.dropFirst(root.path.count) ?? ""))")

        // Add the single of Ola Brandt to Road Mix, twice.
        guard let target = albums.first(where: { $0.title == "Road Mix" }) else { return }
        let added = await MacPlaylistSongs.add([single], to: target)
        report.check(added.files.count == 1 && added.failed == 0, "add: the song is added (\(added.files.count) added, \(added.failed) failed)")
        let clone = added.files.first
        report.check(clone?.lastPathComponent == "02 Coast Road.m4a" && clone?.deletingLastPathComponent().lastPathComponent == "Road Mix",
                     "add: the clone goes after the playlist's last song, in its folder (\(clone?.lastPathComponent ?? "none"))")
        report.check(FileManager.default.fileExists(atPath: single.path), "add: the song stays where it was")
        albums = try await grouped(root)
        let grown = albums.first { $0.title == "Road Mix" }
        report.check(grown?.songs.map(\.title) == ["Open Road", "Coast Road"], "add: the playlist lists the song (\(grown?.songs.map(\.title) ?? []))")
        report.check(albums.contains { $0.id == AlbumShelves.id(artist: "Ola Brandt", shelf: .singles) }, "add: the song still shows in its artist's Singles")
        if let grown {
            let again = await MacPlaylistSongs.add([single], to: grown)
            report.check(again.files.isEmpty && again.already == 1, "add: a song that the playlist has is skipped (\(again.already) already)")
        }

        // Move Harbour Lights and the second Open Road into Road Mix.
        albums = try await grouped(root)
        guard let mix = albums.first(where: { $0.title == "Road Mix" }) else { return report.check(false, "move: the playlist is listed") }
        let moved = await MacPlaylistSongs.move([lights, stray], to: mix, library: albums)
        report.check(moved.files.count == 2 && moved.failed == 0, "move: 2 songs moved (\(moved.files.count) moved, \(moved.failed) failed)")
        report.check(!FileManager.default.fileExists(atPath: lights.path) && !FileManager.default.fileExists(atPath: stray.path),
                     "move: the originals are gone")
        report.check(!FileManager.default.fileExists(atPath: root.appending(path: "June Harlow").path), "move: the folder that the move left empty is gone")
        albums = try await grouped(root)
        let moves = albums.first { $0.title == "Road Mix" }
        report.check(moves?.songs.map(\.title) == ["Open Road", "Coast Road", "Harbour Lights"],
                     "move: the playlist lists the new song once and Open Road once (\(moves?.songs.map(\.title) ?? []))")
        let brandt = albums.first { $0.id == AlbumShelves.id(artist: "Ola Brandt", shelf: .singles) }
        report.check(brandt?.songs.map(\.title) == ["Coast Road"], "move: the moved single leaves its artist's Singles (\(brandt?.songs.map(\.title) ?? []))")
        if let moves, let own = moves.songs.first?.url {
            let again = await MacPlaylistSongs.move([own], to: moves, library: albums)
            report.check(again.files.isEmpty && again.already == 1 && FileManager.default.fileExists(atPath: own.path),
                         "move: a song of the playlist stays where it is (\(again.already) already)")
        }
    }

    /// A two-second song at `path` inside `root`, with `change` written into it.
    @discardableResult
    private static func song(_ root: URL, _ path: String, _ change: TagEdit.Change) async throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try TagEditSelfTest.makeSong(url, format: kAudioFormatMPEG4AAC, seconds: 2)
        let result = await TagEdit.apply([TagEdit.Edit(url: url, change: change)], move: false)
        if let failed = result.failed.first { throw failed.failure }
        return url
    }

    /// The albums of the music folder, grouped as the vinyl cabinet groups them, from the tags in the files.
    private static func grouped(_ root: URL) async throws -> [MacAlbum] {
        var folders = [FolderIndex.Folder(path: root.path, id: "f0", name: root.lastPathComponent, parent: nil)]
        var byPath = [root.path: 0]
        func folder(_ path: String) -> Int {
            if let known = byPath[path] { return known }
            guard path.count > root.path.count else { return 0 }
            let parent = folder((path as NSString).deletingLastPathComponent)
            folders.append(FolderIndex.Folder(path: path, id: "f\(folders.count)", name: (path as NSString).lastPathComponent, parent: parent))
            byPath[path] = folders.count - 1
            return folders.count - 1
        }
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "m4a" }.map(TagEdit.resolved).sorted { $0.path < $1.path }
        var songs: [FolderIndex.Song] = []
        var tags: [WebLibrary.AlbumTags?] = []
        for (i, url) in files.enumerated() {
            let name = url.deletingPathExtension().lastPathComponent
            songs.append(FolderIndex.Song(url: url, id: "s\(i)", name: name, search: name.lowercased(), added: Date(timeIntervalSince1970: Double(i)),
                                          folder: folder(url.deletingLastPathComponent().path)))
            let read = try await TagEdit.read(url)
            tags.append(WebLibrary.AlbumTags(title: read.title, artist: read.artist, album: read.album, track: read.track ?? 0, disc: read.disc ?? 0,
                                             duration: read.duration, links: SourceLinks.Pair(song: read.link, album: read.albumLink),
                                             shelf: read.shelf, albumArtist: read.albumArtist))
        }
        let index = FolderIndex(roots: [0], folders: folders, songs: songs, newest: [], songIDs: [:], folderIDs: [:], full: false)
        return MacAlbums.group(index, tags: tags)
    }
}
