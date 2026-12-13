import CryptoKit
import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "Downloads")

/// A song downloaded from a link that waits in the library's Downloads list until Keep.
struct WaitingSong: Codable, Identifiable, Equatable, Sendable {
    var id: String
    /// The file, from the folder of the waiting downloads.
    var file: String
    /// The page that the song came from, and the site's name, like YouTube.
    var link: String?
    var site: String?
    /// The title of the page and its channel, which the suggestions read again after a relaunch.
    var pageTitle: String?
    var channel: String?
    /// The page's release and upload dates, for the suggested year. Nil until they are read: songs downloaded before
    /// Muskey kept them have their page read again once.
    var dates: PageDates?
    var added: Date
    /// The Add Album job that the song came with, and the album's name, for songs of an album.
    var album: String?
    var albumTitle: String?
    /// Values typed into the Downloads list that the file doesn't have yet, by `TagField`.
    var typed: [String: String]?

    var typedFields: [TagField: String] {
        Dictionary(uniqueKeysWithValues: (typed ?? [:]).compactMap { key, value in TagField(rawValue: key).map { ($0, value) } })
    }

    var page: TagSuggest.Page? {
        guard let pageTitle, !pageTitle.isEmpty else { return nil }
        return TagSuggest.Page(title: pageTitle, channel: channel, link: link.flatMap(URL.init(string:)), year: dates?.year)
    }
}

/// The downloads of links that wait for Keep: the link hotkey's songs and the albums of Add Album on the Mac. They wait
/// in a folder of Muskey's own in Application Support, which the music folders, the folder sync with the iPhone and the
/// Music app's Automatically Add never see, and the list of them survives a relaunch. Keep writes the typed tags into
/// the files and moves the songs into the library: a song alone at the top of the library folder as
/// `Artist - Title.m4a`, which the iPhone shows in the artist's Singles or Live, and a song of an album into
/// `Artist/Album/01 Title.m4a`. Songs that Add to Music hands to the Music app go there from the library, as any
/// download does. Remove moves the file to the Trash.
@MainActor final class WaitingDownloads: ObservableObject {
    static let shared = WaitingDownloads(folder: defaultFolder)

    static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Muskey/Downloads", directoryHint: .isDirectory)
    }

    let folder: URL
    /// The waiting songs, the newest first.
    @Published private(set) var songs: [WaitingSong] = []
    /// A song was moved into the library: from where it waited to where it is now. The app carries the song's place in
    /// the player, Recents, plays and caches along.
    var onMoved: (URL, URL) -> Void = { _, _ in }
    /// Songs were kept, for the library listing to read again.
    var onKept: ([URL]) -> Void = { _ in }
    /// Where Remove puts a file: the Trash, or nowhere in the self-test.
    var trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    private var loaded = false

    init(folder: URL) {
        self.folder = folder
    }

    private var indexFile: URL { folder.appending(path: "waiting.json") }

    // MARK: Reading

    /// Reads the list, the first time. Songs whose files are gone are left out.
    func load() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: indexFile) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let read = try? decoder.decode([WaitingSong].self, from: data) else {
            return log.error("downloads: the list of waiting songs can't be read")
        }
        let present = read.filter { FileManager.default.fileExists(atPath: url(of: $0).path) }
        songs = present.sorted { $0.added > $1.added }
        if present.count != read.count {
            log.info("downloads: \(read.count - present.count) waiting songs had no file")
            save()
        }
        log.info("downloads: \(self.songs.count) songs wait for Keep")
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encoder.encode(songs).write(to: indexFile, options: .atomic)
        } catch {
            log.error("downloads: the list couldn't be saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    func url(of song: WaitingSong) -> URL { folder.appending(path: song.file) }

    /// The waiting song at this path.
    func song(at url: URL) -> WaitingSong? {
        load()
        let path = TagEdit.resolved(url).path
        return songs.first { TagEdit.samePath(TagEdit.resolved(self.url(of: $0)).path, path) }
    }

    /// The path is inside the folder of the waiting downloads.
    func holds(_ url: URL) -> Bool {
        let root = TagEdit.resolved(folder).path + "/"
        return TagEdit.resolved(url).path.hasPrefix(root) || url.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/")
    }

    func song(_ id: String) -> WaitingSong? { songs.first { $0.id == id } }

    /// The song of a link that waits already, so the link hotkey plays it instead of downloading it again.
    func song(link: String) -> WaitingSong? {
        load()
        return songs.first { $0.link == link && $0.album == nil }
    }

    // MARK: Adding

    /// A new folder for the song of a link, which the song is written into before `add`.
    func newSongFolder() -> URL {
        let id = Self.newID()
        let url = folder.appending(path: "songs/\(id)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The folder that Add Album writes an album into while it waits, the same for each add of the same link, so an
    /// add that stopped goes on from the songs that it downloaded.
    func albumFolder(for link: String) -> URL {
        let hash = SHA256.hash(data: Data(link.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "albums/\(hash)", directoryHint: .isDirectory)
    }

    /// Adds a song whose file is in the folder of the waiting downloads already.
    @discardableResult
    func add(_ file: URL, link: String?, site: String?, pageTitle: String?, channel: String?, dates: PageDates? = nil, album: String? = nil,
             albumTitle: String? = nil) -> WaitingSong? {
        load()
        let root = TagEdit.resolved(folder).path + "/"
        let path = TagEdit.resolved(file).path
        guard path.hasPrefix(root) else {
            log.error("downloads: a song outside the folder of the downloads can't wait there")
            return nil
        }
        let relative = String(path.dropFirst(root.count))
        if let known = songs.first(where: { $0.file == relative }) { return known }
        let song = WaitingSong(id: Self.newID(), file: relative, link: link, site: site, pageTitle: pageTitle, channel: channel, dates: dates, added: Date(),
                               album: album, albumTitle: albumTitle)
        songs.insert(song, at: 0)
        save()
        log.info("downloads: a song waits for Keep\(album == nil ? "" : " with its album", privacy: .public), \(self.songs.count) waiting")
        return song
    }

    /// The songs that an album of Add Album wrote, once it ends.
    func addAlbum(_ files: [URL], job: String, link: String, title: String?) {
        let site = LinkParse.siteName(link)
        for file in files { add(file, link: link, site: site, pageTitle: nil, channel: nil, album: job, albumTitle: title) }
    }

    /// Keeps the values typed into the list for a song until Keep.
    func setTyped(_ id: String, _ fields: [TagField: String]) {
        guard let index = songs.firstIndex(where: { $0.id == id }) else { return }
        let typed = fields.isEmpty ? nil : Dictionary(uniqueKeysWithValues: fields.map { ($0.key.rawValue, $0.value) })
        guard songs[index].typed != typed else { return }
        songs[index].typed = typed
        save()
    }

    // MARK: The page's year

    /// The last read of a page's dates, which the next one waits for, so the songs of a long list never start a yt-dlp
    /// each at once.
    private var datesRead: Task<Void, Never>?

    /// The page that the suggestions of a waiting song read, with its year. A song that waited before Muskey kept the
    /// dates of its page, whose file has no year, has its page read once with yt-dlp. Spotify songs, songs of albums
    /// and links to files are left as they are, and a page that couldn't be read is read again after a relaunch.
    func page(of song: WaitingSong, tags: TagEdit.Tags) async -> TagSuggest.Page? {
        guard let page = song.page else { return nil }
        guard song.dates == nil, tags.year?.trimmingCharacters(in: .whitespaces).isEmpty != false, song.album == nil,
              let link = song.link, Spotify.uri(from: link) == nil, !LinkAdder.direct(link), let downloader = Downloader.find()
        else { return page }
        let previous = datesRead
        let read = Task { @MainActor () -> PageDates? in
            await previous?.value
            return await Self.readDates(link, downloader: downloader)
        }
        datesRead = Task { _ = await read.value }
        guard let dates = await read.value else { return page }
        if let index = songs.firstIndex(where: { $0.id == song.id }) {
            songs[index].dates = dates
            save()
        }
        var dated = page
        dated.year = dates.year
        return dated
    }

    /// The release and upload dates of a page, read with yt-dlp without downloading anything.
    nonisolated static func readDates(_ link: String, downloader: URL) async -> PageDates? {
        let arguments = ["--ignore-config", "--no-warnings", "--skip-download", "--no-playlist", "--playlist-items", "1",
                         "--print", "%(.{release_year,release_date,upload_date})j", "--", link]
        let result = await LinkReader.run(downloader, arguments, seconds: 40)
        guard result.status == 0 else {
            log.info("downloads: the dates of a page couldn't be read: \(result.error, privacy: .public)")
            return nil
        }
        let line = String(decoding: result.output, as: UTF8.self).split(separator: "\n").last { $0.hasPrefix("{") }
        return line.flatMap { PageDates.read(Data($0.utf8)) }
    }

    // MARK: Remove and Keep

    /// Moves the songs' files to the Trash and takes them off the list.
    func remove(_ ids: [String]) {
        let fm = FileManager.default
        var removed = 0
        for id in ids {
            guard let song = song(id) else { continue }
            let file = url(of: song)
            // Spelled as the undo steps spell it, while its folder is still there to resolve.
            let resolved = TagEdit.resolved(file)
            if fm.fileExists(atPath: file.path) {
                do { try trash(file) } catch { log.error("downloads: a removed song couldn't go to the Trash: \(error.localizedDescription, privacy: .public)") }
            }
            Task { await TagEdit.forget(resolved) }
            songs.removeAll { $0.id == id }
            removeEmptyFolders(from: file.deletingLastPathComponent())
            removed += 1
        }
        if removed > 0 {
            save()
            log.info("downloads: removed \(removed) waiting songs")
        }
    }

    struct Kept: Sendable {
        var kept: [(id: String, url: URL)] = []
        var failed: [(id: String, message: String)] = []
    }

    /// Writes the typed values into each song, then moves it into `root`, the library folder. A song whose tags
    /// couldn't be written stays on the list with the reason.
    func keep(_ ids: [String], into root: URL) async -> Kept {
        var result = Kept()
        let picked = ids.compactMap { song($0) }
        guard !picked.isEmpty else { return result }
        // The typed values first, as one change that ⌘Z takes back.
        var edits: [TagEdit.Edit] = []
        for song in picked {
            var change = TagEdit.Change()
            for (field, value) in song.typedFields { field.set(value, in: &change) }
            if !change.isEmpty { edits.append(TagEdit.Edit(url: url(of: song), change: change)) }
        }
        var refused: [String: String] = [:]
        if !edits.isEmpty {
            let written = await TagEdit.apply(edits, move: false)
            for failed in written.failed {
                if let song = picked.first(where: { TagTableModel.same(url(of: $0), failed.url) }) { refused[song.id] = failed.failure.message }
            }
        }
        for song in picked {
            if let message = refused[song.id] {
                result.failed.append((song.id, message))
                continue
            }
            let from = url(of: song)
            guard let tags = try? await TagEdit.read(from) else {
                result.failed.append((song.id, TagEdit.Failure.missing.message))
                continue
            }
            let target = root.appending(path: Self.place(for: tags, file: from, inAlbum: song.album != nil))
            do {
                // A library on another disk takes a copy, which stays off the main thread.
                let to = try await Task.detached(priority: .userInitiated) { try Self.move(from, to: target) }.value
                // The tags written here and on the back of the record are taken back in the library, never here.
                await TagEdit.moved(from: from, to: to)
                onMoved(from, to)
                songs.removeAll { $0.id == song.id }
                removeEmptyFolders(from: from.deletingLastPathComponent())
                result.kept.append((song.id, to))
            } catch {
                log.error("downloads: a song couldn't be moved into the library: \(error.localizedDescription, privacy: .public)")
                result.failed.append((song.id, "The song couldn't be moved into the library"))
            }
        }
        save()
        if !result.kept.isEmpty { onKept(result.kept.map(\.url)) }
        log.info("downloads: kept \(result.kept.count) songs, \(result.failed.count) not kept")
        return result
    }

    /// Where a kept song goes in the library: a song alone as `Artist - Title.m4a` at the top, like the link hotkey
    /// always wrote, and a song of an album in its album's folder with its number.
    nonisolated static func place(for tags: TagEdit.Tags, file: URL, inAlbum: Bool) -> String {
        let ext = file.pathExtension.isEmpty ? "m4a" : file.pathExtension.lowercased()
        let title = tags.title ?? file.deletingPathExtension().lastPathComponent
        if inAlbum, let album = tags.album, !album.isEmpty {
            let artist = tags.albumArtist ?? tags.artist ?? ""
            return AlbumNames.folder(albumArtist: artist, album: album) + "/"
                + AlbumNames.fileName(title: title, track: tags.track, disc: tags.disc ?? 1, discs: tags.discCount ?? 1, ext: ext)
        }
        let name = LinkAdder.fileName(title: title, artist: tags.artist)
        return ext == "m4a" ? name : String(name.dropLast(4)) + "." + ext
    }

    /// Moves a file to `target`, or to `Name 2.ext` when a song is there, across disks too.
    nonisolated static func move(_ from: URL, to target: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let destination = AlbumNames.unique(target)
        do {
            try TagMover.renameExclusive(from, to: destination)
        } catch let error as POSIXError where error.code == .EXDEV {
            try fm.copyItem(at: from, to: destination)
            try? fm.removeItem(at: from)
        }
        return destination
    }

    /// Removes the folders that a song left empty, up to the folder of the downloads.
    private func removeEmptyFolders(from start: URL) {
        let fm = FileManager.default
        let root = TagEdit.resolved(folder).path
        var current = TagEdit.resolved(start)
        while current.path.hasPrefix(root + "/") {
            guard let names = try? fm.contentsOfDirectory(atPath: current.path), names.allSatisfy({ $0 == ".DS_Store" || $0.hasPrefix(".muskey") }) else { return }
            for name in names { try? fm.removeItem(at: current.appending(path: name)) }
            guard (try? fm.removeItem(at: current)) != nil else { return }
            current = current.deletingLastPathComponent()
        }
    }

    private static func newID() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased() }
}
