import AVFoundation
import Foundation

/// The page that a song or an album was downloaded from, and the links to a song, an album or an artist on YouTube,
/// Spotify and Noiseblend that the pages of the library offer. The Mac and the iPhone share it.
///
/// A song keeps its links in its M4A as two freeform iTunes atoms: `----` with the mean `com.lowtechguys.Muskey` and
/// the names `source` and `album-source`. AVFoundation writes and reads them in the key space `itlk`, with the mean and
/// the name joined by a dot. Music, Finder and the tag editors leave atoms that they don't know as they are.
enum SourceLinks {
    /// The links that a song keeps: the page that its audio was downloaded from, and for a song of an album or a
    /// playlist, the link of the album or the playlist. A search page is never kept, since it names no song.
    struct Pair: Codable, Hashable, Sendable {
        var song: String?
        var album: String?

        init(song: String? = nil, album: String? = nil) {
            self.song = SourceLinks.clean(song).flatMap { SourceLinks.isSearch($0) ? nil : $0 }
            self.album = SourceLinks.clean(album).flatMap { SourceLinks.isSearch($0) ? nil : $0 }
        }

        var isEmpty: Bool { song == nil && album == nil }
    }

    /// A search page of YouTube or YouTube Music, like the one that a Spotify song downloads the first result of.
    static func isSearch(_ link: String) -> Bool {
        let site = site(of: link)
        guard site == .youtube || site == .youtubeMusic, let path = URLComponents(string: link)?.path else { return false }
        return path == "/results" || path == "/search"
    }

    enum YouTubeList: Equatable, Sendable {
        case album
        case playlist
    }

    /// The list that a YouTube link names: an album of YouTube Music or any other playlist, or nil for another link.
    static func youtubeList(of link: String) -> YouTubeList? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = text.contains("://") ? text : "https://" + text
        guard let components = URLComponents(string: full), let host = components.host?.lowercased() else { return nil }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        guard ["youtube.com", "m.youtube.com", "music.youtube.com"].contains(bare) else { return nil }
        if components.path.hasPrefix("/browse/MPREb_") { return .album }
        guard let list = components.queryItems?.first(where: { $0.name == "list" })?.value, !list.isEmpty else { return nil }
        if list.hasPrefix("OLAK5uy_") { return .album }
        // A song opened from a playlist is the song, and a Mix, Liked and Watch Later aren't albums.
        if components.path.hasPrefix("/watch") || list.hasPrefix("RD") || list == "LL" || list == "WL" { return nil }
        return components.path.hasPrefix("/playlist") ? .playlist : nil
    }

    /// The link of a song of a list that a page read: its Spotify page for a Spotify song, whose link is a YouTube
    /// search, and its own page otherwise.
    static func songSource(link: String?, uri: String?) -> String? {
        if let uri, let page = clean(uri) { return page }
        return link
    }

    static let songIdentifier = AVMetadataIdentifier(rawValue: "itlk/com.lowtechguys.Muskey.source")
    static let albumIdentifier = AVMetadataIdentifier(rawValue: "itlk/com.lowtechguys.Muskey.album-source")
    /// The longest link that is kept. The pages of songs and albums have far shorter addresses.
    static let maxLength = 2048

    // MARK: Tags

    /// The metadata items that keep the links, added to the other items of an M4A export.
    static func items(_ links: Pair?) -> [AVMetadataItem] {
        guard let links else { return [] }
        return [(songIdentifier, links.song), (albumIdentifier, links.album)].compactMap { identifier, value in
            guard let value else { return nil }
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            return item
        }
    }

    /// The links that these metadata items keep.
    static func read(_ items: [AVMetadataItem]) async -> Pair {
        var pair = Pair()
        for item in items {
            guard let identifier = item.identifier, identifier == songIdentifier || identifier == albumIdentifier else { continue }
            let value = clean(try? await item.load(.stringValue))
            if identifier == songIdentifier { pair.song = value } else { pair.album = value }
        }
        return pair
    }

    /// The links that a file keeps, empty for a file that Muskey didn't download.
    static func read(file: URL) async -> Pair {
        await read((try? await AVURLAsset(url: file).load(.metadata)) ?? [])
    }

    /// `spotify:TYPE:ID` from a Spotify URI or a link like `https://open.spotify.com/intl-de/album/ID?si=…`, for the
    /// kinds that hold songs.
    static func spotifyURI(from text: String) -> String? {
        let kinds = ["track", "album", "playlist", "artist"]
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("spotify:") {
            let parts = trimmed.split(separator: ":").map(String.init)
            guard parts.count >= 3, kinds.contains(parts[parts.count - 2].lowercased()), isID(parts[parts.count - 1]) else { return nil }
            return "spotify:\(parts[parts.count - 2].lowercased()):\(parts[parts.count - 1])"
        }
        guard let url = URL(string: trimmed), let host = url.host?.lowercased(), host.hasSuffix("spotify.com") else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let at = parts.firstIndex(where: { kinds.contains($0.lowercased()) }), at + 1 < parts.count, isID(parts[at + 1]) else { return nil }
        return "spotify:\(parts[at].lowercased()):\(parts[at + 1])"
    }

    private static func isID(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 64 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// A link that can be kept and opened: an http or https address with a host, at most `maxLength` characters long,
    /// without the query items that only say who shared it. A Spotify URI becomes the address of its page. Nil for
    /// anything else, since the link ends up in the `href` of a page.
    static func clean(_ link: String?) -> String? {
        guard var text = link?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= maxLength else { return nil }
        if text.lowercased().hasPrefix("spotify:") {
            guard let uri = spotifyURI(from: text) else { return nil }
            let parts = uri.split(separator: ":")
            text = "https://open.spotify.com/\(parts[1])/\(parts[2])"
        }
        guard var components = URLComponents(string: text), let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil
        else { return nil }
        if let items = components.queryItems {
            let kept = items.filter { !Self.tracking.contains($0.name.lowercased()) && !$0.name.lowercased().hasPrefix("utm_") }
            if kept.count != items.count { components.queryItems = kept.isEmpty ? nil : kept }
        }
        guard let cleaned = components.string, cleaned.count <= maxLength else { return nil }
        return cleaned
    }

    private static let tracking: Set<String> = ["si", "feature", "pp", "fbclid", "igshid", "context"]

    // MARK: Sites

    enum Site: String, Codable, Sendable {
        case youtube, youtubeMusic, spotify, soundcloud, bandcamp, vimeo, other
    }

    static func site(of link: String) -> Site {
        if link.lowercased().hasPrefix("spotify:") { return .spotify }
        let host = (URLComponents(string: link.contains("://") ? link : "https://" + link)?.host ?? "").lowercased()
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        switch bare {
        case "music.youtube.com": return .youtubeMusic
        case "youtube.com", "m.youtube.com", "youtu.be": return .youtube
        case "open.spotify.com", "play.spotify.com": return .spotify
        case "soundcloud.com", "m.soundcloud.com": return .soundcloud
        case "vimeo.com": return .vimeo
        default: return bare == "bandcamp.com" || bare.hasSuffix(".bandcamp.com") ? .bandcamp : .other
        }
    }

    /// The name of a link's site, as the pages show it: YouTube Music, Spotify, SoundCloud, or the host of another site.
    static func name(of link: String) -> String {
        switch site(of: link) {
        case .youtubeMusic: return "YouTube Music"
        case .youtube: return "YouTube"
        case .spotify: return "Spotify"
        case .soundcloud: return "SoundCloud"
        case .bandcamp: return "Bandcamp"
        case .vimeo: return "Vimeo"
        case .other:
            let host = (URLComponents(string: link)?.host ?? "").lowercased()
            let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            return bare.isEmpty ? "Link" : bare
        }
    }

    // MARK: Pages on other sites

    static let noiseblendHome = "https://www.noiseblend.com"

    /// What a search for the subject looks for: the artist and the title, or the artist alone.
    static func query(_ subject: LinkSubject) -> String {
        let artist = subject.artist?.trimmingCharacters(in: .whitespaces) ?? ""
        let title = subject.title.trimmingCharacters(in: .whitespaces)
        switch subject.kind {
        case .artist: return title
        case .song, .album: return [artist, title].filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    static func youtubeSearch(_ query: String) -> String {
        "https://www.youtube.com/results?search_query=" + escape(query)
    }

    static func spotifySearch(_ query: String) -> String {
        "https://open.spotify.com/search/" + escape(query)
    }

    /// The page of a Spotify id on Spotify.
    static func spotifyPage(_ kind: LinkSubject.Kind, id: String) -> String {
        "https://open.spotify.com/\(kind == .song ? "track" : kind.rawValue)/\(id)"
    }

    /// The page of a Spotify id on Noiseblend: the albums close to a song, an album's songs, or an artist's albums.
    static func noiseblendPage(_ kind: LinkSubject.Kind, id: String) -> String {
        switch kind {
        case .song: "https://www.noiseblend.com/t/\(id)/albums"
        case .album: "https://www.noiseblend.com/album/\(id)"
        case .artist: "https://www.noiseblend.com/artist/\(id)"
        }
    }

    /// The Spotify id that the subject's source names, for a song or an album that was downloaded from Spotify.
    static func spotifyID(of subject: LinkSubject) -> String? {
        guard let source = subject.source, let uri = spotifyURI(from: source) else { return nil }
        let parts = uri.split(separator: ":").map(String.init)
        guard parts.count == 3, parts[1] == (subject.kind == .song ? "track" : subject.kind.rawValue) else { return nil }
        return parts[2]
    }

    /// The links that a page offers for `subject`, in this order: the page that it was downloaded from, then YouTube,
    /// Spotify and Noiseblend. YouTube and Spotify are searches until the page itself is known: from the subject's
    /// source, or from `found`, the Spotify id that Noiseblend gave before. With `lookups` (Noiseblend integration), a
    /// Spotify search becomes the page once Noiseblend names it, which happens when the link is opened, and Noiseblend
    /// is offered before its page is known. A link of the site that the subject came from isn't offered twice.
    static func links(for subject: LinkSubject, found: String? = nil, lookups: Bool) -> [OutLink] {
        var links: [OutLink] = []
        let source = clean(subject.source)
        let site = source.map { self.site(of: $0) }
        if let source { links.append(OutLink(kind: .source, title: name(of: source), url: source, search: false, resolvable: false)) }
        let query = query(subject)
        guard !query.isEmpty else { return links }
        if site != .youtube, site != .youtubeMusic {
            links.append(OutLink(kind: .youtube, title: "YouTube", url: youtubeSearch(query), search: true, resolvable: false))
        }
        let id = spotifyID(of: subject) ?? found
        if site != .spotify {
            if let id {
                links.append(OutLink(kind: .spotify, title: "Spotify", url: spotifyPage(subject.kind, id: id), search: false, resolvable: false))
            } else {
                links.append(OutLink(kind: .spotify, title: "Spotify", url: spotifySearch(query), search: true, resolvable: lookups))
            }
        }
        if let id {
            links.append(OutLink(kind: .noiseblend, title: "Noiseblend", url: noiseblendPage(subject.kind, id: id), search: false, resolvable: false))
        } else if lookups {
            links.append(OutLink(kind: .noiseblend, title: "Noiseblend", url: noiseblendHome, search: true, resolvable: true))
        }
        return links
    }

    /// The link that most songs of an album keep as the album's, or nil when they disagree, so the playlist that one
    /// song came from never stands for the album.
    static func albumSource(_ links: [String?]) -> String? {
        let known = links.compactMap { $0 }
        guard !known.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        for link in known { counts[link, default: 0] += 1 }
        guard let (best, count) = counts.max(by: { $0.value < $1.value }), count * 2 > known.count else { return nil }
        return best
    }

    /// A search that stays a search when it is opened. A Spotify search that Noiseblend may turn into the page counts as
    /// the page.
    static func isSearch(_ link: OutLink) -> Bool { link.search && !link.resolvable }

    /// ASCII letters, digits and `-._~` stay, everything else is percent-escaped, so a name with `&`, `+` or `é` stays
    /// one value of a valid link.
    static func escape(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private static let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
}

/// The links of files that were read once, by path, for as long as each file keeps its date: the song that plays,
/// for the HUD's menu and the phone's page of the song.
final class SourceLinkFiles: @unchecked Sendable {
    static let shared = SourceLinkFiles()

    private let lock = NSLock()
    private var files: [String: (modified: Date?, links: SourceLinks.Pair)] = [:]

    /// The links of a file that was read before, or nil. The file isn't looked at, so this is safe on the main thread.
    func cached(_ path: String) -> SourceLinks.Pair? {
        lock.withLock { files[path]?.links }
    }

    /// The links of a file, read again when its date changed. The file is looked at off the main thread, since it can
    /// be on a network volume.
    func read(_ path: String) async -> SourceLinks.Pair {
        await Task.detached(priority: .utility) { [self] in
            let modified = Self.modified(path)
            if let known = lock.withLock({ files[path] }), known.modified == modified { return known.links }
            let links = await SourceLinks.read(file: URL(fileURLWithPath: path))
            lock.withLock {
                if files.count > 200 { files.removeAll() }
                files[path] = (modified, links)
            }
            return links
        }.value
    }

    private static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}

/// What a page links to on other sites: a song, an album or an artist, by the names in its tags.
struct LinkSubject: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case song, album, artist }

    var kind: Kind
    /// The song's or the album's title, or the artist's name.
    var title: String
    var artist: String?
    /// The album of a song.
    var album: String?
    /// The length of a song in seconds, which Noiseblend compares with the songs that it finds.
    var duration: Double?
    /// The link that the song or the album was downloaded from.
    var source: String?

    static func song(_ title: String, artist: String?, album: String? = nil, duration: Double? = nil, source: String? = nil) -> LinkSubject {
        LinkSubject(kind: .song, title: title, artist: artist, album: album, duration: duration, source: source)
    }

    static func album(_ title: String, artist: String?, source: String? = nil) -> LinkSubject {
        LinkSubject(kind: .album, title: title, artist: artist, source: source)
    }

    static func artist(_ name: String) -> LinkSubject {
        LinkSubject(kind: .artist, title: name)
    }
}

/// A link of a page to another site.
struct OutLink: Codable, Hashable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable { case source, youtube, spotify, noiseblend }

    var kind: Kind
    /// The site's name, which the page shows: YouTube, Spotify, Noiseblend, or the site that the song came from.
    var title: String
    var url: String
    /// A search for the names, rather than the page of the song, the album or the artist.
    var search: Bool
    /// Noiseblend may name the page itself when the link is opened.
    var resolvable: Bool

    var id: String { kind.rawValue }
}
