import Foundation
import os

/// The Spotify ids of songs, albums and artists, which Noiseblend finds by their names, for the Spotify and Noiseblend
/// links of the library's pages. The Mac and the iPhone share it.
///
/// Noiseblend is asked only when a link is opened and Noiseblend integration is on: in Settings on the Mac, and on the iPhone
/// when the paired Mac has it on. The answers are kept in `Application Support/Muskey/online-links.json`. A name that
/// Noiseblend doesn't know is asked for again after a week, and a failed request is kept nowhere. A song or an album is
/// never asked for without its artist, since a title alone matches a stranger's song.
actor OnlineLinks {
    static let shared = OnlineLinks()

    struct Entry: Codable, Equatable, Sendable {
        /// Nil for a name that Noiseblend doesn't know.
        var id: String?
        var date: Date
    }

    enum Answer: Equatable, Sendable {
        case found(String)
        case unknown
        /// Too many requests: none until the delay is over.
        case wait(TimeInterval)
        case failed(String)
    }

    private static let limit = 5000
    private static let askAgainAfter: TimeInterval = 7 * 24 * 3600
    private static let forgetAfter: TimeInterval = 180 * 24 * 3600
    private static let maxBytes = 100_000
    /// A song that Noiseblend finds with a length further than this from the song's is another recording.
    static let lengthTolerance: Double = 30

    private let url: URL
    /// The answers, which the menus also read without waiting for the actor.
    private nonisolated let entries = OSAllocatedUnfairLock<[String: Entry]?>(initialState: nil)
    private var running: [String: Task<String?, Never>] = [:]
    /// No request goes out before this date, once Noiseblend asked for a pause.
    private var pausedUntil = Date.distantPast
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Muskey/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1") (https://lowtechguys.com/muskey)",
        ]
        return URLSession(configuration: configuration)
    }()

    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Muskey/online-links.json")) {
        self.url = url
    }

    /// The defaults key of the switch that allows the lookups: Noiseblend integration on the Mac, and on the iPhone the
    /// copy of it that the paired Mac's listing carries.
    #if os(macOS)
    static let allowedKey = "onlineKeys"
    #else
    static let allowedKey = "macOnlineLookups"
    #endif

    nonisolated static var allowed: Bool { UserDefaults.standard.bool(forKey: allowedKey) }

    /// The Spotify id that Noiseblend gave for the subject before, or nil when it wasn't asked or didn't know it.
    nonisolated func known(_ subject: LinkSubject) -> String? {
        Self.key(subject).flatMap { load()[$0]?.id }
    }

    /// The links of a page for `subject`, with the Spotify id that Noiseblend gave before. Noiseblend may name a page
    /// on the click only with Noiseblend integration on, for a subject that it can be asked about and that it didn't say it
    /// doesn't know lately.
    nonisolated func links(for subject: LinkSubject) -> [OutLink] {
        let key = Self.key(subject)
        let entry = key.flatMap { load()[$0] }
        return SourceLinks.links(for: subject, found: entry?.id, lookups: Self.asks(key: key, entry: entry, allowed: Self.allowed))
    }

    /// Noiseblend may be asked about a subject that has a key, unless it said lately that it doesn't know it.
    static func asks(key: String?, entry: Entry?, allowed: Bool, now: Date = Date()) -> Bool {
        guard allowed, key != nil else { return false }
        guard let entry else { return true }
        return entry.id != nil || now.timeIntervalSince(entry.date) >= askAgainAfter
    }

    /// The address that a link opens: the page itself once Noiseblend names it, or else the link's address. Noiseblend
    /// gets `timeout` seconds; a slower answer is still kept for the next time.
    func open(_ link: OutLink, for subject: LinkSubject, timeout: Double = 4) async -> String {
        guard link.resolvable, Self.allowed, let id = await id(for: subject, timeout: timeout) else { return link.url }
        switch link.kind {
        case .spotify: return SourceLinks.spotifyPage(subject.kind, id: id)
        case .noiseblend: return SourceLinks.noiseblendPage(subject.kind, id: id)
        case .source, .youtube: return link.url
        }
    }

    /// The Spotify id of the subject: from its source, from an earlier answer, or from Noiseblend. Nil when Noiseblend
    /// doesn't know it or doesn't answer in `timeout` seconds.
    func id(for subject: LinkSubject, timeout: Double = 4) async -> String? {
        if let id = SourceLinks.spotifyID(of: subject) { return id }
        guard let key = Self.key(subject) else { return nil }
        if let entry = load()[key], entry.id != nil || Date().timeIntervalSince(entry.date) < Self.askAgainAfter { return entry.id }
        guard Date() >= pausedUntil else { return nil }
        let task = running[key] ?? Task { await self.ask(subject, key: key) }
        running[key] = task
        return await withTaskGroup(of: String??.self) { group in
            group.addTask { .some(await task.value) }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return .none
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? nil
        }
    }

    private func ask(_ subject: LinkSubject, key: String) async -> String? {
        let answer = await request(subject)
        running[key] = nil
        switch answer {
        case let .found(id):
            store(id, for: key)
            return id
        case .unknown:
            store(nil, for: key)
            return nil
        case let .wait(seconds):
            pausedUntil = Date() + seconds
            return nil
        case .failed:
            // Not kept, but the phone's page asks again with every state it reads, so nothing is asked for a minute.
            pausedUntil = Date() + 60
            return nil
        }
    }

    /// The key that an answer is kept under. Nil for a song or an album without an artist, which isn't asked for.
    static func key(_ subject: LinkSubject) -> String? {
        let title = subject.title.trimmingCharacters(in: .whitespaces).lowercased()
        let artist = subject.artist?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        guard !title.isEmpty else { return nil }
        if subject.kind == .artist { return "artist\u{1F}\(title)" }
        guard !artist.isEmpty else { return nil }
        return "\(subject.kind.rawValue)\u{1F}\(artist)\u{1F}\(title)"
    }

    // MARK: Requests

    /// The request that asks Noiseblend for the subject: `/api/v1/match` for a song, `/api/v1/album` and `/api/v1/artist`.
    static func request(for subject: LinkSubject) -> URL? {
        var components = URLComponents(string: "https://www.noiseblend.com")!
        var query: [URLQueryItem] = []
        switch subject.kind {
        case .song:
            components.path = "/api/v1/match"
            query = [URLQueryItem(name: "title", value: subject.title), URLQueryItem(name: "artist", value: subject.artist)]
            if let album = subject.album, !album.isEmpty { query.append(URLQueryItem(name: "album", value: album)) }
            if let duration = subject.duration, duration > 0 { query.append(URLQueryItem(name: "duration", value: String(format: "%.0f", duration))) }
        case .album:
            components.path = "/api/v1/album"
            query = [URLQueryItem(name: "title", value: subject.title), URLQueryItem(name: "artist", value: subject.artist)]
        case .artist:
            components.path = "/api/v1/artist"
            query = [URLQueryItem(name: "name", value: subject.title)]
        }
        components.queryItems = query
        // A `+` in a name reads as a space in a query, so it is escaped as well.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    private func request(_ subject: LinkSubject) async -> Answer {
        guard let url = Self.request(for: subject) else { return .failed("no address") }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse else { return .failed("no HTTP response") }
            return Self.answer(for: subject, status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"), body: data)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private struct Thing: Decodable {
        let id: String?
        let durationMs: Double?
        /// An artist's genres and followers.
        let genres: [String]?
        let followers: Int?
    }

    /// A Spotify artist with no genres and fewer followers than this is taken for a show or a channel, which is
    /// also a Spotify artist when it puts its videos there.
    static let showFollowers = 10000

    private struct Match: Decodable {
        let track: Thing?
    }

    /// What an answer of Noiseblend means. Only a 404 says that the name is unknown: any other failure is asked again
    /// later. A song that Noiseblend found with another length is unknown too.
    static func answer(for subject: LinkSubject, status: Int, retryAfter: String?, body: Data) -> Answer {
        switch status {
        case 200:
            guard body.count <= maxBytes else { return .failed("unreadable answer") }
            let decoder = JSONDecoder()
            let thing: Thing?
            if subject.kind == .song {
                guard let match = try? decoder.decode(Match.self, from: body) else { return .failed("unreadable answer") }
                thing = match.track
            } else {
                guard let found = try? decoder.decode(Thing.self, from: body) else { return .failed("unreadable answer") }
                thing = found
            }
            guard let id = thing?.id, isID(id) else { return .unknown }
            if subject.kind == .artist, thing?.genres?.isEmpty != false, (thing?.followers ?? 0) < showFollowers { return .unknown }
            if subject.kind == .song, let duration = subject.duration, duration > 0, let ms = thing?.durationMs, ms > 0,
               abs(ms / 1000 - duration) > lengthTolerance {
                return .unknown
            }
            return .found(id)
        case 404: return .unknown
        case 429: return .wait(retryAfter.flatMap(TimeInterval.init).map { min(max($0, 1), 3600) } ?? 60)
        default: return .failed("HTTP \(status)")
        }
    }

    /// Spotify's ids are 22 letters and digits.
    static func isID(_ text: String) -> Bool {
        (10 ... 40).contains(text.count) && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    // MARK: Storing

    private func store(_ id: String?, for key: String) {
        var entries = load()
        entries[key] = Entry(id: id, date: Date())
        let now = Date()
        entries = entries.filter { now.timeIntervalSince($0.value.date) < Self.forgetAfter }
        if entries.count > Self.limit {
            for (old, _) in entries.sorted(by: { $0.value.date < $1.value.date }).prefix(entries.count - Self.limit) { entries[old] = nil }
        }
        let kept = entries
        self.entries.withLock { $0 = kept }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private nonisolated func load() -> [String: Entry] {
        entries.withLock { entries in
            if let entries { return entries }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let loaded = (try? Data(contentsOf: url)).flatMap { try? decoder.decode([String: Entry].self, from: $0) } ?? [:]
            entries = loaded
            return loaded
        }
    }

    /// Forgets every answer, for the tests.
    func clear() {
        entries.withLock { $0 = [:] }
        try? FileManager.default.removeItem(at: url)
    }
}
