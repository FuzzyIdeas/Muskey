import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TagSuggest")

/// Tags to suggest for a song, for the tag editor to offer next to its fields: from the song's file name, from the page
/// of the link it was downloaded from, from Noiseblend's match in Spotify's catalogue, and from the language model set
/// up in Settings, which `addingModel` adds once it answers. Shared by the Mac and the iPhone app.
///
///     let suggestions = await TagSuggest.suggest(for: url, tags: tags, page: page, online: Preferences.shared.onlineKeys)
///
/// Each suggestion holds only the fields that differ from the song's tags, so an empty list means nothing to suggest.
/// Noiseblend is asked only with `online`, which is the Noiseblend integration setting, and a song it doesn't know, or an
/// answer that names a channel or a show as the artist, gives no suggestion.
enum TagSuggest {
    struct Suggestion: Sendable, Equatable {
        enum Source: String, Codable, Sendable {
            case fileName
            case page
            case noiseblend
            /// The artist and the title that the language model reads from a video's title.
            case model
            /// A backing track's name from its title without its key, tempo, genre and tags, read without the model.
            case cleaned

            /// The source's name under a value in the menu of suggested values.
            var name: String {
                switch self {
                case .fileName: "File name"
                case .page: "Web page"
                case .noiseblend: "Noiseblend"
                case .model: "Language model"
                case .cleaned: "Cleaned title"
                }
            }

            /// The order of the sources, surest first.
            var rank: Int {
                switch self {
                case .noiseblend: 0
                case .model: 1
                case .cleaned: 2
                case .page: 3
                case .fileName: 4
                }
            }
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

    /// What the download's page said about the song: the video's title, its channel, and the year from its release or
    /// upload date.
    struct Page: Sendable {
        var title: String
        var channel: String?
        var link: URL?
        var year: Int?

        init(title: String, channel: String? = nil, link: URL? = nil, year: Int? = nil) {
            self.title = title
            self.channel = channel
            self.link = link
            self.year = year
        }
    }

    static func suggest(for url: URL, tags: TagEdit.Tags, page: Page? = nil, online: Bool) async -> [Suggestion] {
        var suggestions: [Suggestion] = []
        if let named = fromFileName(url, tags: tags) { suggestions.append(named) }
        if let page, let paged = fromPage(page, tags: tags) { suggestions.append(paged) }
        if online, let matched = await NoiseblendMatch.shared.match(tags: tags, page: page, fileName: fileName(url, track: tags.track).title) { suggestions.append(matched) }
        return suggestions
    }

    /// A value that the suggestions give one field, with every source that gives it, surest first.
    struct Alternative: Sendable, Equatable, Identifiable {
        let text: String
        let sources: [Suggestion.Source]
        var id: String { text }

        /// The names of the sources for the menu of a field's suggested values, like "Noiseblend · Web page".
        var sourceNames: String { sources.map(\.name).joined(separator: " · ") }
    }

    /// Every value that the suggestions give one field, once each, in the order of their surest source. `text` reads
    /// the field from a suggestion, and nil or empty text leaves that suggestion out.
    static func alternatives(_ suggestions: [Suggestion], text: (TagEdit.Change) -> String?) -> [Alternative] {
        var found: [(text: String, sources: [Suggestion.Source])] = []
        for suggestion in suggestions.sorted(by: { $0.source.rank < $1.source.rank }) {
            guard let value = text(suggestion.change).map(TagEdit.clean), !value.isEmpty else { continue }
            if let i = found.firstIndex(where: { $0.text == value }) {
                if !found[i].sources.contains(suggestion.source) { found[i].sources.append(suggestion.source) }
            } else {
                found.append((value, [suggestion.source]))
            }
        }
        return found.map { Alternative(text: $0.text, sources: $0.sources) }
    }

    /// The surest suggestion whose change passes `having`: Noiseblend's match, then the language model, the cleaned
    /// title, the web page and the file name. Each field of a tag form shows the value of this one, so a guess from the
    /// file name never hides a match.
    static func surest(_ suggestions: [Suggestion], having: (TagEdit.Change) -> Bool, cover: Bool = false) -> Suggestion? {
        suggestions
            .filter { having($0.change) && (!cover || $0.cover != nil) }
            .min { $0.source.rank < $1.source.rank }
    }

    // MARK: Language model

    /// The suggestions with the language model's suggestion added, which comes a second or so after the others, so the
    /// tag editor shows those first. Without the model, the suggestions stay as they
    /// are.
    static func addingModel(_ suggestions: [Suggestion], for url: URL, tags: TagEdit.Tags, page: Page?) async -> [Suggestion] {
        #if APPSTORE
            return suggestions
        #else
            guard let suggestion = await fromModel(url, tags: tags, page: page) else { return suggestions }
            return suggestions.filter { $0.source != suggestion.source } + [suggestion]
        #endif
    }

    /// The tag editor offers its buttons that clean up a title and an artist: with the language model when Settings
    /// sets one up, and with the rules that name downloads without one.
    static var canClean: Bool {
        #if APPSTORE
            false
        #else
            true
        #endif
    }

    /// A song's title and artist as they are typed, for cleaning them up. An empty title is read from `file`'s name.
    struct Typed: Sendable {
        var title: String
        var artist: String?
        var file: URL?
    }

    /// The title and the artist that the language model reads from a song's title and artist as they are typed, for
    /// the tag editor's buttons that clean them up. An empty title is read from the file name. Without the model, or
    /// when its answer was refused, the rules that name downloads tidy the title. Nil when nothing changes.
    static func cleaned(title: String, artist: String?, file url: URL?) async -> (title: String, artist: String?)? {
        await cleaned([Typed(title: title, artist: artist, file: url)])[0]
    }

    /// `cleaned` for several songs, asked about in the calls of an album: a whole album is cleaned up in a few seconds.
    static func cleaned(_ songs: [Typed]) async -> [(title: String, artist: String?)?] {
        #if APPSTORE
            return songs.map { _ in nil }
        #else
            let typed = songs.map { song -> (title: String, artist: String) in
                var title = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
                var artist = song.artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if title.isEmpty, let url = song.file {
                    let named = fileName(url)
                    title = named.title
                    if artist.isEmpty { artist = named.artist ?? "" }
                }
                return (title, artist)
            }
            let asked = typed.indices.filter { !typed[$0].title.isEmpty }
            let videos = asked.map { TitleModel.Video(title: typed[$0].title, channel: typed[$0].artist.isEmpty ? nil : typed[$0].artist) }
            let names = await TitleModel.names(for: videos, budget: min(90, 15 + 0.5 * Double(videos.count)), currentModel: true)
            var results = [(title: String, artist: String?)?](repeating: nil, count: songs.count)
            for (place, index) in asked.enumerated() {
                let (title, artist) = typed[index]
                if let names = names[place] {
                    results[index] = (names.title, names.artist)
                    continue
                }
                // The rules that name a download when the model's answer was refused, so a wand still tidies the title.
                let song = AlbumNames.song(title: title, channel: artist.isEmpty ? nil : artist)
                guard !song.title.isEmpty, song.title != title || (song.artist ?? "") != artist else { continue }
                results[index] = (song.title, song.artist)
            }
            return results
        #endif
    }

    #if !APPSTORE
        /// The artist and the title that the model reads from the page's title and channel. A song without a page is
        /// asked about by the title and the artist that it is tagged with (or its file name, without a title), when the
        /// title reads like a video's title, as in `Mira Vale - Low Tide (Official Video)`. A backing track named by its
        /// cleaned title alone is a suggestion of the cleaned title. Nil when the answer adds nothing to the tags.
        static func fromModel(_ url: URL, tags: TagEdit.Tags, page: Page?) async -> Suggestion? {
            let video: TitleModel.Video
            if let page, !page.title.trimmingCharacters(in: .whitespaces).isEmpty {
                video = TitleModel.Video(title: page.title, channel: page.channel)
            } else {
                let named = fileName(url, track: tags.track)
                let tagged = tags.title?.trimmingCharacters(in: .whitespaces) ?? ""
                let title = tagged.isEmpty ? named.title : tagged
                guard TitleModel.untidy(title) else { return nil }
                let artist = tags.artist?.trimmingCharacters(in: .whitespaces) ?? ""
                video = TitleModel.Video(title: title, channel: artist.isEmpty ? named.artist : artist)
            }
            guard let names = await TitleModel.suggestion(for: video) else { return nil }
            var change = TagEdit.Change()
            if !names.title.isEmpty, names.title != tags.title { change.title = names.title }
            if let artist = names.artist, !artist.isEmpty, artist != tags.artist { change.artist = artist }
            guard !change.isEmpty else { return nil }
            log.info("tags: the language model suggests \(change.title ?? "the same title", privacy: .public) by \(change.artist ?? "the same artist", privacy: .public)")
            return Suggestion(source: names.model == TitleModel.cleanedTitle ? .cleaned : .model, change: change)
        }
    #endif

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
        if !named.title.isEmpty, !sameName(named.title, tags.title) { change.title = named.title }
        if let artist = named.artist, !sameName(artist, tags.artist) { change.artist = artist }
        if tags.track == nil, let track = named.track, track > 0 { change.track = track }
        return change.isEmpty ? nil : Suggestion(source: .fileName, change: change)
    }

    /// A file name writes `_` for a character that a name can't hold, so `Harbour Lights_ Live` names the same song as
    /// the tag `Harbour Lights: Live`, and suggesting it would only put the `_` in the tags.
    static func sameName(_ fromFile: String, _ tagged: String?) -> Bool {
        guard let tagged else { return false }
        let file = Array(fromFile), tag = Array(tagged)
        return file.count == tag.count && zip(file, tag).allSatisfy { $0 == $1 || $0 == "_" }
    }

    // MARK: Page

    static func fromPage(_ page: Page, tags: TagEdit.Tags) -> Suggestion? {
        let song = AlbumNames.song(title: page.title, channel: page.channel)
        var change = TagEdit.Change()
        if !song.title.isEmpty, song.title != tags.title { change.title = song.title }
        if let artist = song.artist, !artist.isEmpty, artist != tags.artist { change.artist = artist }
        if tags.link == nil, let link = page.link?.absoluteString { change.link = link }
        // A year that the file has is never replaced by the page's, which is often only the date of the upload.
        if tags.year?.trimmingCharacters(in: .whitespaces).isEmpty != false, let year = AlbumNames.plausibleYear(page.year) { change.year = String(year) }
        return change.isEmpty ? nil : Suggestion(source: .page, change: change)
    }
}

// MARK: Years of downloads

/// The year that a song downloaded from a link is tagged with, the same on the Mac and on the iPhone.
enum LinkYear {
    /// The year that the file has already, as it writes it (a whole date stays whole); else the release year of the
    /// album of the Spotify track that Noiseblend matched; else the page's release year, release date, then upload date.
    static func pick(own: String?, album: Int?, page: PageDates?) -> String? {
        if let own = own?.trimmingCharacters(in: .whitespaces), !own.isEmpty { return own }
        return (AlbumNames.plausibleYear(album) ?? page?.year).map(String.init)
    }

    /// `pick`, asking Noiseblend only when the file has no year and `online` (the Noiseblend integration setting) is on. A
    /// song without an artist is never asked about, since a match by its title alone would write a year that stays.
    static func resolve(own: String?, title: String, artist: String?, album: String?, duration: Double?, page: PageDates?, online: Bool) async -> String? {
        if let own = own?.trimmingCharacters(in: .whitespaces), !own.isEmpty { return own }
        let named = artist.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        var matched: Int?
        if online, let named, !title.trimmingCharacters(in: .whitespaces).isEmpty {
            matched = await NoiseblendMatch.shared.albumYear(title: title, artist: named, album: album, duration: duration)
        }
        return pick(own: nil, album: matched, page: page)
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

    /// The answer of `/api/v1/album`.
    struct AlbumInfo: Decodable {
        let name: String
        let releaseDate: String?
        let artists: [Match.Artist]?
    }

    private static let album = URL(string: "https://www.noiseblend.com/api/v1/album")!

    /// The release year of the album of the Spotify track that Noiseblend matches to a song, or nil when it doesn't
    /// know the song or isn't sure of it.
    func albumYear(title: String, artist: String?, album: String?, duration: Double?) async -> Int? {
        var query = [URLQueryItem(name: "title", value: title)]
        if let artist, !artist.isEmpty { query.append(URLQueryItem(name: "artist", value: artist)) }
        if let album, !album.isEmpty { query.append(URLQueryItem(name: "album", value: album)) }
        let duration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if let duration { query.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded())))) }
        guard let data = await get(Self.match, query), let found = try? JSONDecoder().decode(Match.self, from: data) else { return nil }
        return Self.albumYear(found, artist: artist, duration: duration)
    }

    /// The release year of a match's album, as sure as a suggestion has to be: a score of at least `minimumScore`, a
    /// length within 30 seconds of the song's, and among its artists the song's first artist when the song names one.
    static func albumYear(_ found: Match, artist: String?, duration: Double?) -> Int? {
        guard found.score >= minimumScore else { return nil }
        if let length = found.track.durationMs, let duration, duration > 0, abs(Double(length) / 1000 - duration) > 30 { return nil }
        if let artist, !artist.isEmpty, !found.artists.contains(where: { LyricsFinder.sameArtist($0.name, artist) }) { return nil }
        return AlbumNames.year(of: found.album?.releaseDate)
    }

    /// The release year of an album that Noiseblend knows by its title and artist, as a Spotify album names them.
    func releaseYear(album: String, artist: String) async -> Int? {
        guard let data = await get(Self.album, [URLQueryItem(name: "title", value: album), URLQueryItem(name: "artist", value: artist)]),
              let found = try? JSONDecoder().decode(AlbumInfo.self, from: data)
        else { return nil }
        return Self.releaseYear(found, album: album, artist: artist)
    }

    /// The release year of Noiseblend's album, when it has the same title and the same first artist.
    static func releaseYear(_ found: AlbumInfo, album: String, artist: String) -> Int? {
        let name = LyricsFinder.normalized(found.name), wanted = LyricsFinder.normalized(album)
        guard !name.isEmpty, !wanted.isEmpty, name.contains(wanted) || wanted.contains(name) else { return nil }
        if let artists = found.artists, !artists.isEmpty, !artists.contains(where: { LyricsFinder.sameArtist($0.name, artist) }) { return nil }
        return AlbumNames.year(of: found.releaseDate)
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
