import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

/// The tags of a song of an album that Add Album writes, the same on the Mac and on the iPhone.
struct AlbumTags: Codable, Equatable, Sendable {
    var title: String
    var artist: String?
    var album: String
    var albumArtist: String
    /// The song's place in the album, from 1.
    var track: Int
    var tracks: Int
    var disc = 1
    var discs = 1
    var year: Int?
    /// The page that the song was downloaded from and the link of its album, kept in the file.
    var links: SourceLinks.Pair?
    /// The album shows this song's cover (`TagEdit.Tags.albumCover`).
    var albumCover: Bool?
}

/// Names, numbers, file names and covers for Add Album, which downloads every song of an album from a link into the
/// synced folder. The Mac and the iPhone name the files the same way, so an album added on either lands at the same
/// paths, the way the albums already in the folder are laid out: `Artist/Album/01 Title.m4a`.
enum AlbumNames {
    /// The encoder written into every song that Muskey downloads, on the Mac and the iPhone. A Mac with Add downloads
    /// to Music on hands over only the songs that carry it.
    static let encoder = "Muskey"

    // MARK: Links

    enum LinkKind: Equatable, Sendable {
        /// An album of YouTube Music: `music.youtube.com/browse/MPREb_…`, or its playlist `list=OLAK5uy_…`.
        case youtubeMusicAlbum
        /// Any other YouTube playlist, which is taken as an album in its own order.
        case youtubePlaylist
        case spotifyAlbum
    }

    /// The kind of album that a link names, or nil for a link that isn't an album or a playlist. A YouTube Mix
    /// (`list=RD…`) has no end, so it isn't one.
    static func kind(of link: String) -> LinkKind? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uri = SpotifyLinks.uri(from: text) { return uri.hasPrefix("spotify:album:") ? .spotifyAlbum : nil }
        return switch SourceLinks.youtubeList(of: text) {
        case .album: .youtubeMusicAlbum
        case .playlist: .youtubePlaylist
        case nil: nil
        }
    }

    // MARK: Names

    /// An album's title without what YouTube Music puts before it.
    static func albumTitle(_ title: String) -> String {
        var title = title.trimmingCharacters(in: .whitespaces)
        for prefix in ["Album - ", "EP - ", "Single - "] where title.hasPrefix(prefix) { title = String(title.dropFirst(prefix.count)) }
        return title
    }

    /// `Artist - Topic`, `ArtistVEVO` and `Artist Official` name the artist.
    static func artistName(_ channel: String) -> String {
        var name = channel.trimmingCharacters(in: .whitespaces)
        for suffix in [" - Topic", "VEVO", " Official", " official"] where name.hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
        }
        return name.trimmingCharacters(in: .whitespaces)
    }

    /// A song's title without what video sites add to it: `(Official Video)`, `[HD]`, `(Lyrics)`. Versions like
    /// `(feat. X)`, `(Live)` and `(Remastered 2011)` stay part of the title, as they are in the library's albums.
    static func cleanTitle(_ title: String) -> String {
        let junk: Set<String> = ["official", "video", "audio", "lyric", "lyrics", "visualizer", "visualiser", "videoclip", "hd", "hq", "4k", "mv"]
        var kept = ""
        var rest = Substring(title)
        while let range = rest.range(of: #"\s*[\(\[][^\(\)\[\]]*[\)\]]"#, options: .regularExpression) {
            let found = rest[range]
            let words = found.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            kept += rest[..<range.lowerBound]
            if !words.contains(where: junk.contains) { kept += found }
            rest = rest[range.upperBound...]
        }
        kept += rest
        let trimmed = kept.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "-|–")))
        return trimmed.isEmpty ? title.trimmingCharacters(in: .whitespaces) : trimmed
    }

    /// The title and the artist of a video: `Artist - Title (Official Video)` on a video site, or the title and the
    /// channel. An album of YouTube Music names its songs plainly, with the artist as the channel, and its titles are
    /// kept as they are (`plain`), since a dash there belongs to the title.
    ///
    /// Channels of live sessions and labels name the artist in the title and the show next to it:
    /// `MIRA VALE | HARBOUR SESSIONS` on a TV channel is a song by Mira Vale, and `June Harlow - Slow Signal | A COLORS
    /// SHOW` is Slow Signal (A COLORS SHOW). The channel names the artist only when the title doesn't, and an artist of
    /// the library that the title names wins, in the library's spelling.
    static func song(title: String, channel: String?, plain: Bool = false) -> (title: String, artist: String?) {
        let owner = channel.map(artistName).flatMap { $0.isEmpty ? nil : $0 }
        guard !plain else { return (cleanTitle(title), owner) }
        func isOwner(_ part: String) -> Bool { owner.map { LyricsFinder.sameArtist(part, $0) } ?? false }
        func named(_ part: String) -> Bool { knownArtist(part) != nil }
        // Pieces like `Official Video` say nothing about the song.
        var parts = pieces(of: title, at: [" | ", " ｜ ", " // ", " • "])
        let useful = parts.filter { namesSeries($0) || !isJunk($0) }
        if !useful.isEmpty { parts = useful }
        // A colon parts the artist from a show only when one side names it: `Mira Vale: Tiny Desk Concert`.
        if parts.count == 1, let colon = parts[0].range(of: ": ") {
            let sides = [parts[0][..<colon.lowerBound], parts[0][colon.upperBound...]].map { $0.trimmingCharacters(in: .whitespaces) }
            if !sides.contains(where: \.isEmpty), sides.contains(where: namesSeries), !sides.allSatisfy(namesSeries) { parts = sides }
        }
        var artist: String?
        var song: String?
        var shows: [String] = []
        if let main = parts.first(where: { dash(in: $0) != nil }), let dash = dash(in: main) {
            let before = main[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
            let after = main[dash.upperBound...].trimmingCharacters(in: .whitespaces)
            // `Title - Artist` gives itself away by the channel's name or an artist of the library after the dash, and a
            // show before it: `Harbour Sessions - Mira Vale`.
            let swapped = (isOwner(after) && !isOwner(before)) || (named(after) && !named(before))
                || (namesSeries(before) && !namesSeries(after) && !named(before))
            artist = swapped ? after : before
            song = swapped ? before : after
            // The other pieces name a show, which stays with the title, or the channel, which goes.
            shows = parts.filter { $0 != main && namesSeries($0) }
        } else if parts.count > 1 {
            // `ARTIST | SHOW`, `Artist | Title` or `Title | Artist`: the show stays with the title, and the artist is
            // the piece that names an artist of the library or the channel, or else the first one.
            let rest = parts.filter { !namesSeries($0) || named($0) }
            let names = rest.isEmpty ? parts : rest
            shows = rest.isEmpty ? [] : parts.filter { !rest.contains($0) }
            let found = names.first(where: named) ?? names.first(where: isOwner) ?? names[0]
            artist = found
            song = names.first { $0 != found }
        } else if let lead = leadingArtist(in: parts[0]), owner.map({ knownArtist($0) == nil }) ?? true {
            artist = lead.artist
            shows = [lead.rest]
        } else {
            artist = owner
            song = parts[0]
        }
        // A title in capitals, as channels of sessions write them, gets the usual capitals.
        let letters = title.filter(\.isLetter)
        let shouts = !letters.isEmpty && letters == letters.uppercased() && letters != letters.lowercased()
        let cased = { (text: String) in shouts ? displayCase(text) : text }
        let show = shows.map { cased(cleanTitle($0)) }.joined(separator: " ")
        var name = song.map { cased(cleanTitle($0)) } ?? ""
        if !show.isEmpty {
            let shown = LyricsFinder.normalized(name).contains(LyricsFinder.normalized(show))
            name = name.isEmpty ? show : shown ? name : "\(name) (\(show))"
        }
        if name.isEmpty { name = cleanTitle(title) }
        return (name, artist.map { knownArtist($0) ?? cased($0) })
    }

    /// The text between the separators, without empty pieces.
    private static func pieces(of text: String, at separators: [String]) -> [String] {
        var parts = [text]
        for separator in separators {
            parts = parts.flatMap { $0.components(separatedBy: separator) }
        }
        let kept = parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return kept.isEmpty ? [text] : kept
    }

    /// The dash between the artist and the title.
    private static func dash(in text: String) -> Range<String.Index>? {
        let found = [" - ", " – ", " — "].compactMap { text.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
        guard let found, !text[..<found.lowerBound].trimmingCharacters(in: .whitespaces).isEmpty,
              !text[found.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        return found
    }

    /// The words of what video sites add to a title, as in `(Official Video)`.
    private static let junkWords: Set<String> = ["official", "video", "audio", "lyric", "lyrics", "visualizer", "visualiser", "videoclip", "hd", "hq", "4k", "mv"]

    private static func words(_ text: String) -> [String] {
        text.lowercased().folding(options: .diacriticInsensitive, locale: nil).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// A piece of a video's title like `Official Music Video` or `4K`, with no other words.
    private static func isJunk(_ text: String) -> Bool {
        let found = words(text)
        return !found.isEmpty && found.allSatisfy { junkWords.contains($0) || $0 == "music" || $0 == "clip" }
    }

    /// Words that name a show, a series of sessions or a live recording, which a channel writes next to the artist and
    /// the song in a video's title.
    private static let seriesWords = [
        "session", "sessions", "live", "concert", "unplugged", "tiny desk", "colors show", "kexp", "audiotree", "sofar",
        "jam in the van", "take away show", "blogotheque", "mahogany", "vevo dscvr", "full set", "full performance",
        "showcase", "in studio", "live lounge", "livestream",
    ]

    /// Whether a piece of a video's title names a show or a session rather than a song or an artist.
    static func namesSeries(_ text: String) -> Bool {
        let joined = " " + words(text).joined(separator: " ") + " "
        return seriesWords.contains { joined.contains(" \($0) ") }
    }

    /// A name in capitals, like `MIRA VALE`, in the usual capitals: `Mira Vale`. A single word stays as it is, since
    /// bands like MGMT and ABBA write their names that way, and so do words of two letters, like DJ.
    static func displayCase(_ name: String) -> String {
        let parts = name.split(separator: " ")
        let letters = name.filter(\.isLetter)
        guard parts.count >= 2, !letters.isEmpty, letters == letters.uppercased(), letters != letters.lowercased() else { return name }
        return parts.map { word in
            word.count <= 2 ? String(word) : word.prefix(1).uppercased() + word.dropFirst().lowercased()
        }.joined(separator: " ")
    }

    // MARK: Artists of the library

    /// The artists of the library, by their name in `LyricsFinder.normalized` form, in the spelling the library writes
    /// them. A video's title that names one of them gives away its artist.
    private static let known = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    /// Remembers the artists of the library, for telling the artist of a video apart from its channel and its show.
    static func rememberArtists(_ artists: some Sequence<String>) {
        var names: [String: String] = [:]
        for artist in artists {
            let key = LyricsFinder.normalized(artist)
            if key.count >= 3, names[key] == nil { names[key] = artist }
        }
        known.withLock { $0 = names }
    }

    static var knowsArtists: Bool { known.withLock { !$0.isEmpty } }

    /// The library's spelling of an artist that the text names, or nil.
    static func knownArtist(_ text: String) -> String? {
        let key = LyricsFinder.normalized(text)
        guard key.count >= 3 else { return nil }
        return known.withLock { $0[key] }
    }

    /// An artist of the library at the start of a title that names a show after it, with no dash or separator between
    /// them: `Mira Vale Harbour Sessions`.
    private static func leadingArtist(in title: String) -> (artist: String, rest: String)? {
        let parts = title.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        for count in stride(from: min(5, parts.count - 1), through: 1, by: -1) {
            let rest = parts[count...].joined(separator: " ")
            guard namesSeries(rest), let artist = knownArtist(parts[..<count].joined(separator: " ")) else { continue }
            return (artist, rest)
        }
        return nil
    }

    // MARK: Files

    /// A name for a file or a folder: the characters that a Mac or another system can't hold in a name become `_`,
    /// as in the library's albums (`The 20_20 Experience`), and a name never starts with a dot, which would hide it.
    static func safeName(_ name: String) -> String {
        var safe = String(name.map { "/\\:*?\"<>|".contains($0) || $0.isNewline ? "_" : $0 })
        safe = safe.trimmingCharacters(in: .whitespaces)
        if safe.hasPrefix(".") { safe = "_" + safe.dropFirst() }
        if safe.isEmpty { return "_" }
        // A name holds at most 255 bytes, and the number and the extension come with it.
        while safe.utf8.count > 200 { safe.removeLast() }
        return safe.trimmingCharacters(in: .whitespaces)
    }

    /// `01 Title.m4a`, `1-01 Title.m4a` on an album of several discs, or `Title.m4a` without a number.
    static func fileName(title: String, track: Int?, disc: Int = 1, discs: Int = 1, ext: String = "m4a") -> String {
        var number = ""
        if let track, track > 0 {
            number = discs > 1 ? "\(disc)-" + String(format: "%02d ", track) : String(format: "%02d ", track)
        }
        return safeName(number + title) + "." + ext
    }

    /// The song files of an album's folder, without the hidden files that a write leaves while it runs.
    static func songFiles(in folder: URL) -> [URL] {
        let audio: Set<String> = ["m4a", "mp4", "mp3", "aac", "flac", "wav", "aif", "aiff", "opus", "ogg"]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return files.filter { audio.contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The highest track number of an album's folder, read from the names of its files (`07 Song.m4a`, `2-07 Song.m4a`),
    /// or the number of songs when no file has one.
    static func lastTrack(in folder: URL) -> Int {
        lastTrack(of: songFiles(in: folder))
    }

    /// The highest track number in the names of the files, or their number when no name has one.
    static func lastTrack(of files: [URL]) -> Int {
        let numbers = files.compactMap { file -> Int? in
            let name = file.lastPathComponent
            guard let match = name.range(of: "^([0-9]+-)?[0-9]{1,3} ", options: .regularExpression) else { return nil }
            let number = name[match].split(separator: "-").last.map { $0.trimmingCharacters(in: .whitespaces) }
            return number.flatMap { Int($0) }
        }
        return numbers.max() ?? files.count
    }

    /// The folder of an album inside the synced folder: `Artist/Album`.
    static func folder(albumArtist: String, album: String) -> String {
        safeName(albumArtist.isEmpty ? "Unknown Artist" : albumArtist) + "/" + safeName(album.isEmpty ? "Unknown Album" : album)
    }

    /// The folder of an album in the Downloads folder, where a Mac without a synced folder puts it: `Artist - Album`.
    static func downloadsFolder(albumArtist: String, album: String) -> String {
        safeName([albumArtist, album].filter { !$0.isEmpty }.joined(separator: " - "))
    }

    /// The album's artist: the one that at least half of the songs share, the owner of the list otherwise (a channel
    /// without its ` - Topic`), and Various Artists for a playlist of many artists without an owner.
    static func albumArtist(_ artists: [String?], owner: String?) -> String {
        var counts: [String: (count: Int, name: String)] = [:]
        for artist in artists.compactMap({ $0 }) where !artist.isEmpty {
            let key = LyricsFinder.normalized(artist)
            counts[key] = ((counts[key]?.count ?? 0) + 1, counts[key]?.name ?? artist)
        }
        if let top = counts.values.max(by: { $0.count < $1.count }), top.count * 2 >= artists.count { return top.name }
        if let owner = owner.map(artistName), !owner.isEmpty { return owner }
        return "Various Artists"
    }

    /// The year that most songs of the album were released in.
    static func year(_ years: [Int?]) -> Int? {
        let counts = Dictionary(years.compactMap { $0 }.filter { $0 > 1800 }.map { ($0, 1) }, uniquingKeysWith: +)
        return counts.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key
    }

    /// The year of an album from the pages of its songs: the year that most pages say their song came out in, or when
    /// no page says, the year that most of the videos were uploaded in. Upload years never outvote release years.
    static func albumYear(_ pages: [PageDates?]) -> Int? {
        year(pages.map { $0?.released }) ?? year(pages.map { $0?.uploaded })
    }

    // MARK: Years

    /// The year of a date as pages and Spotify write it: `2023`, `2023-03-14`, `2023-03`, or yt-dlp's `20230314`. Nil
    /// for any other text, and for a year before 1800 or after next year.
    static func year(of date: String?) -> Int? {
        guard let date = date?.trimmingCharacters(in: .whitespaces), date.count >= 4 else { return nil }
        let digit = { (c: Character) in c.isASCII && c.isNumber }
        let head = date.prefix(4), rest = date.dropFirst(4)
        guard head.allSatisfy(digit), rest.isEmpty || rest.first == "-" || (rest.count == 4 && rest.allSatisfy(digit)) else { return nil }
        return plausibleYear(Int(head))
    }

    /// The year, when it can be the year of a song: from 1800 to next year.
    static func plausibleYear(_ year: Int?) -> Int? {
        guard let year else { return nil }
        let next = Calendar(identifier: .gregorian).component(.year, from: Date()) + 1
        return (1800 ... next).contains(year) ? year : nil
    }

    // MARK: Matching

    /// A song's title in letters and digits only, without what streaming sites add to it, for telling whether the
    /// library has the song already.
    static func matchKey(_ title: String, artist: String) -> String {
        let cleaned = LyricsFinder.clean(title, artist: artist).title
        return LyricsFinder.normalized(cleaned.isEmpty ? title : cleaned)
    }

    /// The same song: the same cleaned title and the same first artist. A song without an artist matches by title.
    static func sameSong(_ a: (title: String, artist: String?), _ b: (title: String, artist: String?)) -> Bool {
        let x = matchKey(a.title, artist: a.artist ?? ""), y = matchKey(b.title, artist: b.artist ?? "")
        guard !x.isEmpty, x == y else { return false }
        guard let first = a.artist, !first.isEmpty, let second = b.artist, !second.isEmpty else { return true }
        return LyricsFinder.sameArtist(first, second)
    }

    /// The songs of a library by their match keys, so that each song of an album is looked up once, as `sameSong`
    /// tells it, instead of being compared with every song of the library: a playlist of hundreds of songs against a
    /// library of thousands would clean up millions of titles.
    struct Known: Sendable {
        private var artists: [String: [(artist: String?, index: Int)]] = [:]

        init(_ songs: [(title: String, artist: String?)]) {
            for (index, song) in songs.enumerated() {
                let key = matchKey(song.title, artist: song.artist ?? "")
                if !key.isEmpty { artists[key, default: []].append((song.artist, index)) }
            }
        }

        func contains(_ song: (title: String, artist: String?)) -> Bool { match(song) != nil }

        /// The place in the list that `init` took of a song that is the same as `song`, nil when none is.
        func match(_ song: (title: String, artist: String?)) -> Int? {
            let key = matchKey(song.title, artist: song.artist ?? "")
            guard !key.isEmpty, let known = artists[key] else { return nil }
            return known.first { entry in
                guard let artist = entry.artist, !artist.isEmpty, let other = song.artist, !other.isEmpty else { return true }
                return LyricsFinder.sameArtist(artist, other)
            }?.index
        }
    }

    /// A video that a search found for a song.
    struct Candidate: Equatable, Sendable {
        var title: String
        var channel: String?
        var duration: Double?
        var link: String
    }

    /// Words that mark another recording of a song, unless the song's own title has them too.
    private static let otherVersions = ["live", "cover", "remix", "karaoke", "instrumental", "sped", "slowed", "reverb", "acoustic", "8d", "nightcore",
                                        "extended", "edit", "mix", "lyrics"]

    /// The search result that is the same recording as a song of known length: no more than `tolerance` seconds
    /// longer or shorter, with the song's title in its title. Among those, an upload of the artist (`Artist - Topic`,
    /// the artist's channel) and the closest length come first, and a live take, a cover or a remix that the song's
    /// title doesn't name come last.
    static func pick(_ candidates: [Candidate], title: String, artist: String?, duration: Double?, tolerance: Double = 4) -> Candidate? {
        let wanted = LyricsFinder.normalized(LyricsFinder.clean(title, artist: artist ?? "").title)
        let words = Set(title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        let firstArtist = artist ?? ""
        var best: (score: Double, candidate: Candidate)?
        for candidate in candidates {
            let seen = LyricsFinder.normalized(candidate.title)
            guard !wanted.isEmpty, seen.contains(wanted) else { continue }
            var score = 0.0
            if let duration {
                guard let length = candidate.duration else { continue }
                let off = abs(length - duration)
                guard off <= tolerance else { continue }
                score += off
            }
            let theirs = Set(candidate.title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            if otherVersions.contains(where: { theirs.contains($0) && !words.contains($0) }) { score += 20 }
            let official = candidate.channel.map { $0.hasSuffix(" - Topic") || (!firstArtist.isEmpty && LyricsFinder.sameArtist(artistName($0), firstArtist)) } ?? false
            if !official { score += 2 }
            if best == nil || score < best!.score { best = (score, candidate) }
        }
        return best?.candidate
    }

    /// For each song of a Spotify album, the song of a YouTube Music album with the same title and length, by
    /// index. Nil when fewer than half of the songs are found there, so that album is another one.
    static func matchAlbum(_ songs: [(title: String, duration: Double?)], to entries: [Candidate], tolerance: Double = 4) -> [Int: Candidate]? {
        var found: [Int: Candidate] = [:]
        var used = Set<String>()
        for (index, song) in songs.enumerated() {
            let wanted = LyricsFinder.normalized(LyricsFinder.clean(song.title, artist: "").title)
            let matches = entries.filter { entry in
                guard !used.contains(entry.link) else { return false }
                let seen = LyricsFinder.normalized(LyricsFinder.clean(entry.title, artist: "").title)
                guard !wanted.isEmpty, seen == wanted || seen.contains(wanted) || wanted.contains(seen) else { return false }
                guard let duration = song.duration, let length = entry.duration else { return true }
                return abs(length - duration) <= tolerance
            }
            let closest = matches.min { abs(($0.duration ?? 0) - (song.duration ?? 0)) < abs(($1.duration ?? 0) - (song.duration ?? 0)) }
            if let closest {
                found[index] = closest
                used.insert(closest.link)
            }
        }
        return found.count * 2 >= songs.count ? found : nil
    }

    // MARK: Covers

    /// The side of the covers that Add Album writes, as the covers of the albums in the library.
    static let coverSide = 800

    /// Spotify names its sizes of a cover by the start of the picture's ID: 640 points for `ab67616d0000b273`.
    static func largeSpotifyCover(_ address: String) -> String {
        address.replacingOccurrences(of: "ab67616d00001e02", with: "ab67616d0000b273").replacingOccurrences(of: "ab67616d00004851", with: "ab67616d0000b273")
    }

    /// The pictures of the video that a song downloads from, the best first. The songs of a playlist come from many
    /// albums, so each one takes the picture of its video rather than one for the whole playlist.
    static func videoCovers(of link: String?) -> [String] {
        guard let id = PlaylistFeed.videoID(of: link) else { return [] }
        return ["maxresdefault", "hq720", "sddefault", "hqdefault"].map { "https://i.ytimg.com/vi/\(id)/\($0).jpg" }
    }

    /// The picture is one that YouTube keeps for a video. A playlist without a picture of its own shows its first video's.
    static func isVideoCover(_ address: String) -> Bool {
        let path = URLComponents(string: address)?.path ?? ""
        return path.hasPrefix("/vi/") || path.hasPrefix("/vi_webp/")
    }

    /// The cover that tags hold: the square in the middle of the picture (a video's thumbnail is 16:9, with the
    /// album's cover in its middle), at most `coverSide` pixels on a side, as JPEG.
    static func coverJPEG(_ data: Data, side: Int = coverSide) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        let square = min(width, height)
        let crop = CGRect(x: (width - square) / 2, y: (height - square) / 2, width: square, height: square)
        guard let cropped = image.cropping(to: crop) else { return nil }
        let target = min(square, side)
        guard let context = CGContext(data: nil, width: target, height: target, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: target, height: target))
        guard let scaled = context.makeImage() else { return nil }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, scaled, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return out as Data
    }

    // MARK: Tags

    /// The tags of an M4A for a song of an album, as iTunes writes them, so Music, Finder and Muskey read the same
    /// track numbers.
    static func metadata(_ tags: AlbumTags, cover: Data?) -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: (any NSCopying & NSObjectProtocol)?, type: CFString? = nil) -> AVMetadataItem? {
            guard let value else { return nil }
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            if let type { item.dataType = type as String }
            return item
        }
        // A number and a count as big-endian 16-bit values after two bytes of padding.
        func pair(_ number: Int, _ count: Int, length: Int) -> NSData {
            var bytes = [UInt8](repeating: 0, count: length)
            bytes[2] = UInt8(clamping: number >> 8)
            bytes[3] = UInt8(clamping: number & 0xFF)
            bytes[4] = UInt8(clamping: count >> 8)
            bytes[5] = UInt8(clamping: count & 0xFF)
            return Data(bytes) as NSData
        }
        let text = { (value: String?) in value.flatMap { $0.isEmpty ? nil : $0 as NSString } }
        return [
            item(.iTunesMetadataSongName, text(tags.title)),
            item(.iTunesMetadataArtist, text(tags.artist ?? tags.albumArtist)),
            item(.iTunesMetadataAlbumArtist, text(tags.albumArtist)),
            item(.iTunesMetadataAlbum, text(tags.album)),
            item(.iTunesMetadataReleaseDate, tags.year.map { String($0) as NSString }),
            item(.iTunesMetadataTrackNumber, pair(tags.track, tags.tracks, length: 8), type: kCMMetadataBaseDataType_RawData),
            item(.iTunesMetadataDiscNumber, pair(tags.disc, tags.discs, length: 6), type: kCMMetadataBaseDataType_RawData),
            item(.iTunesMetadataCoverArt, cover as NSData?, type: kCMMetadataBaseDataType_JPEG),
            item(.iTunesMetadataEncodingTool, encoder as NSString),
        ].compactMap { $0 } + SourceLinks.items(tags.links) + (tags.albumCover == true ? [TagEdit.albumCoverMark()] : [])
    }

    // MARK: Writing

    /// Writes the audio into an M4A at `target` with the album's tags and cover, without encoding it again: the DASH
    /// M4A from YouTube reads as twice its length until it is written again. The audio of a video is converted to AAC.
    /// The file is written under a hidden name next to `target` and then renamed, so the folder sync never sends half
    /// a file.
    static func write(_ source: URL, tags: AlbumTags, cover: Data?, to target: URL) async -> URL? {
        await write(source, metadata: metadata(tags, cover: cover), to: target)
    }

    /// Writes the audio into an M4A at `target` with these tags, as `write(_:tags:cover:to:)` does, for a song that
    /// isn't part of an album.
    static func write(_ source: URL, metadata items: [AVMetadataItem], to target: URL) async -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hidden = target.deletingLastPathComponent().appending(path: ".muskey-\(UUID().uuidString).m4a")
        defer { try? fm.removeItem(at: hidden) }
        let asset = AVURLAsset(url: source)
        let video = ((try? await asset.loadTracks(withMediaType: .video)) ?? []).isEmpty == false
        // An M4A takes AAC as it is. Other audio, like the MP3 that yt-dlp downloads without ffmpeg, can't be copied
        // into one and is encoded instead.
        var written = false
        for preset in video ? [AVAssetExportPresetAppleM4A] : [AVAssetExportPresetPassthrough, AVAssetExportPresetAppleM4A] where !written {
            guard let export = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            export.metadata = items
            try? fm.removeItem(at: hidden)
            written = (try? await export.export(to: hidden, as: .m4a)) != nil
        }
        guard written else { return nil }
        let final = unique(target)
        do { try fm.moveItem(at: hidden, to: final) } catch { return nil }
        return final
    }

    /// The file lies in the folder, also when one of them is named through a symbolic link.
    static func isFile(_ file: URL, in folder: URL) -> Bool {
        TagEdit.resolved(file).path.hasPrefix(TagEdit.resolved(folder).path + "/")
    }

    /// The videos that the songs in the folder of an album were downloaded from.
    static func videos(in folder: URL) async -> Set<String> {
        var videos = Set<String>()
        for file in songFiles(in: folder) {
            if let id = PlaylistFeed.videoID(of: await SourceLinks.read(file: file).song) { videos.insert(id) }
        }
        return videos
    }

    /// The album has a clone of the library's `copy`, maybe under a title that was changed since.
    static func hasClone(of copy: URL, in folder: URL) -> Bool {
        guard let offset = FileClone.audioOffset(copy) else { return false }
        return songFiles(in: folder).contains { FileClone.sharesBlock(copy, $0, at: offset) }
    }

    /// Writes a song that the library has into an album as a clone of the library's copy, with the album's tags and
    /// cover written into the clone, so the two share their audio on disk (`FileClone`). A full copy on a disk that
    /// can't clone. Nil when the copy's tags can't be written, like those of a FLAC.
    static func clone(_ copy: URL, tags: AlbumTags, cover: Data?, to target: URL) async -> URL? {
        let fm = FileManager.default
        let ext = copy.pathExtension.lowercased()
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hidden = target.deletingLastPathComponent().appending(path: ".muskey-\(UUID().uuidString).\(ext)")
        defer { try? fm.removeItem(at: hidden) }
        do { try FileClone.clone(copy, to: hidden) } catch { return nil }
        guard let old = try? await TagEdit.read(hidden), old.editable else { return nil }
        // A song of an album is neither a single nor a track of a recording session, and it gave its cover to the album
        // that it was in.
        let change = TagEdit.Change(title: tags.title, artist: tags.artist ?? tags.albumArtist, albumArtist: tags.albumArtist, album: tags.album,
                                    track: tags.track, trackCount: tags.tracks, disc: tags.disc, discCount: tags.discs,
                                    year: tags.year.map(String.init), link: tags.links?.song ?? "", albumLink: tags.links?.album ?? "",
                                    shelf: old.shelf == nil ? nil : "", session: old.session == nil ? nil : "",
                                    albumCover: tags.albumCover ?? (old.albumCover == nil ? nil : false), shelfCover: old.shelfCover == nil ? nil : false,
                                    albumPicture: old.albumPicture == nil ? nil : Data(), cover: cover)
        do { try await TagWriter.write(change, to: hidden, tags: old, playing: false) } catch { return nil }
        let final = unique(target.deletingPathExtension().appendingPathExtension(ext))
        do { try fm.moveItem(at: hidden, to: final) } catch { return nil }
        return final
    }

    /// `01 Song.m4a`, or `01 Song 2.m4a` when that is taken.
    static func unique(_ url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let folder = url.deletingLastPathComponent(), stem = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        for number in 2 ... 999 {
            let candidate = folder.appending(path: "\(stem) \(number).\(ext)")
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return folder.appending(path: "\(stem) \(UUID().uuidString.prefix(6)).\(ext)")
    }
}

/// The dates that yt-dlp gives for a page, as its JSON names them (`--write-info-json`, `--dump-single-json`, or a
/// `--print` of these fields), for the year of a downloaded song. Each field is read on its own, so a field of another
/// type is left out instead of failing the whole read.
struct PageDates: Codable, Equatable, Sendable {
    var releaseYear: Int?
    /// `20230314`, when the song came out, which music sites and labels give.
    var releaseDate: String?
    /// `20230314`, when the video was uploaded, which can be years after the song came out.
    var uploadDate: String?

    enum CodingKeys: String, CodingKey {
        case releaseYear = "release_year"
        case releaseDate = "release_date"
        case uploadDate = "upload_date"
    }

    init(releaseYear: Int? = nil, releaseDate: String? = nil, uploadDate: String? = nil) {
        self.releaseYear = releaseYear
        self.releaseDate = releaseDate
        self.uploadDate = uploadDate
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String? {
            if let text = try? values.decodeIfPresent(String.self, forKey: key) { return text }
            return (try? values.decodeIfPresent(Int.self, forKey: key)).flatMap { $0.map(String.init) }
        }
        releaseYear = (try? values.decodeIfPresent(Int.self, forKey: .releaseYear)) ?? text(.releaseYear).flatMap { Int($0) }
        releaseDate = text(.releaseDate)
        uploadDate = text(.uploadDate)
    }

    /// The dates in yt-dlp's JSON about a page, or nil when it isn't JSON.
    static func read(_ json: Data) -> PageDates? {
        try? JSONDecoder().decode(PageDates.self, from: json)
    }

    /// The year that the page says the song came out in: its release year, or else its release date.
    var released: Int? { AlbumNames.plausibleYear(releaseYear) ?? AlbumNames.year(of: releaseDate) }
    /// The year that the video was uploaded in.
    var uploaded: Int? { AlbumNames.year(of: uploadDate) }
    /// The release year, the release date, then the upload date.
    var year: Int? { released ?? uploaded }
}
