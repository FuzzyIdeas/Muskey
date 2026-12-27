import Foundation

/// The RSS feed of a YouTube playlist, which a synced playlist album is checked against. The feed lists the first 15
/// videos of the playlist in the playlist's order, and YouTube caches it for 15 minutes, so a check is a small
/// download. A song added at the end of a longer playlist isn't in the feed, so every playlist is also listed in full
/// now and then (`listingDue`).
enum PlaylistFeed {
    /// How many videos the feed lists at most.
    static let limit = 15
    /// How often a synced playlist is listed in full, in seconds.
    static let listEvery: Double = 6 * 3600

    /// The playlist wasn't listed in full for `listEvery`. That holds for a short playlist too: an unavailable video
    /// takes a place in the feed without being in it, so the number of songs doesn't tell whether the feed reaches the
    /// playlist's end, where new songs are added.
    static func listingDue(listed: Double?, now: Date = Date()) -> Bool {
        now.timeIntervalSince1970 - (listed ?? 0) >= listEvery
    }

    struct Entry: Equatable, Sendable {
        var id: String
        var title: String
        var author: String?
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// The id of a playlist that can be synced: a YouTube or YouTube Music playlist that isn't an album of YouTube
    /// Music (whose songs don't change), a Mix, Liked or Watch Later.
    static func playlistID(of link: String) -> String? {
        guard AlbumNames.kind(of: link) == .youtubePlaylist else { return nil }
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = text.contains("://") ? text : "https://" + text
        guard let list = URLComponents(string: full)?.queryItems?.first(where: { $0.name == "list" })?.value,
              list.range(of: "^[A-Za-z0-9_-]{10,64}$", options: .regularExpression) != nil
        else { return nil }
        return list
    }

    /// The id of the video of a YouTube or YouTube Music page: `v` of a watch page, the path of a `youtu.be` link or of
    /// a Shorts page.
    static func videoID(of link: String?) -> String? {
        guard let link, let components = URLComponents(string: link.contains("://") ? link : "https://" + link) else { return nil }
        let host = (components.host ?? "").lowercased()
        var id: String?
        if host.hasSuffix("youtu.be") {
            id = components.path.split(separator: "/").first.map(String.init)
        } else if host.hasSuffix("youtube.com") {
            let parts = components.path.split(separator: "/")
            id = components.queryItems?.first(where: { $0.name == "v" })?.value ?? (parts.first == "shorts" && parts.count > 1 ? String(parts[1]) : nil)
        }
        guard let id, id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil else { return nil }
        return id
    }

    static func url(_ playlist: String) -> URL? {
        var components = URLComponents(string: "https://www.youtube.com/feeds/videos.xml")
        components?.queryItems = [URLQueryItem(name: "playlist_id", value: playlist)]
        return components?.url
    }

    /// The videos of the feed, in the playlist's order.
    static func read(_ playlist: String, session: URLSession = .shared) async throws -> [Entry] {
        guard let url = url(playlist) else { throw Failure("Not a playlist") }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // A private or deleted playlist answers 404.
        guard status == 200 else { throw Failure(status == 404 ? "Playlist not found" : "YouTube answered \(status)") }
        guard let entries = parse(data) else { throw Failure("The playlist's feed couldn't be read") }
        return entries
    }

    /// The entries of a feed, nil for data that isn't one.
    static func parse(_ data: Data) -> [Entry]? {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), reader.isFeed else { return nil }
        return reader.entries
    }

    /// The videos of the feed that the album doesn't have yet, in the playlist's order.
    static func newVideos(_ entries: [Entry], known: Set<String>) -> [Entry] {
        var seen = known
        return entries.filter { seen.insert($0.id).inserted }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var entries: [Entry] = []
        var isFeed = false
        private var path: [String] = []
        private var text = ""
        private var current: Entry?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if path.isEmpty, name == "feed" { isFeed = true }
            path.append(name)
            text = ""
            if name == "entry" { current = Entry(id: "", title: "") }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            defer { path.removeLast() }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            text = ""
            guard path.contains("entry") else { return }
            switch (name, path.dropLast().last) {
            case ("yt:videoId", "entry"): current?.id = value
            case ("title", "entry"): current?.title = value
            case ("name", "author") where path.count >= 3 && path[path.count - 3] == "entry": current?.author = value
            case ("entry", _):
                if let current, current.id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil { entries.append(current) }
                current = nil
            default: break
            }
        }
    }
}
