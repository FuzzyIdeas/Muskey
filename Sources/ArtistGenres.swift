import Foundation
import os

/// The genres of the library's artists, which Noiseblend reads from Spotify, 50 artists to a request, for the Smart
/// order's albums never played that are like the music played lately, and the artist's picture that comes with them,
/// for the Singles and Live songs without cover art (`ArtistPicture`). The Mac and the iPhone share it.
///
/// Noiseblend is asked only with Noiseblend integration on: in Settings on the Mac, and on the iPhone when the paired Mac has
/// it on. The answers are kept in `Application Support/Muskey/artist-genres.json`: an artist found for 30 days, and an
/// artist that Noiseblend doesn't know for 7.
actor ArtistGenres {
    static let shared = ArtistGenres()

    struct Entry: Codable, Equatable, Sendable {
        /// Nil for an artist that Noiseblend doesn't know.
        var genres: [String]?
        var date: Date
        /// The artist's pictures, the first one for Singles and the second, when there is one, for Live. Empty for an
        /// artist whose answer named someone else, or a channel.
        var pictures: [String]?
        /// The entry was asked since answers carry pictures. An older entry is asked again.
        var pictured: Bool?
    }

    /// What one request answered: the entry for each name, or nil for a name to ask again later.
    struct Answer: Equatable, Sendable {
        var entries: [String: Entry]
        var retry: [String]
        var retryAfter: TimeInterval?
    }

    static let batch = 50
    private static let foundFor: TimeInterval = 30 * 86400
    private static let unknownFor: TimeInterval = 7 * 86400
    private static let maxBytes = 1_000_000
    private static let endpoint = URL(string: "https://www.noiseblend.com/api/v1/artists")!

    private let url: URL
    /// The answers, which the Smart order reads without waiting for the actor.
    private nonisolated let entries = OSAllocatedUnfairLock<[String: Entry]?>(initialState: nil)
    private var filling = false
    /// No request goes out before this date, once Noiseblend asked for a pause.
    private var pausedUntil = Date.distantPast
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Muskey/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1") (https://lowtechguys.com/muskey)",
        ]
        return URLSession(configuration: configuration)
    }()

    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Muskey/artist-genres.json")) {
        self.url = url
    }

    /// The artist's name without case or accents, or nil for a name that no artist has.
    static func key(_ artist: String) -> String? {
        let name = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("|"), name.lowercased() != "unknown artist" else { return nil }
        return name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The genres known for the artist, lowercased, or none.
    nonisolated func genres(of artist: String) -> Set<String> {
        guard let key = Self.key(artist) else { return [] }
        return Set(load()[key]?.genres ?? [])
    }

    /// The addresses of the artist's pictures, or none.
    nonisolated func pictures(of artist: String) -> [String] {
        guard let key = Self.key(artist) else { return [] }
        return load()[key]?.pictures ?? []
    }

    /// Asks Noiseblend about the artists that it wasn't asked about lately, a batch every two seconds. Returns how many
    /// artists got genres. A fill that runs already is left to finish, and the next fill asks about the rest.
    @discardableResult
    func fill(_ artists: [String]) async -> Int {
        guard OnlineLinks.allowed, !filling, Date() >= pausedUntil else { return 0 }
        let now = Date()
        let known = load()
        var seen = Set<String>()
        var names: [String] = []
        for artist in artists {
            guard let key = Self.key(artist), seen.insert(key).inserted else { continue }
            if let entry = known[key], entry.genres == nil || entry.pictured == true,
               now.timeIntervalSince(entry.date) < (entry.genres == nil ? Self.unknownFor : Self.foundFor) { continue }
            names.append(artist.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard !names.isEmpty else { return 0 }
        filling = true
        defer { filling = false }
        var found = 0
        for start in stride(from: 0, to: names.count, by: Self.batch) {
            guard !Task.isCancelled, OnlineLinks.allowed else { break }
            if start > 0 { try? await Task.sleep(for: .seconds(2)) }
            let chunk = Array(names[start ..< min(start + Self.batch, names.count)])
            guard let answer = await ask(chunk) else { break }
            store(answer.entries)
            found += answer.entries.values.filter { !($0.genres ?? []).isEmpty }.count
            if !answer.retry.isEmpty {
                // Noiseblend reached Spotify's limit: the rest waits for the pause it asked for, until the next fill.
                pausedUntil = Date().addingTimeInterval(min(max(answer.retryAfter ?? 60, 1), 3600))
                break
            }
        }
        return found
    }

    private func ask(_ names: [String]) async -> Answer? {
        var components = URLComponents(url: Self.endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "names", value: names.joined(separator: "|"))]
        guard let url = components.url else { return nil }
        do {
            let (data, response) = try await session.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 429 {
                let after = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 60
                pausedUntil = Date().addingTimeInterval(min(max(after, 1), 3600))
                return nil
            }
            guard status == 200 else { return nil }
            return Self.parse(data, names: names, at: Date())
        } catch {
            return nil
        }
    }

    /// The answer of `/api/v1/artists`: one entry for each name asked, in order, null for an artist that Noiseblend
    /// doesn't know, or for one it couldn't ask Spotify about yet when the name is in `retry`.
    static func parse(_ data: Data, names: [String], at date: Date) -> Answer? {
        struct Response: Decodable {
            struct Artist: Decodable {
                let name: String?
                let genres: [String]?
                let followers: Int?
                let image: String?
            }
            let artists: [Artist?]
            let retry: [String]?
            let retryAfter: Double?
        }
        guard data.count <= maxBytes, let response = try? JSONDecoder().decode(Response.self, from: data),
              response.artists.count == names.count else { return nil }
        let retry = response.retry ?? []
        let later = Set(retry.compactMap(key))
        var entries: [String: Entry] = [:]
        for (name, artist) in zip(names, response.artists) {
            guard let key = key(name), !later.contains(key) else { continue }
            entries[key] = Entry(genres: artist.map { ($0.genres ?? []).map { $0.lowercased() } }, date: date,
                                 pictures: artist.map { picture($0.image, of: $0.name, genres: $0.genres, followers: $0.followers, asked: name) },
                                 pictured: true)
        }
        return Answer(entries: entries, retry: retry, retryAfter: response.retryAfter)
    }

    /// The picture of the artist that Noiseblend answered with, only when it has the name asked for and isn't a channel:
    /// the lookup goes by name alone, and a wrong face is worse than none.
    static func picture(_ image: String?, of name: String?, genres: [String]?, followers: Int?, asked: String) -> [String] {
        guard let image, image.hasPrefix("https://"), let name, LyricsFinder.sameArtist(name, asked) else { return [] }
        guard !(genres ?? []).isEmpty || (followers ?? 0) >= NoiseblendMatch.channelFollowers else { return [] }
        return [image]
    }

    private func store(_ new: [String: Entry]) {
        guard !new.isEmpty else { return }
        _ = load()
        let all = entries.withLock { entries -> [String: Entry] in
            var all = entries ?? [:]
            all.merge(new) { _, new in new }
            entries = all
            return all
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(all) else { return }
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
}
