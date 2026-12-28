import Foundation
import os

/// How related the artists of the library are, for the queue of a blend, which has a few artists that belong together
/// (`PresetMixer.cast`). Noiseblend knows it from the genres that artists are filed under and from the playlists that people
/// put them on. The sound of the songs can't tell some artists apart that nobody plays together.
struct ArtistTies: Codable, Sendable, Equatable {
    /// The artists that Noiseblend was asked about, as `PresetMixer.lead` writes them.
    var names: [String] = []
    /// The places in `names` of the artists that it knows.
    var known: [Int] = []
    /// Two places in `names` and how related the two are, in hundredths. Two known artists without a pair aren't related.
    var pairs: [[Int]] = []
    var date = Date.distantPast

    /// The most artists in one request.
    static let most = 400

    /// The ties by name, ready to look up.
    struct Index: Sendable {
        private var places: [String: Int] = [:]
        private var ties: [Int: Double] = [:]
        private let count: Int

        init(_ ties: ArtistTies = ArtistTies()) {
            count = ties.names.count
            for i in ties.known where ties.names.indices.contains(i) { places[ties.names[i]] = i }
            for pair in ties.pairs where pair.count == 3 { self.ties[min(pair[0], pair[1]) * count + max(pair[0], pair[1])] = Double(pair[2]) / 100 }
        }

        /// How related two artists are, from 0 to 1. Nil when Noiseblend doesn't know both of them.
        func tie(_ a: String, _ b: String) -> Double? {
            guard let i = places[a], let j = places[b] else { return nil }
            return ties[min(i, j) * count + max(i, j)] ?? 0
        }
    }

    /// The answer of `/api/v1/artists/ties`: an artist for each name, null for one that isn't known, and pairs of two places
    /// with how close the genres of the two are and how often they share a playlist, each from 0 to 1.
    static func parse(_ data: Data, names: [String], at date: Date) -> ArtistTies? {
        struct Response: Decodable {
            struct Artist: Decodable {
                let genres: [String]?
                let playlists: Int?
            }
            let artists: [Artist?]
            let pairs: [[Double]]
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data), response.artists.count == names.count else { return nil }
        // An artist without genres and on hardly any playlist is known by name only, and having no tie says nothing about it.
        let known = response.artists.indices.filter { i in
            response.artists[i].map { !($0.genres ?? []).isEmpty || ($0.playlists ?? 0) >= 20 } ?? false
        }
        let pairs = response.pairs.compactMap { pair -> [Int]? in
            guard pair.count == 4, pair.allSatisfy(\.isFinite), let i = Int(exactly: pair[0]), let j = Int(exactly: pair[1]),
                  names.indices.contains(i), names.indices.contains(j), i != j else { return nil }
            // Two artists of the same kind share about half of their genres, and hardly any two share a third of their playlists.
            let tie = min(max(pair[2] / 0.5, pair[3] / 0.3, 0), 1)
            return tie >= 0.01 ? [i, j, Int((tie * 100).rounded())] : nil
        }
        return ArtistTies(names: names, known: known, pairs: pairs, date: date)
    }

    /// The artists to ask about, the ones with the most songs first, and each once.
    static func asked(_ artists: [String]) -> [String] {
        let counts = Dictionary(artists.map { (PresetMixer.lead($0), 1) }, uniquingKeysWith: +)
        return counts.filter { !$0.key.isEmpty && !["various artists", "unknown artist"].contains($0.key) }
            .sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(most).map(\.key).sorted()
    }

    /// Whether to ask again: after a month, or a day after the last answer when the library has other artists since.
    func isDue(for asked: [String], at now: Date) -> Bool {
        let age = now.timeIntervalSince(date)
        return age > 30 * 86400 || age < 0 || (age > 86400 && !Set(asked).isSubset(of: names))
    }
}

#if !os(tvOS)
/// Asks Noiseblend for the ties of the library's artists and keeps them in `Application Support/Muskey/artist-ties.json`. It is
/// asked only with Noiseblend integration on, as `ArtistGenres` is. The Mac and the iPhone share it, and the Apple TV gets
/// the Mac's.
actor ArtistTiesStore {
    static let shared = ArtistTiesStore()

    private static let endpoint = URL(string: "https://www.noiseblend.com/api/v1/artists/ties")!
    private static let maxBytes = 4_000_000
    private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Presets")

    private struct Kept {
        var ties: ArtistTies
        var index: ArtistTies.Index
    }

    private let url: URL
    private nonisolated let kept = OSAllocatedUnfairLock<Kept?>(initialState: nil)
    private var asking = false
    /// No request goes out before this date, after one that failed.
    private var pausedUntil = Date.distantPast
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 40
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Muskey/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1") (https://lowtechguys.com/muskey)",
        ]
        return URLSession(configuration: configuration)
    }()

    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Muskey/artist-ties.json")) {
        self.url = url
    }

    nonisolated var ties: ArtistTies { load().ties }
    nonisolated var index: ArtistTies.Index { load().index }

    /// Asks about the artists of the library's songs when the kept answer is too old or lacks some of them.
    func fill(_ artists: [String]) async {
        let now = Date(), names = ArtistTies.asked(artists)
        guard OnlineLinks.allowed, !asking, now >= pausedUntil, names.count > 1, load().ties.isDue(for: names, at: now) else { return }
        asking = true
        defer { asking = false }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["names": names])
        // An hour without an answer is no loss, since the queues only lean on the sound meanwhile.
        pausedUntil = now.addingTimeInterval(3600)
        guard let (data, response) = try? await session.data(for: request) else { return log.info("artist ties: no answer") }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, data.count <= Self.maxBytes, let ties = ArtistTies.parse(data, names: names, at: now) else {
            return log.info("artist ties: refused with \(status)")
        }
        kept.withLock { $0 = Kept(ties: ties, index: ArtistTies.Index(ties)) }
        log.info("artist ties: \(ties.known.count) of \(names.count) artists known, \(ties.pairs.count) pairs related")
        guard let data = try? JSONEncoder().encode(ties) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private nonisolated func load() -> Kept {
        kept.withLock { kept in
            if let kept { return kept }
            let ties = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ArtistTies.self, from: $0) } ?? ArtistTies()
            let loaded = Kept(ties: ties, index: ArtistTies.Index(ties))
            kept = loaded
            return loaded
        }
    }
}
#endif
