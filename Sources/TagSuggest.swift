import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TagSuggest")

/// Tags to suggest for a song, for the tag editor to offer next to its fields: from the song's file name, from the page
/// of the link it was downloaded from, and from Noiseblend's match in Spotify's catalogue. Shared by the Mac and the
/// iPhone app.
///
///     let suggestions = await TagSuggest.suggest(for: url, tags: tags, page: page, online: Preferences.shared.onlineKeys)
///
/// Each suggestion holds only the fields that differ from the song's tags, so an empty list means nothing to suggest.
/// Noiseblend is asked only with `online`, which is the Online key lookup setting, and a song it doesn't know, or an
/// answer that names a channel or a show as the artist, gives no suggestion.
enum TagSuggest {
    struct Suggestion: Sendable, Equatable {
        enum Source: String, Codable, Sendable {
            case fileName
            case page
            case noiseblend
        }

        let source: Source
        /// The suggested fields. A field the suggestion has nothing to say about is nil.
        var change: TagEdit.Change
        /// The album's cover on Spotify, for a suggestion from Noiseblend. `TagEdit.cover(from:)` turns the downloaded
        /// picture into the cover to write.
        var cover: URL?
        /// How sure Noiseblend is of its match, from 0.5 to 1.
        var score: Double?
        /// The song on Spotify.
        var spotify: URL?
    }

    /// What the download's page said about the song: the video's title and its channel.
    struct Page: Sendable {
        var title: String
        var channel: String?
        var link: URL?

        init(title: String, channel: String? = nil, link: URL? = nil) {
            self.title = title
            self.channel = channel
            self.link = link
        }
    }

    static func suggest(for url: URL, tags: TagEdit.Tags, page: Page? = nil, online: Bool) async -> [Suggestion] {
        var suggestions: [Suggestion] = []
        if let named = fromFileName(url, tags: tags) { suggestions.append(named) }
        if let page, let paged = fromPage(page, tags: tags) { suggestions.append(paged) }
        if online, let matched = await NoiseblendMatch.shared.match(tags: tags, page: page, fileName: fileName(url, track: tags.track).title) { suggestions.append(matched) }
        return suggestions
    }

    // MARK: File name

    /// `03 Title`, `1-03 Title` and `Artist - Title`, without the extension. A number counts as the track only when it
    /// starts with 0, has a disc before it, or is the track that the tags hold, so `50 Cent - Title` keeps its name.
    static func fileName(_ url: URL, track known: Int? = nil) -> (title: String, artist: String?, track: Int?) {
        var name = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespaces)
        var track: Int?
        if let match = name.firstMatch(of: #/^(?:(\d{1,2})-)?(\d{2}) /#), let number = Int(match.2),
           match.1 != nil || match.2.hasPrefix("0") || number == known
        {
            track = number
            name = String(name[match.range.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        if let dash = name.range(of: " - ") {
            let artist = name[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
            let title = name[dash.upperBound...].trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty, !title.isEmpty { return (title, artist, track) }
        }
        return (name, nil, track)
    }

    static func fromFileName(_ url: URL, tags: TagEdit.Tags) -> Suggestion? {
        let named = fileName(url, track: tags.track)
        var change = TagEdit.Change()
        if !named.title.isEmpty, named.title != tags.title { change.title = named.title }
        if let artist = named.artist, artist != tags.artist { change.artist = artist }
        if tags.track == nil, let track = named.track, track > 0 { change.track = track }
        return change.isEmpty ? nil : Suggestion(source: .fileName, change: change)
    }

    // MARK: Page

    static func fromPage(_ page: Page, tags: TagEdit.Tags) -> Suggestion? {
        let song = AlbumNames.song(title: page.title, channel: page.channel)
        var change = TagEdit.Change()
        if !song.title.isEmpty, song.title != tags.title { change.title = song.title }
        if let artist = song.artist, !artist.isEmpty, artist != tags.artist { change.artist = artist }
        if tags.link == nil, let link = page.link?.absoluteString { change.link = link }
        return change.isEmpty ? nil : Suggestion(source: .page, change: change)
    }
}

// MARK: Noiseblend

/// Noiseblend's match of a song in Spotify's catalogue, from `https://www.noiseblend.com/api/v1/match`. Answers are
/// kept while the app runs.
actor NoiseblendMatch {
    static let shared = NoiseblendMatch()

    private static let match = URL(string: "https://www.noiseblend.com/api/v1/match")!
    private static let artist = URL(string: "https://www.noiseblend.com/api/v1/artist")!
    /// Below this, a match is too unsure to suggest.
    static let minimumScore = 0.75
    /// An artist on Spotify with no genres and fewer followers is a channel or a show, like a TV channel that posts
    /// live sessions.
    static let channelFollowers = 10000

    private var answers: [String: Data?] = [:]
    private var pausedUntil = Date.distantPast
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 10
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1"
        configuration.httpAdditionalHeaders = ["User-Agent": "Muskey/\(version) (https://lowtechguys.com/muskey)"]
        return URLSession(configuration: configuration)
    }()

    struct Match: Decodable {
        struct Track: Decodable {
            let name: String
            let url: String?
            let durationMs: Int?
        }

        struct Artist: Decodable {
            let name: String
        }

        struct Album: Decodable {
            let name: String?
            let releaseDate: String?
            let totalTracks: Int?
            let trackNumber: Int?
            let discNumber: Int?
            let cover: String?
        }

        let track: Track
        let artists: [Artist]
        let album: Album?
        let score: Double
    }

    struct ArtistInfo: Decodable {
        let name: String
        let genres: [String]?
        let followers: Int?
    }

    /// The song as Noiseblend matched it, or nil when it doesn't know it, isn't sure, or matched a channel.
    func match(tags: TagEdit.Tags, page: TagSuggest.Page?, fileName: String) async -> TagSuggest.Suggestion? {
        let title = page?.title ?? tags.title ?? fileName
        let channel = page?.channel ?? tags.artist
        var query = [URLQueryItem(name: "title", value: title)]
        if let channel, !channel.isEmpty { query.append(URLQueryItem(name: "artist", value: channel)) }
        if let album = tags.album, !album.isEmpty { query.append(URLQueryItem(name: "album", value: album)) }
        if tags.duration > 0 { query.append(URLQueryItem(name: "duration", value: String(Int(tags.duration.rounded())))) }
        guard let data = await get(Self.match, query), let found = try? JSONDecoder().decode(Match.self, from: data) else { return nil }
        guard let suggestion = Self.suggestion(found, tags: tags, title: title) else { return nil }
        // A channel that is an artist on Spotify too, like a TV channel with a page of its own: only a singer has
        // genres and a following.
        if let artist = suggestion.change.artist ?? tags.artist, let channel, LyricsFinder.sameArtist(artist, channel),
           !LyricsFinder.normalized(title).contains(LyricsFinder.normalized(artist))
        {
            guard let data = await get(Self.artist, [URLQueryItem(name: "name", value: artist)]),
                  let info = try? JSONDecoder().decode(ArtistInfo.self, from: data)
            else { return nil }
            if Self.isChannel(info) {
                log.info("noiseblend: the match names the channel as its artist")
                return nil
            }
        }
        return suggestion
    }

    static func isChannel(_ artist: ArtistInfo) -> Bool {
        (artist.genres ?? []).isEmpty && (artist.followers ?? 0) < channelFollowers
    }

    /// The fields of a match that differ from the song's tags. Nil for a match that is unsure, or whose length is
    /// far from the song's.
    static func suggestion(_ found: Match, tags: TagEdit.Tags, title: String) -> TagSuggest.Suggestion? {
        guard found.score >= minimumScore else { return nil }
        if let length = found.track.durationMs, tags.duration > 0, abs(Double(length) / 1000 - tags.duration) > 30 { return nil }
        var change = TagEdit.Change()
        func set(_ value: String?, _ old: String?, _ path: WritableKeyPath<TagEdit.Change, String?>) {
            guard let value, !value.isEmpty, value != old else { return }
            change[keyPath: path] = value
        }
        set(found.track.name, tags.title, \.title)
        set(found.artists.first?.name, tags.artist, \.artist)
        set(found.album?.name, tags.album, \.album)
        set(found.album?.releaseDate.map { String($0.prefix(4)) }, tags.year.map { String($0.prefix(4)) }, \.year)
        if let number = found.album?.trackNumber, number > 0, number != tags.track { change.track = number }
        if let count = found.album?.totalTracks, count > 0, count != tags.trackCount { change.trackCount = count }
        if let disc = found.album?.discNumber, disc > 0, disc != (tags.disc ?? 1) { change.disc = disc }
        let cover = found.album?.cover.map(AlbumNames.largeSpotifyCover).flatMap(URL.init(string:))
        guard !change.isEmpty || (!tags.hasCover && cover != nil) else { return nil }
        return TagSuggest.Suggestion(source: .noiseblend, change: change, cover: tags.hasCover ? nil : cover, score: found.score,
                                     spotify: found.track.url.flatMap(URL.init(string:)))
    }

    /// The body of a 200, or nil for a 404, a failure, or while Noiseblend asked for a pause.
    private func get(_ endpoint: URL, _ query: [URLQueryItem]) async -> Data? {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = query
        guard let url = components?.url else { return nil }
        if let kept = answers[url.absoluteString] { return kept }
        guard Date() >= pausedUntil else { return nil }
        do {
            let (data, response) = try await session.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200:
                answers[url.absoluteString] = data
                return data
            case 404:
                answers[url.absoluteString] = .some(nil)
                return nil
            case 429:
                let wait = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 60
                pausedUntil = Date().addingTimeInterval(min(max(wait, 1), 3600))
                return nil
            default:
                log.info("noiseblend: HTTP \(status)")
                return nil
            }
        } catch {
            log.info("noiseblend: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
