import Foundation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "tags")

/// What a save or an undo did: the new id of each song written, and why a song was left alone.
struct TagSaved: Equatable, Sendable {
    var ids: [String: String] = [:]
    var failed: [String: String] = [:]
}

/// Reads and writes the tags of songs. The iPhone's own songs are written on the iPhone, and the two-way sync carries
/// the change to the Mac; songs only on a Mac are written by that Mac while it answers.
@MainActor
protocol TagBackend: AnyObject {
    func read(_ songs: [Song]) async -> [TagRow]
    /// Writes the edits as one step of Undo for each side. `order` holds the songs in their new order after a drag,
    /// which numbers them 1…n.
    func save(_ edits: [(song: Song, change: TagEdit.Change)], order: [Song]?, album: Bool) async -> TagSaved
    /// Takes back the last save. Nil when there is nothing to take back.
    func undo() async -> TagSaved?
    var canUndo: Bool { get }
    func suggestions(for song: Song, tags: TagEdit.Tags) async -> [TagSuggest.Suggestion]
    /// The song's file on the iPhone, nil for a song of the Mac.
    func file(of song: Song) -> URL?
    /// The different covers that the songs' files carry, in the order of the songs.
    func covers(of songs: [Song]) async -> [CoverPrint.Group]
    /// The suggestions with the language model's added, which come a second or so after the others.
    func addingModel(_ found: [TagSuggest.Suggestion], for song: Song, tags: TagEdit.Tags) async -> [TagSuggest.Suggestion]
    /// The song's tags can be written now: an iPhone song, or a song of the Mac in use while it answers.
    func reachable(_ song: Song) -> Bool
    /// The song with this id after a save, from the library.
    func song(id: String) -> Song?
    /// The song is the only one of its album in the library, so the editor offers Single, Live and Album for it.
    func alone(_ song: Song) -> Bool
}

@MainActor
enum TagBackends {
    static func make(_ model: AppModel) -> TagBackend {
        ProcessInfo.processInfo.arguments.contains("--mock") ? MockTagBackend(model: model) : LiveTagBackend(model: model)
    }

    /// The tags that a song shows when its file can't be read, for a dimmed row.
    static func shown(_ song: Song) -> TagEdit.Tags {
        var tags = TagEdit.Tags()
        tags.title = song.title
        tags.artist = song.artist
        tags.album = song.album
        tags.track = song.trackNumber > 0 ? song.trackNumber : nil
        tags.duration = song.duration
        tags.shelf = song.shelfMark
        tags.albumCover = song.albumCover
        tags.shelfCover = song.shelfCover
        tags.albumPicture = song.albumPicture
        return tags
    }

    static let unreachable = "Not reachable"
}

/// The Mac's answers of `/api/tags`.
enum TagWire {
    struct Tags: Decodable {
        struct Song: Decodable {
            let id: String
            let tags: TagEdit.Tags?
            let error: String?
        }

        let songs: [Song]
        let canUndo: Bool
        /// The Mac keeps the picks of Singles and Live, and pictures of an album. An older one ignores them.
        var pictures: Bool?
    }

    struct Result: Decodable {
        struct Done: Decodable {
            let id: String
            let newID: String
        }

        struct Failed: Decodable {
            let id: String
            let error: String
        }

        let done: [Done]
        let failed: [Failed]
        let canUndo: Bool
    }

    /// A song that carries a cover, and every song that carries the same picture.
    struct Cover: Decodable {
        let id: String
        let songs: [String]
    }

    struct Suggestion: Decodable {
        let source: String
        let set: TagEdit.Change
        let cover: String?
        let score: Double?
    }

    /// A change as the JSON that the Mac takes, with a cover as base64.
    static func json(_ change: TagEdit.Change) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(change), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }
}

// MARK: Live

@MainActor
final class LiveTagBackend: TagBackend {
    private weak var model: AppModel?
    /// Each save made one step on each side that it wrote: the iPhone's, and the Mac's with the number of its steps.
    private enum Side {
        case phone
        case mac(String, steps: Int)
    }

    private var steps: [[Side]] = []
    /// The Mac that gave the tags takes the changes that `TagWire.Tags.pictures` names.
    private var macTakesPictures = false

    init(model: AppModel) {
        self.model = model
    }

    var canUndo: Bool { !steps.isEmpty }

    private var link: MacLink? { model?.mac as? MacLink }

    func song(id: String) -> Song? { model?.library.song(id: id) }

    func alone(_ song: Song) -> Bool { model?.library.aloneIDs.contains(song.id) ?? false }

    func reachable(_ song: Song) -> Bool {
        guard !song.isLocal else { return true }
        guard let model, let macID = song.macID, macID == model.mac?.current?.id else { return false }
        return model.macAnswers(macID)
    }

    private func file(_ song: Song) -> URL? {
        guard song.isLocal, let path = song.source.path else { return nil }
        return Library.folder.appendingPathComponent(path)
    }

    func read(_ songs: [Song]) async -> [TagRow] {
        var rows: [String: TagRow] = [:]
        for song in songs where song.isLocal {
            guard let url = file(song) else { continue }
            do {
                let tags = try await TagEdit.read(url)
                let refused = TagEdit.writable.contains(tags.format) ? TagEdit.Failure.protected : TagEdit.Failure.format(tags.format.uppercased())
                rows[song.id] = TagRow(id: song.id, tags: tags, error: tags.editable ? nil : refused.message)
            } catch {
                rows[song.id] = TagRow(id: song.id, tags: TagBackends.shown(song), error: (error as? TagEdit.Failure)?.message ?? "Tags can't be read")
            }
        }
        let fromMac = songs.filter { !$0.isLocal && reachable($0) }
        if let link, let macID = fromMac.first?.macID, let mac = link.mac(id: macID) {
            var songOf: [String: String] = [:]
            for song in fromMac { if let entry = await link.entry(of: song) { songOf[entry.id] = song.id } }
            if !songOf.isEmpty {
                do {
                    let answer: TagWire.Tags = try await link.get("/api/tags", query: [URLQueryItem(name: "songs", value: songOf.keys.joined(separator: ","))],
                                                                  mac: mac)
                    macTakesPictures = answer.pictures == true
                    for item in answer.songs {
                        guard let id = songOf[item.id], let song = songs.first(where: { $0.id == id }) else { continue }
                        rows[id] = TagRow(id: id, tags: item.tags ?? TagBackends.shown(song), error: item.error)
                    }
                } catch {
                    log.error("tags: the Mac's tags couldn't be read: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        return songs.map { song in
            rows[song.id] ?? TagRow(id: song.id, tags: TagBackends.shown(song), error: reachable(song) ? "Tags can't be read" : TagBackends.unreachable)
        }
    }

    /// The iPhone reads its own files. The Mac compares the covers of its songs and gives one picture for each. An older
    /// Mac doesn't know the request, and its songs then offer no covers.
    func covers(of songs: [Song]) async -> [CoverPrint.Group] {
        let local = songs.filter(\.isLocal).compactMap { song in file(song).map { (song.id, $0) } }
        var found = await Task.detached(priority: .userInitiated) {
            await CoverPrint.groups(local) { await ArtworkStore.embeddedData(in: $0) }
        }.value
        let fromMac = songs.filter { !$0.isLocal && reachable($0) }
        if let link, let macID = fromMac.first?.macID, let mac = link.mac(id: macID) {
            var songOf: [String: String] = [:], entries: [String] = []
            for song in fromMac {
                guard let entry = await link.entry(of: song) else { continue }
                songOf[entry.id] = song.id
                entries.append(entry.id)
            }
            let groups: [TagWire.Cover] = await (try? link.get("/api/tags/covers", query: [URLQueryItem(name: "songs", value: entries.joined(separator: ","))],
                                                               mac: mac, timeout: 60)) ?? []
            for group in groups {
                guard !Task.isCancelled, let data = try? await link.songCover(entry: group.id, mac: mac) else { continue }
                found.append(CoverPrint.Group(ids: group.songs.compactMap { songOf[$0] }, data: data))
            }
        }
        return await CoverPrint.merged(found, order: songs.map(\.id))
    }

    func save(_ edits: [(song: Song, change: TagEdit.Change)], order: [Song]?, album: Bool) async -> TagSaved {
        var saved = TagSaved()
        var sides: [Side] = []
        let phone = edits.filter { $0.song.isLocal }
        if !phone.isEmpty {
            let result = await TagEdit.apply(phone.compactMap { edit in file(edit.song).map { TagEdit.Edit(url: $0, change: edit.change) } })
            absorb(result, into: &saved)
            if !result.done.isEmpty { sides.append(.phone) }
            await TagRekey.pending?.value
            if !result.done.isEmpty { syncSoon(result.done) }
        }
        let macEdits = edits.filter { !$0.song.isLocal }
        let macOrder = (order ?? []).filter { !$0.isLocal }
        if !macEdits.isEmpty || macOrder.count > 1 {
            let count = await saveOnMac(macEdits, order: macOrder.count > 1 ? macOrder : nil, album: album, into: &saved)
            if count > 0, let macID = (macEdits.first?.song ?? macOrder.first)?.macID { sides.append(.mac(macID, steps: count)) }
        }
        if !sides.isEmpty { steps.append(sides) }
        if steps.count > 30 { steps.removeFirst() }
        return saved
    }

    func undo() async -> TagSaved? {
        guard let sides = steps.popLast() else { return nil }
        var saved = TagSaved()
        for side in sides.reversed() {
            switch side {
            case .phone:
                guard let result = await TagEdit.undo() else { continue }
                absorb(result, into: &saved)
                await TagRekey.pending?.value
                syncSoon(result.done)
            case let .mac(macID, count):
                guard let link, let mac = link.mac(id: macID) else { continue }
                var moves: [(from: String, to: String)] = []
                for _ in 0 ..< count {
                    guard let answer: TagWire.Result = try? await link.post("/api/tags/undo", [:], mac: mac, asks: true) else { break }
                    for done in answer.done { moves.append((done.id, done.newID)) }
                }
                await followMac(macID, entries: moves, into: &saved)
            }
        }
        return saved
    }

    func file(of song: Song) -> URL? { file(song) }

    /// A song of the Mac gets the model's suggestion in the Mac's answer.
    func addingModel(_ found: [TagSuggest.Suggestion], for song: Song, tags: TagEdit.Tags) async -> [TagSuggest.Suggestion] {
        guard let url = file(song) else { return found }
        return await TagSuggest.addingModel(found, for: url, tags: tags, page: nil)
    }

    func suggestions(for song: Song, tags: TagEdit.Tags) async -> [TagSuggest.Suggestion] {
        if let url = file(song) {
            return await TagSuggest.suggest(for: url, tags: tags, online: UserDefaults.standard.bool(forKey: OnlineLinks.allowedKey))
        }
        guard reachable(song), let link, let mac = link.mac(id: song.macID), let entry = await link.entry(of: song) else { return [] }
        let found: [TagWire.Suggestion]? = try? await link.get("/api/tags/suggest", query: [URLQueryItem(name: "song", value: entry.id)], mac: mac)
        return (found ?? []).compactMap { item in
            guard let source = TagSuggest.Suggestion.Source(rawValue: item.source) else { return nil }
            return TagSuggest.Suggestion(source: source, change: item.set, cover: item.cover.flatMap(URL.init(string:)), score: item.score)
        }
    }

    // MARK: iPhone

    private func absorb(_ result: TagEdit.Result, into saved: inout TagSaved) {
        for done in result.done {
            guard let from = TagRekey.relative(done.from), let to = TagRekey.relative(done.to) else { continue }
            saved.ids["local:" + from] = "local:" + to
        }
        for failed in result.failed {
            guard let path = TagRekey.relative(failed.url) else { continue }
            saved.failed["local:" + path] = failed.failure.message
        }
    }

    /// The Mac lists the iPhone's songs of its Synced folder by their old names and hashes until the next sync, which
    /// would show each edited song twice: its listing follows the edit at once, and a sync runs while it answers.
    private func syncSoon(_ done: [TagEdit.Done]) {
        guard let model, let link, let mac = link.current else { return }
        link.followPhoneEdits(done.compactMap { change in
            guard let from = TagRekey.relative(change.from), let to = TagRekey.relative(change.to) else { return nil }
            return (from, to, change.newHash, Int64((try? change.to.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0))
        }, mac: mac.id)
        model.library.macSongs = link.listedSongs()
        guard model.macAnswers(mac.id) else { return }
        Task { @MainActor in
            try? await link.sync()
            await link.refreshSongs()
        }
    }

    // MARK: Mac

    /// Writes the edits of Mac songs and their new order in one request. Gives the number of steps that the Mac's
    /// Undo now holds for this save.
    private func saveOnMac(_ edits: [(song: Song, change: TagEdit.Change)], order: [Song]?, album: Bool, into saved: inout TagSaved) async -> Int {
        let songs = edits.map(\.song) + (order ?? [])
        guard let link, let macID = songs.first?.macID, let mac = link.mac(id: macID) else {
            for song in songs { saved.failed[song.id] = TagBackends.unreachable }
            return 0
        }
        var entryOf: [String: String] = [:]
        for song in songs where entryOf[song.id] == nil {
            guard reachable(song), let entry = await link.entry(of: song) else {
                saved.failed[song.id] = TagBackends.unreachable
                continue
            }
            entryOf[song.id] = entry.id
        }
        // One request for the whole save, a change for each set of songs and the new order, so it is one step of the
        // Mac's Undo. The order numbers the tracks, so the changes leave them out.
        var groups: [(change: TagEdit.Change, ids: [String])] = []
        for edit in edits {
            var change = edit.change
            if order != nil {
                change.track = nil
                change.trackCount = nil
            }
            if !macTakesPictures, change.shelfCover == true || change.albumPicture?.isEmpty == false {
                saved.failed[edit.song.id] = "This cover needs a newer Muskey on the Mac"
                change.shelfCover = nil
                change.albumPicture = nil
            }
            guard !change.isEmpty, let entry = entryOf[edit.song.id] else { continue }
            if let i = groups.firstIndex(where: { $0.change == change }) { groups[i].ids.append(entry) } else { groups.append((change, [entry])) }
        }
        var body: [String: Any] = ["edits": groups.map { ["songs": $0.ids, "set": TagWire.json($0.change), "album": album] as [String: Any] }]
        if let order { body["order"] = order.compactMap { entryOf[$0.id] } }
        var moves: [(from: String, to: String)] = []
        var count = 0
        if !groups.isEmpty || order != nil {
            do {
                let answer: TagWire.Result = try await link.post("/api/tags", body, mac: mac, asks: true)
                moves = answer.done.map { ($0.id, $0.newID) }
                for failed in answer.failed {
                    if let song = entryOf.first(where: { $0.value == failed.id })?.key { saved.failed[song] = failed.error }
                }
                if !answer.done.isEmpty { count = 1 }
            } catch {
                log.error("tags: the Mac didn't take an edit: \(error.localizedDescription, privacy: .public)")
                for song in songs where entryOf[song.id] != nil { saved.failed[song.id] = (error as? MacLink.Failure).map { "\($0)" } ?? "Tags couldn't be written" }
            }
        }
        await followMac(macID, entries: moves, into: &saved)
        return count
    }

    /// Moves joined end to end: A to B and then B to C is A to C.
    static func chained(_ moves: [(from: String, to: String)]) -> [(from: String, to: String)] {
        var first: [String: String] = [:]
        var order: [String] = []
        var last: [String: String] = [:]
        for (from, to) in moves {
            let start = first[from] ?? from
            if last[start] == nil { order.append(start) }
            last[start] = to
            first[to] = start
        }
        return order.compactMap { start in last[start].map { (start, $0) } }
    }

    /// After the Mac wrote or moved its songs: its list is read again, and what the iPhone keeps by the old songs is
    /// carried to the new ones.
    private func followMac(_ macID: String, entries moves: [(from: String, to: String)], into saved: inout TagSaved) async {
        guard let model, let link else { return }
        // The paths before the edit come from the list that the iPhone has now, the new ones from the Mac's new list. A
        // song that two requests moved, a new order and then new tags, goes from its first id to its last.
        var olds: [(Song, String)] = []
        for (from, to) in Self.chained(moves) {
            guard let path = link.listedPath(ofEntry: from, mac: macID), let song = model.library.song(id: "mac:\(macID):\(path)") else { continue }
            olds.append((song, to))
        }
        await link.refreshSongs()
        var pairs: [TagRekey.Pair] = []
        for (old, entry) in olds {
            guard let path = link.listedPath(ofEntry: entry, mac: macID) else { continue }
            let id = "mac:\(macID):\(path)"
            saved.ids[old.id] = id
            if let new = model.library.song(id: id) { pairs.append(TagRekey.Pair(old: old, new: new)) }
        }
        TagRekey.carry(pairs, stores: .of(model))
        model.coverEdits += 1
    }
}

// MARK: Mock

/// Tags of the mock songs, written into the songs of the library, for UI tests (`--mock`).
@MainActor
final class MockTagBackend: TagBackend {
    private weak var model: AppModel?
    private var steps: [[Song]] = []

    init(model: AppModel) {
        self.model = model
    }

    var canUndo: Bool { !steps.isEmpty }

    func song(id: String) -> Song? { model?.library.song(id: id) }

    func alone(_ song: Song) -> Bool { model?.library.aloneIDs.contains(song.id) ?? false }

    func reachable(_ song: Song) -> Bool {
        song.isLocal || model?.macAnswers(song.macID) == true
    }

    func read(_ songs: [Song]) async -> [TagRow] {
        songs.map { song in
            var tags = TagBackends.shown(song)
            tags.editable = reachable(song)
            tags.format = "m4a"
            return TagRow(id: song.id, tags: tags, error: reachable(song) ? nil : TagBackends.unreachable)
        }
    }

    func save(_ edits: [(song: Song, change: TagEdit.Change)], order: [Song]?, album: Bool) async -> TagSaved {
        guard let model else { return TagSaved() }
        var saved = TagSaved()
        var before: [Song] = []
        var changes = edits
        for (n, song) in (order ?? []).enumerated() where !changes.contains(where: { $0.song.id == song.id }) {
            changes.append((song, TagEdit.Change(track: n + 1, trackCount: order?.count)))
        }
        for (song, change) in changes {
            guard reachable(song), let current = self.song(id: song.id) else {
                saved.failed[song.id] = TagBackends.unreachable
                continue
            }
            let change = change.markingOnce(TagBackends.shown(current))
            before.append(current)
            var new = current
            if let title = change.title { new.title = title }
            if let artist = change.artist { new.artist = artist }
            if let album = change.album { new.album = album }
            if let track = change.track { new.trackNumber = track }
            if let shelf = change.shelf { new.shelfMark = AlbumShelfMark(text: shelf) }
            if let albumCover = change.albumCover { new.albumCover = albumCover ? true : nil }
            if let shelfCover = change.shelfCover { new.shelfCover = shelfCover ? true : nil }
            if let picture = change.albumPicture {
                new.albumPicture = TagEdit.pictureName(picture)
                if let name = new.albumPicture { MockCovers.pictures[name] = picture }
            }
            write(new)
            saved.ids[song.id] = song.id
        }
        if !before.isEmpty { steps.append(before) }
        return saved
    }

    func undo() async -> TagSaved? {
        guard let songs = steps.popLast() else { return nil }
        for song in songs { write(song) }
        return TagSaved(ids: Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0.id) }))
    }

    private func write(_ song: Song) {
        guard let model else { return }
        if let i = model.library.localSongs.firstIndex(where: { $0.id == song.id }) { model.library.localSongs[i] = song }
        if let i = model.library.macSongs.firstIndex(where: { $0.id == song.id }) { model.library.macSongs[i] = song }
        if model.player.song?.id == song.id, let old = model.player.song { model.player.retagged(from: old, to: song) }
    }

    func addingModel(_ found: [TagSuggest.Suggestion], for song: Song, tags: TagEdit.Tags) async -> [TagSuggest.Suggestion] {
        found
    }

    func file(of song: Song) -> URL? { nil }

    /// With `--mock-song-covers`, every third song of an album carries a cover of its own.
    func covers(of songs: [Song]) async -> [CoverPrint.Group] {
        guard MockCovers.perSong else { return [] }
        return await CoverPrint.groups(songs.map { ($0.id, $0) }) { MockCovers.data(of: $0) }
    }

    func suggestions(for song: Song, tags: TagEdit.Tags) async -> [TagSuggest.Suggestion] {
        var found: [TagSuggest.Suggestion] = []
        if let dash = song.title.range(of: " - ") {
            found.append(TagSuggest.Suggestion(source: .fileName, change: TagEdit.Change(title: String(song.title[dash.upperBound...]),
                                                                                         artist: String(song.title[..<dash.lowerBound]))))
        }
        // A filled field with another value (Title, Album), an empty one (Year) and one that already agrees
        // (Artist), so the shots show each look of a suggestion. The web page gives a second year, for the split pill,
        // and the album as it is, for the checkmark in the menu.
        found.append(TagSuggest.Suggestion(source: .noiseblend, change: TagEdit.Change(title: "\(song.title) (2019 Remaster)", artist: song.artist,
                                                                                       album: "\(song.album) (Deluxe Edition)", year: "2019"),
                                           score: 0.9))
        found.append(TagSuggest.Suggestion(source: .page, change: TagEdit.Change(album: song.album, year: "2018-03-01")))
        return found
    }
}

// MARK: Editor

/// One of the different covers that the songs of an album carry.
struct AlbumCover: Identifiable, Equatable {
    /// The song that gets the mark when this cover is picked, by `Song.id`.
    let id: String
    /// Every song with this picture.
    let songs: [Song]
    let image: UIImage

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.songs == b.songs }
}

/// The edits of one Edit sheet or one iPad table: the songs, their rows, and the song that the sheet shows.
@MainActor @Observable
final class TagEditor: Identifiable {
    enum Mode: Equatable {
        /// One song at a time, with ↑ and ↓ moving through the list that it was opened from.
        case song
        /// An album: its shared fields first, and its songs under them.
        case album(title: String)
    }

    let id = UUID()
    let mode: Mode
    /// The songs of Singles or Live, which come from several albums: a new order never numbers them.
    let shelf: AlbumShelf?
    private(set) var songs: [Song]
    var draft = TagDraft()
    /// The row that the sheet of one song shows.
    var current = 0
    private(set) var loading = true
    private(set) var saving = false
    /// A save went through, so Undo shows in the sheet.
    private(set) var canUndo = false
    private(set) var suggestions: [TagSuggest.Suggestion] = []
    /// The suggested cover that Use took, which the sheet no longer offers.
    private var usedCover: URL?
    /// The different covers of an album's songs, once they were read. The sheet offers them when there are several.
    private(set) var covers: [AlbumCover] = []
    @ObservationIgnored private var readingCovers: Task<Void, Never>?
    @ObservationIgnored let backend: TagBackend
    @ObservationIgnored private var suggesting: Task<Void, Never>?

    init(songs: [Song], mode: Mode, start: Song? = nil, shelf: AlbumShelf? = nil, backend: TagBackend) {
        self.songs = songs
        self.mode = mode
        self.shelf = shelf
        self.backend = backend
        current = start.flatMap { song in songs.firstIndex { $0.id == song.id } } ?? 0
        canUndo = backend.canUndo
    }

    /// The Edit sheet of one song, with the songs around it in its list for ↑ and ↓.
    static func song(_ song: Song, in list: [Song], shelf: AlbumShelf? = nil, backend: TagBackend) -> TagEditor {
        let index = list.firstIndex { $0.id == song.id }
        var around = [song]
        if let index {
            let low = max(0, index - 25), high = min(list.count, index + 26)
            around = Array(list[low ..< high])
        }
        return TagEditor(songs: around, mode: .song, start: song, shelf: shelf, backend: backend)
    }

    static func album(_ album: Album, backend: TagBackend) -> TagEditor {
        TagEditor(songs: album.songs, mode: .album(title: album.title), shelf: album.shelf, backend: backend)
    }

    var isAlbum: Bool { mode != .song }

    /// The songs of `ids` (every song for nil) are the songs of one playlist, whose Release menu shows Playlist. The
    /// library's links decide it, as they decide which albums are playlists, since a file that can't be read has none.
    func isPlaylist(_ ids: Set<String>? = nil) -> Bool {
        guard shelf == nil else { return false }
        let picked = ids.map { ids in songs.filter { ids.contains($0.id) } } ?? songs
        return PlaylistSongs.arePlaylist(picked.map(\.albumSourceLink))
    }
    /// Rows can be dragged into a new order, which numbers them 1…n.
    var reorders: Bool { shelf == nil }
    var row: TagRow? { draft.rows.indices.contains(current) ? draft.rows[current] : nil }
    var currentSong: Song? { row.flatMap { row in songs.first { $0.id == row.id } } }
    var changed: Bool { draft.changed || draft.reordered }

    /// The rows of `ids` that Single, Live and Album go into, when each of them is the only song of its album and its
    /// file can keep the mark. Empty otherwise, and Singles and Live as the album are offered instead.
    func releaseRows(_ ids: Set<String>) -> Set<String> {
        let picked = draft.rows.filter { ids.contains($0.id) }
        guard !picked.isEmpty, picked.allSatisfy({ row in
            row.editable && row.markable && songs.first { $0.id == row.id }.map(backend.alone) == true
        }) else { return [] }
        return Set(picked.map(\.id))
    }

    func load() async {
        loading = true
        draft = TagDraft(rows: await read())
        loading = false
        suggest()
        readCovers()
    }

    private func read() async -> [TagRow] {
        let rows = await backend.read(songs)
        return isAlbum && shelf != nil ? rows.map { $0.onAShelf() } : rows
    }

    private func readCovers() {
        readingCovers?.cancel()
        guard isAlbum, songs.count > 1 || shelf != nil else { return }
        readingCovers = Task { @MainActor in
            let groups = await backend.covers(of: songs)
            guard !Task.isCancelled else { return }
            var found: [AlbumCover] = []
            for group in groups {
                // The mark goes into a song's file, so a cover that only sits in files that can't be written isn't offered.
                guard let mark = group.ids.first(where: { id in draft.rows.first { $0.id == id }?.editable == true }),
                      let image = await Task.detached(priority: .userInitiated, operation: { ArtworkStore.prepared(group.data) }).value
                else { continue }
                found.append(AlbumCover(id: mark, songs: songs.filter { group.ids.contains($0.id) }, image: image))
            }
            guard !Task.isCancelled else { return }
            covers = found
        }
    }

    /// The cover that the album shows with the edits so far, among several: the picked one, else the first. A shelf with
    /// no pick shows its first song's, which may have none.
    var albumCover: AlbumCover? {
        guard covers.count > 1 else { return nil }
        let picked = draft.rows.first(where: \.albumCover)?.id ?? (shelf == nil ? nil : songs.first?.id)
        return covers.first { cover in cover.songs.contains { $0.id == picked } } ?? (shelf == nil ? covers.first : nil)
    }

    /// The album shows this cover from the next save on.
    func pickCover(_ cover: AlbumCover) { draft.pickCover(of: cover.id) }

    /// The song whose cover the album or the shelf shows now, before the edits.
    var coverSong: Song? {
        let id = shelf.flatMap { shelf in songs.first.map { AlbumShelves.id(artist: $0.albumOwner, shelf: shelf) } }
        let song = Album.pickedCover(among: songs, shelf: id) ?? songs.first
        // One song shows its own cover, and several show their album's.
        return songs.count > 1 ? song?.withAlbumCover : song
    }

    /// The album or the shelf shows a picture of its own, with the edits so far.
    var hasPicture: Bool { draft.rows.contains(where: \.hasPicture) }

    /// A new image becomes the picture of the album or the shelf, and its songs keep their covers: for Singles and Live,
    /// whose songs each have the cover of the single they came from, and for an album whose songs carry several covers.
    private var takesPicture: Bool { shelf != nil || covers.count > 1 || hasPicture }

    /// The picker has something to offer: another cover, or the songs' only one in place of the picture.
    var picksCover: Bool { covers.count > 1 || !covers.isEmpty && hasPicture }

    /// The new image that isn't saved yet, or empty data when no cover is left to show.
    var pendingCover: Data? {
        if let picture = draft.rows.compactMap(\.picture).first(where: { !$0.isEmpty }) { return picture }
        if removesPicture, covers.isEmpty { return Data() }
        return draft.rows.first?.cover
    }

    /// The cover picked among those of the songs, for the tile. Nil while a picture of the album's own shows.
    var pickedCover: UIImage? {
        if hasPicture { return nil }
        return (albumCover ?? (removesPicture ? covers.first : nil))?.image
    }

    private var removesPicture: Bool { !hasPicture && draft.rows.contains { $0.picture?.isEmpty == true } }

    /// The songs' covers can be removed, or the picture over them. The covers of a shelf belong to its songs.
    var removesCover: Bool { hasPicture || !takesPicture }

    /// A new image for the album or the shelf, or empty data to remove it.
    func setCover(_ jpeg: Data) {
        if takesPicture { draft.setPicture(jpeg) } else { draft.setCover(jpeg) }
    }

    func move(by offset: Int) {
        let next = current + offset
        guard draft.rows.indices.contains(next) else { return }
        current = next
        suggest()
    }

    /// The suggestions of TagSuggest for the song that the sheet shows, or for the album's first song.
    func suggest() {
        suggesting?.cancel()
        suggestions = []
        usedCover = nil
        // A suggestion for a shelf would write the album of its first single into every song of Singles or Live.
        guard !(isAlbum && shelf != nil) else { return }
        guard let row = isAlbum ? draft.rows.first(where: \.editable) : row, row.editable, let song = songs.first(where: { $0.id == row.id }) else { return }
        let tags = row.tags
        suggesting = Task { @MainActor in
            let found = await backend.suggestions(for: song, tags: tags)
            guard !Task.isCancelled else { return }
            let fields = isAlbum ? TagField.albumSuggested : TagField.allCases
            let offered = { (found: [TagSuggest.Suggestion]) in
                found.filter { suggestion in
                    return fields.contains { field in field.text(in: suggestion.change).map { $0 != row[field] } ?? false }
                }
            }
            suggestions = offered(found)
            // The language model's names come a second or so after the others.
            let modelled = await backend.addingModel(found, for: song, tags: tags)
            guard !Task.isCancelled, modelled != found else { return }
            suggestions = offered(modelled)
        }
    }

    /// The suggested value of a field, shown dimmed in the field: the value of the surest suggestion that has one
    /// (Noiseblend, then the web page, then the file name), unless the field already holds it. An album's fields
    /// compare with the value that every song shares.
    func suggested(_ field: TagField, row: TagRow? = nil) -> (text: String, source: TagSuggest.Suggestion.Source)? {
        guard (isAlbum ? TagField.albumSuggested : TagField.allCases).contains(field), isAlbum || row?.editable == true else { return nil }
        guard let suggestion = TagSuggest.surest(suggestions, having: { field.text(in: $0)?.trimmed.isEmpty == false }),
              let text = field.text(in: suggestion.change)?.trimmed
        else { return nil }
        let current = isAlbum ? draft.shared(field) : row?[field]
        return text == current?.trimmed ? nil : (text, suggestion.source)
    }

    /// Every value that the suggestions give a field, surest source first, for the menu of suggested values. An album
    /// gets the album-wide fields only.
    func alternatives(_ field: TagField, row: TagRow? = nil) -> [TagSuggest.Alternative] {
        guard (isAlbum ? TagField.albumSuggested : TagField.allCases).contains(field), isAlbum || row?.editable == true else { return [] }
        return TagSuggest.alternatives(suggestions) { field.text(in: $0) }
    }

    /// Writes a value picked from the menu of suggested values, as one step of Undo: into the song, or into every song
    /// of an album.
    func pick(_ text: String, field: TagField, row: TagRow? = nil) {
        if isAlbum {
            draft.setAll(field, text)
        } else if let row {
            draft.set(text, row: row.id, field: field)
        }
    }

    /// Writes the suggested value into its field, as one step of Undo. Nothing is written to the file until Save.
    func use(_ field: TagField, row: TagRow? = nil) {
        guard let (text, _) = suggested(field, row: row) else { return }
        if isAlbum {
            draft.setAll(field, text)
        } else if let row {
            draft.set(text, row: row.id, field: field)
        }
    }

    /// The cover of the first suggestion that has one, until it is used.
    var suggestedCover: URL? {
        guard let url = TagSuggest.surest(suggestions, having: { _ in true }, cover: true)?.cover, url != usedCover else { return nil }
        return url
    }

    /// Downloads the suggested cover into the songs that the sheet edits.
    func useCover() {
        guard let url = suggestedCover else { return }
        usedCover = url
        let rows = isAlbum ? nil : row.map { [$0.id] }
        Task { @MainActor in
            guard let (data, _) = try? await URLSession.shared.data(from: url), let jpeg = TagEdit.cover(from: data) else {
                usedCover = nil
                return
            }
            if isAlbum { setCover(jpeg) } else { draft.setCover(jpeg, rows: rows) }
        }
    }

    /// Writes every changed row, as one step of Undo.
    /// A save finished and nothing was typed since, for the Saved label of the Save button.
    var savedNow: Bool { justSaved && !changed }
    private var justSaved = false
    /// The fields that the language model cleans up now, by row id.
    private(set) var cleaning: Set<TagCell> = []
    var canClean: Bool { TagSuggest.canClean }

    /// The fields that the toolbar's magic button cleans up: the titles of an album's songs, or a song's title and artist.
    var cleanedFields: [TagField] { isAlbum ? [.title] : [.title, .artist] }

    /// Cleans up `fields` of the rows with the language model, from the title and the artist that each row holds. Every
    /// row is asked about at once, so a whole album is cleaned up in the few calls of an album add. The rows that the
    /// model answers for change in one step that Undo takes back, and each changed field keeps its text from before,
    /// which the sheet shows under it with a button that puts it back.
    func clean(_ fields: [TagField], rows ids: [String]) async {
        let ids = ids.filter { id in draft.rows.contains { $0.id == id && $0.editable } }
        let cells = ids.flatMap { id in fields.map { TagCell(row: id, field: $0) } }.filter { !cleaning.contains($0) }
        guard !cells.isEmpty else { return }
        cleaning.formUnion(cells)
        defer { cleaning.subtract(cells) }
        let asked = Set(cells.map(\.row)).sorted(by: { a, b in (draft.index(of: a) ?? 0) < (draft.index(of: b) ?? 0) }).compactMap { id in
            draft.rows.first(where: { $0.id == id }).map { row in
                (id: id, typed: TagSuggest.Typed(title: row[.title], artist: row[.artist], file: songs.first(where: { $0.id == id }).flatMap { backend.file(of: $0) }))
            }
        }
        let answers = await TagSuggest.cleaned(asked.map(\.typed))
        var values: [(row: String, field: TagField, text: String)] = []
        for (song, names) in zip(asked, answers) {
            guard let names else { continue }
            for field in fields where cells.contains(TagCell(row: song.id, field: field)) {
                let text = field == .title ? names.title : names.artist
                if let text, !text.isEmpty { values.append((song.id, field, text)) }
            }
        }
        let before = draft.rows
        draft.clean(values)
        Haptics.tap()
        let changed = zip(before, draft.rows).filter { $0 != $1 }.count
        log.info("tags: a cleanup of \(asked.count, privacy: .public) songs changed \(changed, privacy: .public)")
    }

    /// The text that a cleanup replaced in a field, while the field holds other text.
    func cleanedOriginal(_ field: TagField, row id: String) -> String? {
        draft.cleanedOriginal(TagCell(row: id, field: field))
    }

    /// Puts back the text that a cleanup replaced in a field.
    func restoreCleaned(_ field: TagField, row id: String) {
        draft.restoreCleaned(TagCell(row: id, field: field))
        Haptics.tick()
    }

    func save() async {
        guard changed, !saving else { return }
        let edits = draft.edits.compactMap { edit in songs.first { $0.id == edit.id }.map { (song: $0, change: edit.change) } }
        let order = draft.reordered ? draft.rows.compactMap { row in songs.first { $0.id == row.id } } : nil
        saving = true
        let result = await backend.save(edits, order: order, album: isAlbum)
        await reload(after: result)
        saving = false
        justSaved = result.failed.isEmpty
        Haptics.tap()
    }

    /// Takes back the edits since the last save, and the last save when there are none.
    func undo() async {
        if draft.canUndo {
            draft.undo()
            return
        }
        guard !saving, let result = await backend.undo() else { return }
        justSaved = false
        saving = true
        await reload(after: result)
        saving = false
    }

    private func reload(after result: TagSaved) async {
        songs = songs.map { song in result.ids[song.id].flatMap(backend.song(id:)) ?? backend.song(id: song.id) ?? song }
        var rows = await read()
        for i in rows.indices {
            let old = result.ids.first { $0.value == rows[i].id }?.key ?? rows[i].id
            if let failure = result.failed[old] ?? result.failed[rows[i].id] { rows[i].error = failure }
        }
        draft.saved(rows)
        canUndo = backend.canUndo
        suggest()
        readCovers()
    }
}
