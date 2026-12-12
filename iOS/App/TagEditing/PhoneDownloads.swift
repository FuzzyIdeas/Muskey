import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "downloads")

/// The songs that the iPhone downloaded itself, from a link or with Add Album, which wait in the Downloads list until
/// Keep. Their tags get fixed there, and Keep moves them into the Muskey folder, which the folder sync carries to the
/// Mac. Songs that a Mac downloaded come into the library as before.
///
/// They wait in the hidden `.Downloads` folder inside the Muskey folder: the library, the folder sync and the moves
/// after a tag edit all leave hidden folders alone, and a song there plays as an iPhone song. A single download sits
/// at the top of the folder, and the songs of an album in `Album Artist/Album/`, as Add Album names them.
@MainActor @Observable
final class PhoneDownloads {
    static let folderName = ".Downloads"
    static var root: URL { Library.folder.appendingPathComponent(folderName, isDirectory: true) }

    /// A single download, or the songs of an album that Add Album downloaded.
    struct Group: Identifiable, Equatable {
        /// The song's path, or the album's folder, inside the Muskey folder.
        let id: String
        let title: String
        let artist: String
        let songs: [Song]
        let isAlbum: Bool
        let added: Date
    }

    private(set) var songs: [Song] = []
    private(set) var groups: [Group] = []
    /// When each song arrived, by its id.
    @ObservationIgnored private var added: [String: Date] = [:]
    /// Mock launches list their downloads without files.
    @ObservationIgnored var mock = false
    weak var model: AppModel?

    var isEmpty: Bool { songs.isEmpty }

    func song(path: String) -> Song? { songs.first { $0.id == "local:" + path } }
    func song(id: String) -> Song? { songs.first { $0.id == id } }

    /// Reads the folder again.
    func reload() async {
        guard !mock else { return }
        let root = Self.root
        let files: [(URL, Date)] = await Task.detached(priority: .userInitiated) {
            let keys: [URLResourceKey] = [.isRegularFileKey, .creationDateKey]
            let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            return (walker?.allObjects as? [URL] ?? []).compactMap { url -> (URL, Date)? in
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                      ["m4a", "mp3", "mp4", "aac", "wav", "flac", "opus", "webm", "ogg"].contains(url.pathExtension.lowercased())
                else { return nil }
                return (url, values.creationDate ?? .distantPast)
            }
        }.value
        var read: [Song] = []
        for (url, date) in files {
            guard let path = TagRekey.relative(url) else { continue }
            let id = "local:" + path
            added[id] = date
            if let known = songs.first(where: { $0.id == id && $0.size == Self.size(url) }) {
                read.append(known)
            } else {
                read.append(await Library.readTags(url, id: id, source: .local(path: path)))
            }
        }
        set(read)
    }

    /// Lists songs as they are, for a mock launch and for tests.
    func set(_ songs: [Song], added dates: [String: Date] = [:]) {
        for (id, date) in dates { added[id] = date }
        self.songs = songs.sorted { (added[$0.id] ?? .distantPast) > (added[$1.id] ?? .distantPast) }
        groups = Self.groups(of: self.songs, added: added)
    }

    nonisolated static func size(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// Singles one by one, and the songs of each album folder together in track order, the newest first.
    static func groups(of songs: [Song], added: [String: Date]) -> [Group] {
        var groups: [Group] = []
        var albums: [String: [Song]] = [:]
        var order: [String] = []
        for song in songs {
            let inside = (song.source.path ?? "").split(separator: "/").dropFirst().map(String.init)
            if inside.count >= 3 {
                let folder = ([folderName] + inside.dropLast()).joined(separator: "/")
                if albums[folder] == nil { order.append(folder) }
                albums[folder, default: []].append(song)
            } else {
                order.append(song.id)
                groups.append(Group(id: song.source.path ?? song.id, title: song.title, artist: song.artist, songs: [song], isAlbum: false,
                                    added: added[song.id] ?? .distantPast))
            }
        }
        for (folder, members) in albums {
            let sorted = members.sorted { ($0.discNumber, $0.trackNumber, $0.title) < ($1.discNumber, $1.trackNumber, $1.title) }
            groups.append(Group(id: folder, title: sorted[0].album, artist: sorted[0].artist, songs: sorted, isAlbum: true,
                                added: members.compactMap { added[$0.id] }.max() ?? .distantPast))
        }
        return groups.sorted { $0.added > $1.added }
    }

    // MARK: Keep and Remove

    /// Moves the songs into the Muskey folder, where the library lists them and the folder sync carries them to the
    /// Mac: a single at the top of the folder named `Artist - Title`, as a download was named before, and the songs of
    /// an album in `Album Artist/Album/01 Title`. Their tags may have changed in the list, so the names come from them.
    func keep(_ group: Group) async {
        guard let model else { return }
        var moved: [(old: Song, path: String)] = []
        for song in group.songs {
            guard let path = song.source.path else { continue }
            let target = Self.place(of: song, album: group.isAlbum)
            if mock {
                moved.append((song, target))
                continue
            }
            let from = Library.folder.appendingPathComponent(path)
            let to = MacLink.unique(Library.folder.appendingPathComponent(target))
            do {
                try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: from, to: to)
                moved.append((song, TagRekey.relative(to) ?? target))
            } catch {
                log.error("downloads: a song couldn't be kept: \(error.localizedDescription, privacy: .public)")
            }
        }
        if mock {
            let kept = moved.map { old, path -> Song in
                var song = old
                song.id = "local:" + path
                song.source = .local(path: path)
                return song
            }
            model.library.localSongs += kept
            set(songs.filter { song in !moved.contains { $0.old.id == song.id } })
            TagRekey.carry(zip(moved, kept).map { TagRekey.Pair(old: $0.0.old, new: $0.1) }, stores: .of(model))
            return
        }
        removeEmptyFolders()
        await model.library.scanLocal()
        let pairs = moved.compactMap { old, path in model.library.song(id: "local:" + path).map { TagRekey.Pair(old: old, new: $0) } }
        TagRekey.carry(pairs, stores: .of(model))
        await reload()
        log.info("downloads: kept \(moved.count) songs")
        if model.mac?.current != nil { try? await model.mac?.sync() }
    }

    /// Moves the songs to the Trash of the Muskey folder.
    func remove(_ group: Group) async {
        if mock {
            let ids = Set(group.songs.map(\.id))
            set(songs.filter { !ids.contains($0.id) })
            return
        }
        for song in group.songs {
            guard let path = song.source.path else { continue }
            _ = try? LocalFolder.recycle(Library.folder.appendingPathComponent(path))
        }
        removeEmptyFolders()
        await reload()
    }

    /// The path that Keep gives a song inside the Muskey folder.
    static func place(of song: Song, album: Bool) -> String {
        let ext = ((song.source.path ?? "") as NSString).pathExtension.isEmpty ? "m4a" : ((song.source.path ?? "") as NSString).pathExtension
        if album {
            let folder = AlbumNames.folder(albumArtist: song.artist, album: song.album)
            return folder + "/" + AlbumNames.fileName(title: song.title, track: song.trackNumber, ext: ext)
        }
        var name = song.untagged == true || song.artist.isEmpty ? song.title : "\(song.artist) - \(song.title)"
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if name.isEmpty { name = "Song" }
        return String(name.prefix(120)) + "." + ext
    }

    /// The folders that Keep and Remove emptied.
    private func removeEmptyFolders() {
        let fm = FileManager.default
        let root = Self.root
        let folders = (fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey])?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.path.count > $1.path.count }
        for folder in folders where ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? ["x"]).allSatisfy({ $0 == ".DS_Store" }) {
            try? fm.removeItem(at: folder)
        }
    }
}
