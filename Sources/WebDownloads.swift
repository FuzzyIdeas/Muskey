import Foundation

/// The downloads that wait for Keep, for the web remote (`/api/downloads`) and for `muskey downloads`.
///
/// - `GET /api/downloads`: the waiting songs, newest first, with the values typed for them.
/// - `POST /api/downloads/keep` `{ids, all, values}`: the values (`{id: {title, artist, album, track}}`) are typed into
///   the songs, then the songs move into the library.
/// - `POST /api/downloads/remove` `{ids}`: the songs go to the Trash.
@MainActor enum WebDownloads {
    struct Item: Codable, Equatable {
        let id: String
        let title: String
        let artist: String
        let album: String
        let track: String
        /// The site that the song came from, like YouTube.
        let source: String?
        let link: String?
        /// Seconds since 1970.
        let added: Double
        /// The album that the song downloaded with, for the songs of Add Album.
        let albumTitle: String?
    }

    struct Change: Decodable {
        var ids: [String]?
        var all: Bool?
        /// The fields typed for each song, by its id and the field's name: title, artist, album, track.
        var values: [String: [String: String]]?
    }

    struct Kept: Encodable {
        struct Song: Encodable {
            let id: String
            let path: String
        }

        struct Failed: Encodable {
            let id: String
            let error: String
        }

        var kept: [Song] = []
        var failed: [Failed] = []
    }

    /// The waiting songs with the values that the Downloads list shows: the typed ones over the file's.
    static func list() async -> [Item] {
        let list = DownloadsList.shared
        let store = list.store
        store.load()
        var items: [Item] = []
        for song in store.songs {
            let row = list.table.rows.first { $0.id == song.id }
            var tags = TagEdit.Tags()
            if let row { tags = row.original } else if let read = try? await TagEdit.read(store.url(of: song)) { tags = read }
            func value(_ field: TagField) -> String { row?.value(field) ?? song.typedFields[field] ?? field.value(of: tags) }
            items.append(Item(id: song.id, title: value(.title), artist: value(.artist), album: value(.album), track: value(.track), source: song.site,
                              link: song.link, added: song.added.timeIntervalSince1970, albumTitle: song.albumTitle))
        }
        return items
    }

    /// Types the values into the songs, then keeps them, and waits until they are in the library.
    static func keep(_ change: Change) async -> Kept {
        let list = DownloadsList.shared
        let store = list.store
        store.load()
        let ids = change.all == true ? store.songs.map(\.id) : (change.ids ?? [])
        for (id, fields) in change.values ?? [:] {
            guard let song = store.song(id) else { continue }
            var typed = song.typedFields
            for (name, value) in fields {
                guard let field = TagField(rawValue: name), [.title, .artist, .album, .track].contains(field), field.accepts(value) else { continue }
                typed[field] = value
            }
            store.setTyped(id, typed)
        }
        guard let root = list.library() else {
            return Kept(failed: ids.map { Kept.Failed(id: $0, error: "No library folder") })
        }
        let result = await store.keep(ids.filter { store.song($0) != nil }, into: root)
        var kept = Kept()
        kept.kept = result.kept.map { Kept.Song(id: $0.id, path: $0.url.path) }
        kept.failed = result.failed.map { Kept.Failed(id: $0.id, error: $0.message) }
        for id in ids where store.song(id) == nil && !result.kept.contains(where: { $0.id == id }) && !result.failed.contains(where: { $0.id == id }) {
            kept.failed.append(Kept.Failed(id: id, error: "No download with the ID \(id)"))
        }
        if !result.kept.isEmpty { list.onKept(result.kept.map(\.url)) }
        return kept
    }

    static func remove(_ ids: [String]) -> [String] {
        let list = DownloadsList.shared
        let known = ids.filter { list.store.song($0) != nil }
        list.remove(known)
        return known
    }

    // MARK: Web remote

    static func answer(_ request: WebRequest, parts: [String]) async -> WebResponse {
        let reads = request.method == "GET" || request.method == "HEAD"
        let action = parts.count == 3 ? parts[2] : nil
        switch (reads, action) {
        case (true, nil):
            return json(await list())
        case (false, "keep"):
            guard let change = try? JSONDecoder().decode(Change.self, from: request.body) else { return .text("Unreadable request", status: 400) }
            return json(await keep(change))
        case (false, "remove"):
            guard let change = try? JSONDecoder().decode(Change.self, from: request.body) else { return .text("Unreadable request", status: 400) }
            return json(remove(change.ids ?? []))
        default:
            return .notFound
        }
    }

    private static func json(_ value: some Encodable) -> WebResponse {
        guard let data = try? JSONEncoder().encode(value) else { return .text("Unencodable", status: 500) }
        return WebResponse(status: 200, headers: [("Content-Type", "application/json"), ("Cache-Control", "no-store")], body: .data(data))
    }

    // MARK: Command line

    static func run(_ request: CLIRequest, _ job: CLIJob) async {
        let options = request.downloads ?? CLIDownloads()
        switch options.action {
        case "keep":
            let result = await keep(Change(ids: options.ids, all: options.all))
            let lines = result.kept.map { "Kept in \(home($0.path))" } + result.failed.map { "\($0.id): \($0.error)" }
            if result.kept.isEmpty, let first = result.failed.first { return job.fail(result.failed.count == 1 ? first.error : lines.joined(separator: "\n")) }
            job.finish(options.json ? encoded(result) : lines.joined(separator: "\n"))
        case "remove":
            let removed = remove(options.ids)
            let missing = options.ids.filter { !removed.contains($0) }
            if removed.isEmpty, let first = missing.first { return job.fail("No download with the ID \(first)") }
            job.finish((removed.map { "Removed \($0)" } + missing.map { "No download with the ID \($0)" }).joined(separator: "\n"))
        default:
            let items = await list()
            if options.json { return job.finish(encoded(items)) }
            guard !items.isEmpty else { return job.finish("No downloads waiting") }
            job.finish(table(items))
        }
    }

    /// The list as columns: ID, Title, Artist, Album, Source.
    static func table(_ items: [Item]) -> String {
        let rows = [["ID", "Title", "Artist", "Album", "Source"]] + items.map { [$0.id, $0.title, $0.artist, $0.album, $0.source ?? ""] }
        let widths = (0 ..< 5).map { column in min(rows.map { $0[column].count }.max() ?? 0, 40) }
        return rows.map { row in
            row.enumerated().map { column, text in
                let cut = text.count > 40 ? String(text.prefix(39)) + "…" : text
                return column == 4 ? cut : cut.padding(toLength: widths[column], withPad: " ", startingAt: 0)
            }.joined(separator: "  ")
        }.joined(separator: "\n")
    }

    private static func home(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private static func encoded(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }
}
