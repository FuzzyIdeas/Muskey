import Foundation

/// Songs taken out of the albums that Muskey added from a YouTube playlist, and songs added to them, on the Mac and on
/// the iPhone. The songs of such an album keep the playlist's link as their album's link (`TagEdit.albumLinkKey`), and
/// that link marks the album as a playlist wherever its files go, also through the folder sync.
enum PlaylistSongs {
    /// A playlist album, as the songs of an album say it through the link that most of them keep: a YouTube playlist
    /// that isn't an album of YouTube Music.
    nonisolated static func isPlaylist(_ link: String?) -> Bool {
        guard let link, !link.isEmpty else { return false }
        return SourceLinks.youtubeList(of: link) == .playlist
    }

    /// The songs are the songs of one playlist: each of them has the same playlist as the link of its album.
    nonisolated static func arePlaylist(_ albumLinks: [String?]) -> Bool {
        guard let first = albumLinks.first, let link = first, isPlaylist(link) else { return false }
        return albumLinks.allSatisfy { $0 == link }
    }

    /// Take Out of Playlist, Add to Playlist, or Move to Playlist, which adds the songs and then moves the originals to
    /// the Trash.
    enum Action: String, Codable, Sendable {
        case takeOut
        case add
        case move

        /// The SF Symbol of the action, the same in every menu and bar on the Mac and the iPhone. Each has a different
        /// outline, since `text.badge.plus` and `text.badge.minus` look the same at the bar's 12 points.
        nonisolated var icon: String {
            switch self {
            case .takeOut: "rectangle.portrait.and.arrow.right"
            case .add: "plus.square.on.square"
            case .move: "arrow.right.square"
            }
        }
    }

    // MARK: Take out

    /// The Album mark for the one song that a playlist keeps after the others were taken out. The only song of an
    /// album goes to its artist's Singles, and the mark keeps the playlist an album that songs can be added to again.
    nonisolated static let keepsAlbum = TagEdit.Change(shelf: AlbumShelfMark.album.rawValue)

    /// The change that takes a song out of its playlist. The playlist's album, album artist, numbers and link go, and so
    /// does a Single, Live or Album mark, so the library's rule decides where the song goes: under the album that
    /// Noiseblend knows the song from once the library has four of its songs, and on its artist's Singles or Live
    /// otherwise, as a song downloaded alone does.
    nonisolated static func takeOut(found: TagEdit.Change?) -> TagEdit.Change {
        var change = TagEdit.Change(albumArtist: "", album: "", track: 0, trackCount: 0, disc: 0, discCount: 0, albumLink: "", shelf: "",
                                    albumCover: false)
        guard let album = found?.album?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty else { return change }
        change.album = album
        if let track = found?.track, track > 0 { change.track = track }
        if let count = found?.trackCount, count > 0 { change.trackCount = count }
        if let disc = found?.disc, disc > 0 { change.disc = disc }
        if let discs = found?.discCount, discs > 0 { change.discCount = discs }
        return change
    }

    /// The album that a song of a playlist comes from, as Noiseblend matches it, while the Noiseblend integration is on.
    /// The playlist's album, album artist and number stay out of the question, since they name the playlist.
    static func foundAlbum(of url: URL, tags: TagEdit.Tags) async -> TagEdit.Change? {
        guard OnlineLinks.allowed else { return nil }
        var asked = tags
        asked.album = nil
        asked.albumArtist = nil
        asked.track = nil
        asked.trackCount = nil
        let name = TagSuggest.fileName(url, track: nil).title
        return await NoiseblendMatch.shared.match(tags: asked, page: nil, fileName: name)?.change
    }

    /// A song that the library keeps outside the playlist, which taking the playlist's copy out would put twice in the
    /// same album. The playlist's copy is then moved to the Trash instead.
    struct Copy: Sendable {
        let url: URL
        let title: String
        let artist: String?
        /// In seconds, 0 when unknown.
        let duration: Double
        /// The page that the song was downloaded from.
        var link: String? = nil
        /// The playlist shows this song's cover.
        var albumCover = false
    }

    /// The other copy of `song` among `others`: a clone that shares its audio with it on disk, a song downloaded from
    /// the same page, or the same title and artist within a second of the same length.
    nonisolated static func twin(of song: Copy, among others: [Copy]) -> URL? {
        let path = song.url.standardizedFileURL.path
        let offset = FileClone.audioOffset(song.url)
        for other in others where other.url.standardizedFileURL.path != path {
            if let link = song.link, !link.isEmpty, other.link == link { return other.url }
            guard AlbumNames.sameSong((song.title, song.artist), (other.title, other.artist)) else { continue }
            if let offset, FileClone.sharesBlock(song.url, other.url, at: offset) { return other.url }
            if song.duration > 0, other.duration > 0, abs(song.duration - other.duration) <= 1 { return other.url }
        }
        return nil
    }

    // MARK: Add

    /// The playlist that songs are added to.
    struct Target: Sendable {
        let title: String
        /// The album artist that the playlist's songs keep: whoever made the playlist.
        let artist: String
        let link: String
        let folder: URL
    }

    /// The tags of a song added to a playlist as the track after `last`: the playlist's album, album artist and link,
    /// with the song's own title, artist, year and page. `tracks` is the playlist's new count.
    nonisolated static func tags(of tags: TagEdit.Tags, file: URL, in playlist: Target, track: Int, tracks: Int) -> AlbumTags {
        let title = tags.title.flatMap { $0.isEmpty ? nil : $0 } ?? TagSuggest.fileName(file, track: nil).title
        return AlbumTags(title: title, artist: tags.artist.flatMap { $0.isEmpty ? nil : $0 }, album: playlist.title, albumArtist: playlist.artist,
                         track: track, tracks: tracks, year: tags.year.flatMap { Int($0.prefix(4)) },
                         links: SourceLinks.Pair(song: tags.link ?? "", album: playlist.link))
    }

    /// Adds songs to a playlist as clones that keep the playlist's tags and their own covers, numbered after its last track, so
    /// the songs stay where they were too. A song that the playlist has already is skipped. Returns the files written,
    /// and the songs that the playlist had already.
    ///
    /// A song without a cover takes the playlist's. The number, that cover and the songs it has come from the playlist's songs, not from the files of its folder: on
    /// the iPhone, a song taken out of the playlist keeps its file in that folder.
    ///
    /// `after` is the highest track number of the playlist's songs that have no file here, such as those only on the Mac.
    static func add(_ files: [URL], to playlist: Target, has: [Copy], after: Int = 0) async -> Added {
        var cover: Data?
        if let first = has.first(where: \.albumCover) ?? has.first { cover = await TagEdit.cover(of: first.url) }
        var last = max(AlbumNames.lastTrack(of: has.map(\.url)), after)
        let mine = Set(has.map { TagEdit.resolved($0.url).path })
        var known = has
        var added = Added()
        for file in files {
            guard let tags = try? await TagEdit.read(file) else {
                added.failed += 1
                continue
            }
            let copy = Copy(url: file, title: tags.title ?? TagSuggest.fileName(file, track: nil).title, artist: tags.artist, duration: tags.duration,
                            link: tags.link)
            if mine.contains(TagEdit.resolved(file).path) {
                added.already += 1
                added.own += 1
                continue
            }
            if let twin = twin(of: copy, among: known) {
                added.already += 1
                added.placed.append((file, twin))
                continue
            }
            let track = last + 1
            let album = Self.tags(of: tags, file: file, in: playlist, track: track, tracks: last + files.count - added.already - added.failed)
            let target = playlist.folder.appending(path: AlbumNames.fileName(title: album.title, track: track, ext: file.pathExtension.lowercased()))
            guard let clone = await AlbumNames.clone(file, tags: album, cover: tags.hasCover ? nil : cover, to: target) else {
                added.failed += 1
                continue
            }
            last = track
            added.written.append(clone)
            added.placed.append((file, clone))
            known.append(Copy(url: clone, title: copy.title, artist: copy.artist, duration: copy.duration, link: copy.link))
        }
        return added
    }

    /// What Add to Playlist did with each song.
    struct Added: Sendable {
        /// The clones written into the playlist.
        var written: [URL] = []
        /// Songs that the playlist had already: its own files, and copies of songs that it lists.
        var already = 0
        /// The playlist's own files among the songs, which Move to Playlist leaves where they are.
        var own = 0
        var failed = 0
        /// Each song that the playlist now lists, with its file in the playlist (the clone, or the copy that it had),
        /// which Move to Playlist moves to the Trash. Never one of the playlist's own files.
        var placed: [(from: URL, to: URL)] = []
    }

    // MARK: Words

    /// `Took 3 songs out of “Backing tracks”`, `Added “Summer Groove” to “Road Trip”`, `Moved “Dark Things” to “Backing
    /// tracks”`, as the pills say it after the action.
    nonisolated static func done(_ count: Int, name: String?, action: Action, playlist: String) -> String {
        let songs = count == 1 ? name.map { quotedSong($0) } ?? "1 song" : "\(count) songs"
        return switch action {
        case .takeOut: "Took \(songs) out of \(quotedSong(playlist))"
        case .add: "Added \(songs) to \(quotedSong(playlist))"
        case .move: "Moved \(songs) to \(quotedSong(playlist))"
        }
    }

    /// `Taking 3 songs out of “Backing tracks”`, while Noiseblend is asked for the album of each.
    nonisolated static func working(_ count: Int, name: String?, playlist: String) -> String {
        let songs = count == 1 ? name.map { quotedSong($0) } ?? "1 song" : "\(count) songs"
        return "Taking \(songs) out of \(quotedSong(playlist))"
    }

    /// `Couldn't take 2 songs out of “Backing tracks”`, `Couldn't add 2 songs to “Road Trip”`, `Couldn't move 1 song to
    /// “Road Trip”`.
    nonisolated static func failed(_ count: Int, action: Action, playlist: String) -> String {
        let songs = count == 1 ? "1 song" : "\(count) songs"
        return switch action {
        case .takeOut: "Couldn't take \(songs) out of \(quotedSong(playlist))"
        case .add: "Couldn't add \(songs) to \(quotedSong(playlist))"
        case .move: "Couldn't move \(songs) to \(quotedSong(playlist))"
        }
    }

    /// A name inside a pill's sentence, in curly quotes.
    nonisolated static func quotedSong(_ name: String) -> String { "“\(name)”" }
}
