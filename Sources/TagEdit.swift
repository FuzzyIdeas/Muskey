import AVFoundation
import CryptoKit
import Darwin
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TagEdit")

/// Edits the tags of songs: title, artist, album, album artist, track and disc numbers, year, genre, cover and the link
/// that a download came from. Shared by the Mac and the iPhone app.
///
/// Reading and writing:
///
///     let tags = try await TagEdit.read(url)              // what the file holds now
///     var change = TagEdit.Change()
///     change.title = "Open Water"                         // nil keeps a field, "" or 0 removes it
///     let result = await TagEdit.apply([TagEdit.Edit(url: url, change: change)])
///     result.done      // one Done for each file written: where it was, where it is now, the tags before and after
///     result.failed    // one Failed for each file left alone, with a Failure whose `message` can be shown
///
/// - Every edit is merged into the file: the tags that aren't edited stay as they were, including the encoder mark,
///   the cover, lyrics, comments and the tags of other apps. M4A and MP4 (AAC or ALAC) are written by AVFoundation
///   without encoding the audio again, MP3 through its ID3 tag. Other formats, and songs bought with DRM, fail with
///   `Failure.format` or `Failure.protected`.
/// - Several songs at once: one `apply` with an Edit for each. The album-wide fields (Album, Album artist, Year, the
///   cover) are the same Change for every song of the album: `TagEdit.album(urls, change)`.
/// - Track order: `TagEdit.order(urls)` gives the edits that number the songs 1…n in that order, with n as the count.
/// - Cover: `TagEdit.cover(from: imageData)` makes the square JPEG for `Change.cover`, and `Data()` removes the cover.
///   `TagEdit.cover(of: url)` reads the cover that a file holds.
/// - Moves: with `move` (the default), a song whose tags give it another place moves to the place that the Music app
///   would file it at (`MusicPlace`), inside the same music folder of `host.roots`. `Done.to` is the new URL.
/// - Undo: each `apply` is one step, and `TagEdit.undo()` writes the old tags back and moves the files back, newest
///   step first. `TagEdit.canUndo` says whether a step is left.
/// - Suggestions: `TagSuggest` in TagSuggest.swift.
/// - The app sets `TagEdit.host` once at launch: its music folders, the song that plays, and what to update after a
///   change (caches, the folder sync, the Music app's watch). Edits from any screen go through the same hooks.
///
/// Edits run one at a time, on `TagEditActor`.
enum TagEdit {
    // MARK: Model

    /// The tags that a file holds. A field the file doesn't have is nil.
    struct Tags: Codable, Sendable, Equatable {
        var title: String?
        var artist: String?
        var albumArtist: String?
        var album: String?
        var track: Int?
        var trackCount: Int?
        var disc: Int?
        var discCount: Int?
        /// As written in the file: usually `2014`, sometimes a whole date.
        var year: String?
        var genre: String?
        /// The page that a download came from.
        var link: String?
        /// The link of the album or the playlist that a download was part of. Kept in M4A and MP4 files only.
        var albumLink: String?
        /// Single, Live or Album for the only song of an album (`AlbumShelfMark`), nil without the mark.
        var shelf: AlbumShelfMark?
        /// The id of the long recording that the song is a track of, which Muskey writes when it makes an album of a
        /// session. Nil for every other song.
        var session: String?
        /// The album shows this song's cover (`Tags.albumCover` of its other songs is nil), as picked in the tag editor.
        var albumCover: Bool?
        /// The artist's Singles or Live shows this song's cover. Apart from `albumCover`, since the songs of a shelf come
        /// from other albums, which may show another song's.
        var shelfCover: Bool?
        /// A picture of the album or the shelf that shows this song's cover, which it shows in place of that cover, named
        /// by a hash of its content. `TagEdit.albumPicture(of:)` reads it. The song keeps its own cover.
        var albumPicture: String?
        /// The app that wrote the file. Muskey's downloads say `Muskey`.
        var encoder: String?
        /// The key as tags write it, `F#m` or `Bb`, which Analyze saves and DJ apps read.
        var key: String?
        /// Beats per minute, a whole number as tags keep it.
        var bpm: Int?
        /// ReplayGain's gain and sample peak of the song, as written: `-6.20 dB` and `0.988553`.
        var trackGain: String?
        var trackPeak: String?
        /// How far the lines of the lyrics are moved (`LyricsTiming.text`).
        var lyricsTiming: String?
        /// What Analyze measured of how the song sounds (`SongSound.text`).
        var sound: String?
        var hasCover = false
        /// In seconds, or 0 when it couldn't be read.
        var duration: Double = 0
        /// The file's extension in lower case, like `m4a` or `mp3`.
        var format = ""
        /// The tags of this file can be written.
        var editable = false
    }

    /// What to change. A nil field stays as it is, an empty text or a 0 removes the field, and `cover` takes JPEG
    /// data (from `TagEdit.cover(from:)`) or `Data()` to remove the cover.
    struct Change: Codable, Sendable, Equatable {
        var title: String?
        var artist: String?
        var albumArtist: String?
        var album: String?
        var track: Int?
        var trackCount: Int?
        var disc: Int?
        var discCount: Int?
        var year: String?
        var genre: String?
        var link: String?
        /// The link of the album or the playlist (`Tags.albumLink`), or "" to remove it. Written only into M4A and MP4
        /// files.
        var albumLink: String?
        /// The raw value of an `AlbumShelfMark`, or "" to remove the mark. Written only into M4A and MP4 files.
        var shelf: String?
        /// The id of the session that the song is a track of (`Tags.session`), or "" to remove it. Written into M4A and
        /// MP4 files, and into MP3 as a TXXX frame named like the M4A's freeform key.
        var session: String?
        /// True makes this song's cover the cover of its album, and false takes the mark away. Kept like `shelf`.
        var albumCover: Bool?
        /// The same for the artist's Singles or Live (`Tags.shelfCover`).
        var shelfCover: Bool?
        /// The JPEG that the album or the shelf shows in place of the cover of this song, which has its mark, or `Data()`
        /// to remove it (`Tags.albumPicture`).
        var albumPicture: Data?
        /// The key (`Tags.key`), or "" to remove it.
        var key: String?
        /// Beats per minute, or 0 to remove them.
        var bpm: Int?
        /// ReplayGain's gain and peak (`Tags.trackGain`), or "" to remove them.
        var trackGain: String?
        var trackPeak: String?
        /// The timing of the lyrics (`Tags.lyricsTiming`), or "" to remove it.
        var lyricsTiming: String?
        /// The measures of the song's sound (`Tags.sound`), or "" to remove them.
        var sound: String?
        var cover: Data?

        init(title: String? = nil, artist: String? = nil, albumArtist: String? = nil, album: String? = nil, track: Int? = nil, trackCount: Int? = nil,
             disc: Int? = nil, discCount: Int? = nil, year: String? = nil, genre: String? = nil, link: String? = nil, albumLink: String? = nil,
             shelf: String? = nil, session: String? = nil, albumCover: Bool? = nil, shelfCover: Bool? = nil, albumPicture: Data? = nil, key: String? = nil,
             bpm: Int? = nil, trackGain: String? = nil, trackPeak: String? = nil, lyricsTiming: String? = nil, sound: String? = nil, cover: Data? = nil)
        {
            self.title = title
            self.artist = artist
            self.albumArtist = albumArtist
            self.album = album
            self.track = track
            self.trackCount = trackCount
            self.disc = disc
            self.discCount = discCount
            self.year = year
            self.genre = genre
            self.link = link
            self.albumLink = albumLink
            self.shelf = shelf
            self.session = session
            self.albumCover = albumCover
            self.shelfCover = shelfCover
            self.albumPicture = albumPicture
            self.key = key
            self.bpm = bpm
            self.trackGain = trackGain
            self.trackPeak = trackPeak
            self.lyricsTiming = lyricsTiming
            self.sound = sound
            self.cover = cover
        }

        var isEmpty: Bool { self == Change() }

        /// This change with the new artist as the album artist too, for a file that has an album artist. The editors
        /// show only Artist, while the Music app files and groups songs by the album artist, so an artist left behind
        /// there would keep the song under its old name. A compilation and an album of Various Artists keep theirs.
        func carryingArtist(to tags: Tags, compilation: Bool) -> Change {
            guard let artist, albumArtist == nil, !compilation, let old = tags.albumArtist, !old.isEmpty,
                  old.compare("Various Artists", options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
            else { return self }
            var change = self
            change.albumArtist = artist
            return change
        }

        /// This change with what a new mark takes away from a file: a song shows its cover for one album or shelf, and a
        /// picture that isn't given again belonged to the mark before.
        func markingOnce(_ tags: Tags) -> Change {
            var change = self
            if albumCover == true, shelfCover == nil, tags.shelfCover == true { change.shelfCover = false }
            if shelfCover == true, albumCover == nil, tags.albumCover == true { change.albumCover = false }
            if albumPicture == nil, tags.albumPicture != nil, albumCover != nil || shelfCover != nil { change.albumPicture = Data() }
            return change
        }

        /// The fields of `tags` that this change would make different. A cover always counts as different.
        func differs(from tags: Tags) -> Bool {
            func text(_ new: String?, _ old: String?) -> Bool {
                guard let new else { return false }
                let cleaned = clean(new)
                return (cleaned.isEmpty ? nil : cleaned) != old
            }
            func number(_ new: Int?, _ old: Int?) -> Bool {
                guard let new else { return false }
                return (new > 0 ? new : nil) != old
            }
            return text(title, tags.title) || text(artist, tags.artist) || text(albumArtist, tags.albumArtist) || text(album, tags.album)
                || number(track, tags.track) || number(trackCount, tags.trackCount) || number(disc, tags.disc) || number(discCount, tags.discCount)
                || text(year, tags.year) || text(genre, tags.genre) || text(link, tags.link) || text(albumLink, tags.albumLink) || cover != nil
                || shelf.map { AlbumShelfMark(text: $0) != tags.shelf } == true || text(session, tags.session)
                || albumCover.map { $0 != (tags.albumCover == true) } == true
                || shelfCover.map { $0 != (tags.shelfCover == true) } == true
                || albumPicture.map { !$0.isEmpty || tags.albumPicture != nil } == true
                || text(key, tags.key) || number(bpm, tags.bpm) || text(trackGain, tags.trackGain) || text(trackPeak, tags.trackPeak)
                || text(lyricsTiming, tags.lyricsTiming) || text(sound, tags.sound)
        }

        /// The tags after this change, without the cover and the duration.
        func applied(to tags: Tags) -> Tags {
            var result = tags
            func text(_ new: String?, _ old: String?) -> String? { new.map(clean).flatMap { $0.isEmpty ? nil : $0 } ?? (new == nil ? old : nil) }
            func number(_ new: Int?, _ old: Int?) -> Int? { new.map { $0 > 0 ? $0 : nil } ?? old }
            result.title = text(title, tags.title)
            result.artist = text(artist, tags.artist)
            result.albumArtist = text(albumArtist, tags.albumArtist)
            result.album = text(album, tags.album)
            result.track = number(track, tags.track)
            result.trackCount = number(trackCount, tags.trackCount)
            result.disc = number(disc, tags.disc)
            result.discCount = number(discCount, tags.discCount)
            result.year = text(year, tags.year)
            result.genre = text(genre, tags.genre)
            result.link = text(link, tags.link)
            result.albumLink = text(albumLink, tags.albumLink)
            if let shelf { result.shelf = AlbumShelfMark(text: shelf) }
            result.session = text(session, tags.session)
            if let albumCover { result.albumCover = albumCover ? true : nil }
            if let shelfCover { result.shelfCover = shelfCover ? true : nil }
            if let albumPicture { result.albumPicture = pictureName(albumPicture) }
            result.key = text(key, tags.key)
            result.bpm = number(bpm, tags.bpm)
            result.trackGain = text(trackGain, tags.trackGain)
            result.trackPeak = text(trackPeak, tags.trackPeak)
            result.lyricsTiming = text(lyricsTiming, tags.lyricsTiming)
            result.sound = text(sound, tags.sound)
            if let cover { result.hasCover = !cover.isEmpty }
            return result
        }

        /// The change that puts back the fields of `tags` that this change touches. The cover comes from `cover`, and the
        /// album's picture from `picture`.
        func reverse(_ tags: Tags, cover oldCover: Data?, picture: Data? = nil) -> Change {
            var back = Change()
            if title != nil { back.title = tags.title ?? "" }
            if artist != nil { back.artist = tags.artist ?? "" }
            if albumArtist != nil { back.albumArtist = tags.albumArtist ?? "" }
            if album != nil { back.album = tags.album ?? "" }
            if track != nil { back.track = tags.track ?? 0 }
            if trackCount != nil { back.trackCount = tags.trackCount ?? 0 }
            if disc != nil { back.disc = tags.disc ?? 0 }
            if discCount != nil { back.discCount = tags.discCount ?? 0 }
            if year != nil { back.year = tags.year ?? "" }
            if genre != nil { back.genre = tags.genre ?? "" }
            if link != nil { back.link = tags.link ?? "" }
            if albumLink != nil { back.albumLink = tags.albumLink ?? "" }
            if shelf != nil { back.shelf = tags.shelf?.rawValue ?? "" }
            if session != nil { back.session = tags.session ?? "" }
            if albumCover != nil { back.albumCover = tags.albumCover == true }
            if shelfCover != nil { back.shelfCover = tags.shelfCover == true }
            if albumPicture != nil { back.albumPicture = picture ?? Data() }
            if key != nil { back.key = tags.key ?? "" }
            if bpm != nil { back.bpm = tags.bpm ?? 0 }
            if trackGain != nil { back.trackGain = tags.trackGain ?? "" }
            if trackPeak != nil { back.trackPeak = tags.trackPeak ?? "" }
            if lyricsTiming != nil { back.lyricsTiming = tags.lyricsTiming ?? "" }
            if sound != nil { back.sound = tags.sound ?? "" }
            if cover != nil { back.cover = oldCover ?? Data() }
            return back
        }
    }

    struct Edit: Sendable {
        var url: URL
        var change: Change

        init(url: URL, change: Change) {
            self.url = url
            self.change = change
        }
    }

    /// A file that was written.
    struct Done: Sendable {
        /// Where the file was, with links resolved.
        let from: URL
        /// Where the file is now: `from` when it didn't move.
        let to: URL
        let before: Tags
        let after: Tags
        /// The size and date of the file before the change, which caches of the file are named by.
        let oldSize: Int64
        let oldModified: Date
        /// `ContentHash` before and after, for the folder sync.
        let oldHash: String?
        let newHash: String?
        /// The change came from `undo()`.
        let undo: Bool

        var moved: Bool { from.path != to.path }
    }

    enum Failure: Error, Sendable, Equatable {
        /// The extension of a format whose tags can't be written, like `FLAC`.
        case format(String)
        /// A song bought with DRM.
        case protected
        /// An MP3 tag of a kind that can't be rewritten safely (ID3 v2.2, or a tag written with unsynchronisation).
        case oldTag
        case missing
        case unreadable
        case notWritten

        var message: String {
            switch self {
            case let .format(name): "\(name) tags can't be edited"
            case .protected: "Protected songs can't be edited"
            case .oldTag: "These MP3 tags can't be edited"
            case .missing: "File not found"
            case .unreadable: "Tags can't be read"
            case .notWritten: "Tags couldn't be written"
            }
        }
    }

    struct Failed: Sendable {
        let url: URL
        let failure: Failure
    }

    struct Result: Sendable {
        var done: [Done] = []
        var failed: [Failed] = []
    }

    /// What the app does around an edit. Set once at launch, on the main actor.
    struct Host {
        /// The music folders that songs move inside of.
        var roots: @MainActor () -> [URL] = { [] }
        /// A folder of another app inside a music folder (the Music app's own, Recordings), whose songs never move.
        var skips: @MainActor (URL) -> Bool = { _ in false }
        /// The song is open in the app's player, which reads it while it plays.
        var isPlaying: @MainActor (URL) -> Bool = { _ in false }
        /// A song is about to move from the first URL to the second.
        var willMove: @MainActor (URL, URL) -> Void = { _, _ in }
        /// Files were written, or moved back by undo.
        var didChange: @MainActor ([Done]) -> Void = { _ in }
    }

    @MainActor static var host = Host()

    /// The formats whose tags are written.
    static let writable: Set<String> = ["m4a", "mp4", "mp3"]

    // MARK: Reading

    /// The tags of the file at `url`.
    static func read(_ url: URL) async throws -> Tags {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.missing }
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { throw Failure.unreadable }
        var tags = Tags()
        tags.format = url.pathExtension.lowercased()
        for item in items {
            guard let id = item.identifier?.rawValue else { continue }
            switch id {
            case "itsk/%A9nam", "id3/TIT2": tags.title = await text(item) ?? tags.title
            case "itsk/%A9ART", "id3/TPE1": tags.artist = await text(item) ?? tags.artist
            case "itsk/aART", "id3/TPE2": tags.albumArtist = await text(item) ?? tags.albumArtist
            case "itsk/%A9alb", "id3/TALB": tags.album = await text(item) ?? tags.album
            case "itsk/trkn", "id3/TRCK": (tags.track, tags.trackCount) = await pair(item)
            case "itsk/disk", "id3/TPOS": (tags.disc, tags.discCount) = await pair(item)
            case "itsk/%A9day", "id3/TDRC", "id3/TYER": tags.year = await text(item) ?? tags.year
            case "itsk/%A9gen", "id3/TCON": tags.genre = await text(item).map(genreName) ?? tags.genre
            case "itsk/gnre":
                if tags.genre == nil, let data = try? await item.load(.dataValue), data.count >= 2 {
                    let number = Int(data[data.startIndex]) << 8 | Int(data[data.startIndex + 1])
                    tags.genre = number > 0 && number <= genres.count ? genres[number - 1] : nil
                }
            case "itsk/covr", "id3/APIC": tags.hasCover = true
            case "itlk/\(linkKey)", "id3/WOAS": tags.link = await text(item) ?? tags.link
            case "itlk/\(albumLinkKey)": tags.albumLink = await text(item) ?? tags.albumLink
            case "itlk/\(shelfKey)": tags.shelf = AlbumShelfMark(text: await text(item)) ?? tags.shelf
            case "itlk/\(sessionKey)": tags.session = await text(item) ?? tags.session
            case "itlk/\(lyricsTimingKey)": tags.lyricsTiming = await text(item) ?? tags.lyricsTiming
            case "itlk/\(soundKey)": tags.sound = await text(item) ?? tags.sound
            case "itlk/\(albumCoverKey)": tags.albumCover = true
            case "itlk/\(shelfCoverKey)": tags.shelfCover = true
            case "itlk/\(albumPictureKey)": tags.albumPicture = await picture(item).flatMap(pictureName) ?? tags.albumPicture
            case "id3/TXXX":
                let name = await userTextName(item)
                if name == shelfKey { tags.shelf = AlbumShelfMark(text: await text(item)) ?? tags.shelf }
                if name == sessionKey { tags.session = await text(item) ?? tags.session }
                if name == lyricsTimingKey { tags.lyricsTiming = await text(item) ?? tags.lyricsTiming }
                if name == soundKey { tags.sound = await text(item) ?? tags.sound }
                if name == albumCoverKey { tags.albumCover = true }
                if name == shelfCoverKey { tags.shelfCover = true }
                if name == albumPictureKey { tags.albumPicture = await picture(item).flatMap(pictureName) ?? tags.albumPicture }
                switch name?.lowercased() {
                case trackGainName?: tags.trackGain = await text(item) ?? tags.trackGain
                case trackPeakName?: tags.trackPeak = await text(item) ?? tags.trackPeak
                default: break
                }
            case "itsk/%A9too", "id3/TSSE": tags.encoder = await text(item) ?? tags.encoder
            case "id3/TKEY": tags.key = await text(item) ?? tags.key
            case "itsk/tmpo", "id3/TBPM": tags.bpm = await beats(item) ?? tags.bpm
            default:
                // Taggers write the freeform names in any case: `initialkey`, `INITIALKEY`.
                switch id.lowercased() {
                case "itlk/" + initialKeyKey.lowercased(): tags.key = await text(item) ?? tags.key
                case "itlk/" + trackGainKey.lowercased(): tags.trackGain = await text(item) ?? tags.trackGain
                case "itlk/" + trackPeakKey.lowercased(): tags.trackPeak = await text(item) ?? tags.trackPeak
                default: break
                }
            }
        }
        // Files tagged by other apps may only have the common tags of QuickTime.
        if tags.title == nil || tags.artist == nil || tags.album == nil || !tags.hasCover {
            for item in (try? await asset.load(.commonMetadata)) ?? [] {
                switch item.commonKey {
                case .commonKeyTitle?: if tags.title == nil { tags.title = await text(item) }
                case .commonKeyArtist?: if tags.artist == nil { tags.artist = await text(item) }
                case .commonKeyAlbumName?: if tags.album == nil { tags.album = await text(item) }
                case .commonKeyArtwork?: tags.hasCover = true
                default: break
                }
            }
        }
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 { tags.duration = seconds }
        let protected = (try? await asset.load(.hasProtectedContent)) ?? false
        tags.editable = writable.contains(tags.format) && !protected
        return tags
    }

    /// The cover that the file holds, as the file holds it (usually JPEG or PNG).
    static func cover(of url: URL) async -> Data? {
        let asset = AVURLAsset(url: url)
        for item in (try? await asset.load(.metadata)) ?? [] where ["itsk/covr", "id3/APIC"].contains(item.identifier?.rawValue ?? "") {
            if let data = try? await item.load(.dataValue), !data.isEmpty { return data }
        }
        for item in (try? await asset.load(.commonMetadata)) ?? [] where item.commonKey == .commonKeyArtwork {
            if let data = try? await item.load(.dataValue), !data.isEmpty { return data }
        }
        return nil
    }

    /// The cover for `Change.cover` from a picture in any format that ImageIO reads: the square in its middle, at most
    /// 800 pixels on a side, as JPEG.
    static func cover(from image: Data) -> Data? {
        AlbumNames.coverJPEG(image)
    }

    // MARK: Batches

    /// The same change for every song of an album.
    static func album(_ urls: [URL], _ change: Change) -> [Edit] {
        urls.map { Edit(url: $0, change: change) }
    }

    /// The edits that number the songs 1…n in this order, with n as the track count. With `oneDisc`, every song goes on
    /// disc 1 of 1, since the songs of an album of several discs would otherwise keep the order of their discs.
    static func order(_ urls: [URL], oneDisc: Bool = false) -> [Edit] {
        urls.enumerated().map { Edit(url: $1, change: Change(track: $0 + 1, trackCount: urls.count, disc: oneDisc ? 1 : nil, discCount: oneDisc ? 1 : nil)) }
    }

    // MARK: Writing

    /// Writes each edit, then moves the songs whose place changed. One undo step for all of them, unless `undoable` is
    /// false, as for the tags that Analyze adds.
    static func apply(_ edits: [Edit], move: Bool = true, undoable: Bool = true) async -> Result {
        await TagEditActor.shared.apply(edits, move: move, undoing: false, undoable: undoable)
    }

    /// Takes back the last `apply` that isn't taken back yet. Nil when there's nothing to take back.
    static func undo() async -> Result? {
        await TagEditActor.shared.undo()
    }

    static var canUndo: Bool {
        get async { await TagEditActor.shared.canUndo }
    }

    /// A file that moved outside `apply`, like a download kept in the library: the undo steps follow it to its new
    /// place, so an undo never writes to the place it left.
    static func moved(from: URL, to: URL) async {
        await TagEditActor.shared.moved(from: from, to: to)
    }

    /// A file that went away outside `apply`, like a download moved to the Trash: its undo steps go too.
    static func forget(_ url: URL) async {
        await TagEditActor.shared.forget(url)
    }

    // MARK: Helpers

    /// The freeform key of the page that a download came from: the `source` atom of `SourceLinks.songIdentifier`.
    static let linkKey = "com.lowtechguys.Muskey.source"

    /// The freeform key of the album's or the playlist's link: the `album-source` atom of `SourceLinks.albumIdentifier`.
    /// The tag editor never shows it; a song stored once in several albums gets the link of each album.
    static let albumLinkKey = "com.lowtechguys.Muskey.album-source"

    /// The freeform key of Single, Live or Album for the only song of an album (`AlbumShelfMark`), next to the links.
    static let shelfKey = "com.lowtechguys.Muskey.shelf"

    /// The freeform key of the session that a song is a track of (`Tags.session`), next to the links.
    static let sessionKey = "com.lowtechguys.Muskey.session"
    /// The freeform key of the timing of the lyrics (`Tags.lyricsTiming`), next to the links.
    static let lyricsTimingKey = "com.lowtechguys.Muskey.lyrics-timing"

    /// The freeform key of the measures of the song's sound (`Tags.sound`).
    static let soundKey = "com.lowtechguys.Muskey.sound"
    /// The freeform key of the mark on the song whose cover its album shows (`Tags.albumCover`). It holds `1`.
    static let albumCoverKey = "com.lowtechguys.Muskey.album-cover"

    /// The same mark for the artist's Singles or Live (`Tags.shelfCover`).
    static let shelfCoverKey = "com.lowtechguys.Muskey.shelf-cover"

    /// The freeform key of the picture that an album or a shelf shows in place of the cover of the marked song
    /// (`Tags.albumPicture`): a JPEG as base64, since a second `covr` or APIC would show as the song's cover in some players.
    static let albumPictureKey = "com.lowtechguys.Muskey.album-picture"
    /// The freeform atoms of an M4A that DJ apps and taggers keep the key and ReplayGain in, and the TXXX frames of an
    /// MP3 that keep ReplayGain. AVFoundation splits the freeform name at its last dot, into `com.apple.iTunes` and
    /// `initialkey`.
    static let initialKeyKey = "com.apple.iTunes.initialkey"
    static let trackGainKey = "com.apple.iTunes.replaygain_track_gain"
    static let trackPeakKey = "com.apple.iTunes.replaygain_track_peak"
    static let trackGainName = "replaygain_track_gain"
    static let trackPeakName = "replaygain_track_peak"

    /// The beats per minute of a `tmpo` atom or a TBPM frame, which some taggers write with decimals.
    static func beats(_ item: AVMetadataItem) async -> Int? {
        if let number = try? await item.load(.numberValue), number.intValue > 0 { return number.intValue }
        if let text = try? await item.load(.stringValue), let value = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
           value.isFinite, value > 0, value < 1000 { return Int(value.rounded()) }
        if let data = try? await item.load(.dataValue), data.count == 2 {
            let value = Int(data[data.startIndex]) << 8 | Int(data[data.startIndex + 1])
            return value > 0 ? value : nil
        }
        return nil
    }

    /// The session id among a file's metadata items, as the library reads it: the freeform atom of an M4A, the TXXX
    /// frame of an MP3, or the Vorbis comment of a FLAC (field names in any case).
    static func session(_ items: [AVMetadataItem]) async -> String? {
        for item in items {
            guard let identifier = item.identifier?.rawValue else { continue }
            var named = identifier == "itlk/\(sessionKey)" || identifier.lowercased() == "vorb/\(sessionKey.lowercased())"
            if !named, identifier == "id3/TXXX" { named = await userTextName(item) == sessionKey }
            guard named else { continue }
            if let text = try? await item.load(.stringValue), !clean(text).isEmpty { return clean(text) }
        }
        return nil
    }

    /// The timing of the lyrics among a file's metadata items, as the library reads it.
    static func lyricsTiming(_ items: [AVMetadataItem]) async -> String? {
        for item in items where await freeformName(item) == lyricsTimingKey {
            if let text = try? await item.load(.stringValue), LyricsTiming(text: text) != nil { return text }
        }
        return nil
    }

    /// Writes the timing of the lyrics into the tags of the file at `url`, in place and without an undo step, unless
    /// the file has a newer one. False when it can't be written.
    static func keep(_ timing: LyricsTiming, in url: URL) async -> Bool {
        guard writable.contains(url.pathExtension.lowercased()), let tags = try? await read(url), tags.editable else { return false }
        let old = LyricsTiming(text: tags.lyricsTiming)
        if let old, old.at >= timing.at { return true }
        // A reset of lines that the file never moved leaves nothing to write.
        if old == nil, timing.shift == 0 { return true }
        let result = await apply([Edit(url: url, change: Change(lyricsTiming: timing.text))], move: false, undoable: false)
        return result.failed.isEmpty
    }

    /// The formats that keep the mark of `shelfKey`: a freeform atom in an M4A, and a TXXX frame named the same in an
    /// MP3.
    static let markable: Set<String> = ["m4a", "mp4", "mp3"]

    /// The mark among a file's metadata items, as the library reads it.
    static func shelfMark(_ items: [AVMetadataItem]) async -> AlbumShelfMark? {
        for item in items {
            let identifier = item.identifier?.rawValue
            var named = identifier == "itlk/\(shelfKey)"
            if !named, identifier == "id3/TXXX" { named = await userTextName(item) == shelfKey }
            guard named else { continue }
            if let mark = AlbumShelfMark(text: try? await item.load(.stringValue)) { return mark }
        }
        return nil
    }

    /// The mark of `albumCoverKey` as an atom of an M4A.
    static func albumCoverMark() -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.keySpace = AVMetadataKeySpace(rawValue: "itlk")
        item.key = albumCoverKey as NSString
        item.value = "1" as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    /// What a file's metadata items say about the cover of its album or its shelf, as the library reads it.
    static func coverMarks(_ items: [AVMetadataItem]) async -> CoverMarks {
        var marks = CoverMarks()
        for item in items {
            switch await freeformName(item) {
            case albumCoverKey: marks.album = true
            case shelfCoverKey: marks.shelf = true
            case albumPictureKey: marks.picture = await picture(item).flatMap(pictureName)
            default: break
            }
        }
        return marks
    }

    struct CoverMarks: Equatable, Sendable {
        /// The album shows the song's cover (`Tags.albumCover`).
        var album = false
        /// The artist's Singles or Live shows it (`Tags.shelfCover`).
        var shelf = false
        /// The name of the picture shown in its place (`Tags.albumPicture`).
        var picture: String?
    }

    /// The JPEG that the album or the shelf shows in place of the cover of the song at `url` (`Tags.albumPicture`).
    static func albumPicture(of url: URL) async -> Data? {
        for item in (try? await AVURLAsset(url: url).load(.metadata)) ?? [] where await freeformName(item) == albumPictureKey {
            return await picture(item)
        }
        return nil
    }

    /// The name of a freeform atom of an M4A or of a TXXX frame of an MP3.
    private static func freeformName(_ item: AVMetadataItem) async -> String? {
        guard let identifier = item.identifier?.rawValue else { return nil }
        if identifier.hasPrefix("itlk/") { return String(identifier.dropFirst(5)) }
        return identifier == "id3/TXXX" ? await userTextName(item) : nil
    }

    private static func picture(_ item: AVMetadataItem) async -> Data? {
        (try? await item.load(.stringValue)).flatMap { Data(base64Encoded: clean($0)) }
    }

    /// A short hash that tells one picture from another. Nil for no picture.
    static func pictureName(_ jpeg: Data) -> String? {
        jpeg.isEmpty ? nil : SHA256.hash(data: jpeg).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// The album artist among a file's metadata items: the artist that its album is listed under, which differs from
    /// the song's artist on a compilation or on an album made from a playlist. Nil when the file has none.
    static func albumArtist(_ items: [AVMetadataItem]) async -> String? {
        for item in items {
            guard let identifier = item.identifier?.rawValue else { continue }
            let vorbis = identifier.uppercased()
            guard identifier == "itsk/aART" || identifier == "id3/TPE2" || vorbis == "VORB/ALBUMARTIST" || vorbis == "VORB/ALBUM ARTIST"
            else { continue }
            if let text = try? await item.load(.stringValue), !clean(text).isEmpty { return clean(text) }
        }
        return nil
    }

    /// The name of an ID3 frame of user text (TXXX), which AVFoundation keeps among the item's extra attributes.
    static func userTextName(_ item: AVMetadataItem) async -> String? {
        (try? await item.load(.extraAttributes))?[.info] as? String
    }

    /// Text without spaces or line breaks at its ends.
    static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The first four-digit year in a date tag, which holds a year, a whole date like 2019-03-01 or 20190301 (as yt-dlp
    /// writes the day a video was uploaded) or other text. The tag editors show and pick only this year.
    static func year(in text: String?) -> String? {
        guard let text else { return nil }
        var digits = ""
        for character in text + " " {
            if character.isASCII, character.isNumber {
                digits.append(character)
                continue
            }
            if digits.count == 4 || digits.count == 8 && isDay(digits), digits.first == "1" || digits.first == "2" { return String(digits.prefix(4)) }
            digits = ""
        }
        return nil
    }

    /// Eight digits that read as a day: a month of 01 to 12 and a day of 01 to 31 after the year.
    private static func isDay(_ digits: String) -> Bool {
        let numbers = Array(digits.utf8).map { Int($0) - 48 }
        let month = numbers[4] * 10 + numbers[5]
        let day = numbers[6] * 10 + numbers[7]
        return (1 ... 12).contains(month) && (1 ... 31).contains(day)
    }

    /// The years that the tag editors' year pickers offer, newest first, with `current` among them when it's outside.
    static func pickableYears(with current: String? = nil) -> [String] {
        let now = Calendar(identifier: .gregorian).component(.year, from: Date())
        var years = (1900 ... max(now, 1900)).reversed().map { String($0) }
        if let current, !current.isEmpty, !years.contains(current) {
            years.append(current)
            years.sort { $0 > $1 }
        }
        return years
    }

    private static func text(_ item: AVMetadataItem) async -> String? {
        guard let value = try? await item.load(.stringValue) else { return nil }
        let text = clean(value)
        return text.isEmpty ? nil : text
    }

    /// A number and a count: iTunes keeps them as big-endian 16-bit values after two bytes of padding, ID3 as `3/12`.
    private static func pair(_ item: AVMetadataItem) async -> (Int?, Int?) {
        let positive = { (value: Int) in value > 0 ? value : nil }
        if item.identifier?.rawValue.hasPrefix("itsk") == true, let data = try? await item.load(.dataValue), data.count >= 6 {
            let bytes = [UInt8](data)
            return (positive(Int(bytes[2]) << 8 | Int(bytes[3])), positive(Int(bytes[4]) << 8 | Int(bytes[5])))
        }
        if let text = try? await item.load(.stringValue) {
            let parts = text.split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
            return (parts.first.flatMap(positive), parts.count > 1 ? positive(parts[1]) : nil)
        }
        if let number = try? await item.load(.numberValue) { return (positive(number.intValue), nil) }
        return (nil, nil)
    }

    /// An ID3 genre written as its number, like `(17)` or `17`, as its name.
    static func genreName(_ text: String) -> String {
        var inner = text
        if inner.hasPrefix("("), let close = inner.firstIndex(of: ")") {
            let rest = inner[inner.index(after: close)...]
            if !rest.isEmpty { return String(rest) }
            inner = String(inner[inner.index(after: inner.startIndex) ..< close])
        }
        if let number = Int(inner), genres.indices.contains(number) { return genres[number] }
        return text
    }

    /// The genres of ID3 v1, by number.
    static let genres = [
        "Blues", "Classic Rock", "Country", "Dance", "Disco", "Funk", "Grunge", "Hip-Hop", "Jazz", "Metal", "New Age", "Oldies", "Other", "Pop",
        "R&B", "Rap", "Reggae", "Rock", "Techno", "Industrial", "Alternative", "Ska", "Death Metal", "Pranks", "Soundtrack", "Euro-Techno",
        "Ambient", "Trip-Hop", "Vocal", "Jazz+Funk", "Fusion", "Trance", "Classical", "Instrumental", "Acid", "House", "Game", "Sound Clip",
        "Gospel", "Noise", "Alternative Rock", "Bass", "Soul", "Punk", "Space", "Meditative", "Instrumental Pop", "Instrumental Rock", "Ethnic",
        "Gothic", "Darkwave", "Techno-Industrial", "Electronic", "Pop-Folk", "Eurodance", "Dream", "Southern Rock", "Comedy", "Cult", "Gangsta",
        "Top 40", "Christian Rap", "Pop/Funk", "Jungle", "Native American", "Cabaret", "New Wave", "Psychedelic", "Rave", "Showtunes", "Trailer",
        "Lo-Fi", "Tribal", "Acid Punk", "Acid Jazz", "Polka", "Retro", "Musical", "Rock & Roll", "Hard Rock",
    ]

    /// The path with its links resolved, as the disk spells it.
    static func resolved(_ url: URL) -> URL {
        guard let path = realpath(url.path, nil) else { return url.standardizedFileURL }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path))
    }

    /// The path of an existing file as the disk spells it: a disk that ignores case finds `mira vale/` for
    /// `Mira Vale/`, and the file's path keeps the spelling of the folder that is there.
    static func spelled(_ url: URL) -> URL {
        let fd = open(url.path, O_RDONLY | O_SYMLINK)
        guard fd >= 0 else { return url }
        defer { close(fd) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) != -1 else { return url }
        return URL(fileURLWithPath: String(cString: buffer))
    }

    /// Both paths name the same file, as two spellings of a name do on a disk that ignores case.
    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        var first = stat(), second = stat()
        guard lstat(a.path, &first) == 0, lstat(b.path, &second) == 0 else { return false }
        return first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    /// Two paths that name the same file on a disk that ignores case and the form of accents.
    static func samePath(_ a: String, _ b: String) -> Bool {
        a.precomposedStringWithCanonicalMapping.lowercased() == b.precomposedStringWithCanonicalMapping.lowercased()
    }
}

/// Runs the edits one at a time and keeps the steps for undo.
@globalActor actor TagEditActor {
    static let shared = TagEditActor()

    private struct Step {
        struct Entry {
            /// Where the file is after the step, and where it was before.
            let now: URL
            let was: URL
            /// The change that puts the old tags back.
            let back: TagEdit.Change
        }

        var entries: [Entry]
    }

    private var steps: [Step] = []
    private static let maxSteps = 30

    var canUndo: Bool { !steps.isEmpty }
    /// For the self-tests.
    var stepCount: Int { steps.count }

    /// The path of a file with the links of its folder resolved, also after the file went away.
    private static func key(_ url: URL) -> String {
        TagEdit.resolved(url.deletingLastPathComponent()).appending(path: url.lastPathComponent).path
    }

    func moved(from: URL, to: URL) {
        let old = Self.key(from)
        // Spelled the way `apply` spells the files it writes, so an undo finds the file where it already is.
        let to = TagEdit.resolved(to)
        func follow(_ url: URL) -> URL { TagEdit.samePath(Self.key(url), old) ? to : url }
        steps = steps.map { step in Step(entries: step.entries.map { Step.Entry(now: follow($0.now), was: follow($0.was), back: $0.back) }) }
    }

    func forget(_ url: URL) {
        let gone = Self.key(url)
        steps = steps.compactMap { step in
            let entries = step.entries.filter { !TagEdit.samePath(Self.key($0.now), gone) }
            return entries.isEmpty ? nil : Step(entries: entries)
        }
    }

    func undo() async -> TagEdit.Result? {
        guard let step = steps.popLast() else { return nil }
        let edits = step.entries.map { TagEdit.Edit(url: $0.now, change: $0.back) }
        let targets = Dictionary(step.entries.map { ($0.now.path, $0.was) }, uniquingKeysWith: { a, _ in a })
        return await apply(edits, move: true, undoing: true, targets: targets)
    }

    /// `targets` sends a file back to the place it had before, for undo.
    func apply(_ edits: [TagEdit.Edit], move: Bool, undoing: Bool, undoable: Bool = true, targets: [String: URL] = [:]) async -> TagEdit.Result {
        let host = await MainActor.run { TagEdit.host }
        let roots = await MainActor.run { host.roots().map(TagEdit.resolved) }
        var result = TagEdit.Result()
        var entries: [Step.Entry] = []
        var written: [(done: TagEdit.Done, root: URL?)] = []
        for edit in edits {
            let url = TagEdit.resolved(edit.url)
            do {
                let before = try await TagEdit.read(url)
                guard TagEdit.writable.contains(before.format) else { throw TagEdit.Failure.format(before.format.uppercased()) }
                guard before.editable else { throw TagEdit.Failure.protected }
                let target = targets[edit.url.path] ?? targets[url.path]
                let place = await MusicPlace.read(url)
                // An undo writes back exactly what the step changed, album artist included.
                var change = undoing ? edit.change : edit.change.carryingArtist(to: before, compilation: place?.compilation == true)
                // A song that leaves its album alone doesn't take its cover mark into the next one.
                if !undoing, edits.count == 1, let album = change.album, TagEdit.clean(album) != before.album ?? "" {
                    if before.albumCover == true, change.albumCover == nil { change.albumCover = false }
                    if before.shelfCover == true, change.shelfCover == nil { change.shelfCover = false }
                }
                if !undoing { change = change.markingOnce(before) }
                let rewrite = change.differs(from: before)
                guard rewrite || target != nil else { continue }
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                let oldSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                let oldModified = attributes[.modificationDate] as? Date ?? Date()
                let oldHash = ContentHash.of(url)
                let oldCover = change.cover != nil && before.hasCover ? await TagEdit.cover(of: url) : nil
                let oldPicture = change.albumPicture != nil && before.albumPicture != nil ? await TagEdit.albumPicture(of: url) : nil
                if rewrite {
                    let playing = await MainActor.run { host.isPlaying(url) }
                    try await TagWriter.write(change, to: url, tags: before, playing: playing)
                }
                var after = try await TagEdit.read(url)
                var now = url
                let root = roots.first { url.path.hasPrefix($0.path + "/") }
                if let target {
                    now = try await TagMover.move(url, to: target, root: root, host: host)
                } else if move, let root, let newPlace = await MusicPlace.read(url)?.place(ext: url.pathExtension) {
                    now = try await TagMover.place(url, root: root, oldPlace: place?.place(ext: url.pathExtension), newPlace: newPlace, host: host)
                }
                after.duration = after.duration > 0 ? after.duration : before.duration
                let done = TagEdit.Done(from: url, to: now, before: before, after: after, oldSize: oldSize, oldModified: oldModified, oldHash: oldHash,
                                        newHash: rewrite ? ContentHash.of(now) : oldHash, undo: undoing)
                guard rewrite || done.moved else { continue }
                written.append((done, root))
                entries.append(Step.Entry(now: now, was: url, back: change.reverse(before, cover: oldCover, picture: oldPicture)))
            } catch let failure as TagEdit.Failure {
                log.error("tags of \(url.lastPathComponent, privacy: .public) not written: \(failure.message, privacy: .public)")
                result.failed.append(TagEdit.Failed(url: edit.url, failure: failure))
            } catch {
                log.error("tags of \(url.lastPathComponent, privacy: .public) not written: \(error.localizedDescription, privacy: .public)")
                result.failed.append(TagEdit.Failed(url: edit.url, failure: .notWritten))
            }
        }
        // Folders whose name changed only in case, like `mira vale` to `Mira Vale`, are renamed when every song in
        // them was part of this change.
        let renamed = TagMover.fixFolderCase(written.map { ($0.done.to, $0.root, $0.done.after) })
        result.done = written.map { item in
            let to = renamed[item.done.to.path] ?? item.done.to
            let done = item.done
            return TagEdit.Done(from: done.from, to: to, before: done.before, after: done.after, oldSize: done.oldSize, oldModified: done.oldModified,
                                oldHash: done.oldHash, newHash: done.newHash, undo: done.undo)
        }
        entries = entries.map { Step.Entry(now: renamed[$0.now.path] ?? $0.now, was: $0.was, back: $0.back) }
        if !undoing, undoable, !entries.isEmpty {
            steps.append(Step(entries: entries))
            if steps.count > Self.maxSteps { steps.removeFirst(steps.count - Self.maxSteps) }
        }
        if !result.done.isEmpty {
            let done = result.done
            await MainActor.run { host.didChange(done) }
            log.info("tags written for \(done.count) songs, \(done.filter(\.moved).count) moved")
        }
        return result
    }
}

// MARK: Writing files

/// Writes tags into a file without touching its audio.
enum TagWriter {
    static func write(_ change: TagEdit.Change, to url: URL, tags: TagEdit.Tags, playing: Bool) async throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        let temporary = folder.appending(path: ".muskey-tags-\(UUID().uuidString).\(url.pathExtension.lowercased())")
        defer { try? fm.removeItem(at: temporary) }
        switch tags.format {
        case "mp3":
            try ID3Tag.write(change, from: url, to: temporary, tags: tags)
        default:
            try await writeMPEG4(change, from: url, to: temporary, tags: tags)
        }
        try await check(temporary, against: tags, change: change, source: url)
        // The folder sync and the caches of keys tell files apart by `ContentHash`, which reads the size and both
        // ends of a file. A change in the middle of a big file would read as the same file, so it grows a little.
        if ContentHash.of(temporary) == ContentHash.of(url) {
            try lengthen(temporary, format: tags.format)
        }
        try commit(temporary, over: url, playing: playing)
    }

    /// The file written as expected: the same length of audio, every chapter, and the changed tags read back.
    private static func check(_ url: URL, against old: TagEdit.Tags, change: TagEdit.Change, source: URL) async throws {
        guard let new = try? await TagEdit.read(url) else { throw TagEdit.Failure.notWritten }
        // The audio's length, not the file's: chapters that yt-dlp writes from a video's description can end a fraction
        // of a second after the audio, and a whole new file from the export has no chapter track.
        let before = await audioLength(source) ?? old.duration
        let after = await audioLength(url) ?? new.duration
        if before > 0, abs(after - before) > 0.1 {
            log.error("written file has \(after) s of audio instead of \(before) s")
            throw TagEdit.Failure.notWritten
        }
        let chapters = await chapterCount(source)
        if chapters > 0, await chapterCount(url) != chapters {
            log.error("written file lost its \(chapters) chapters")
            throw TagEdit.Failure.notWritten
        }
        var expected = change.applied(to: old)
        // A year written as a number reads back the same in both, and a genre written as a number reads as its name.
        expected.duration = new.duration
        expected.editable = new.editable
        expected.encoder = new.encoder
        if change.genre == nil { expected.genre = new.genre }
        // An MP3 has no place for the shelf's mark, which is left out of its tag.
        if !TagEdit.markable.contains(old.format) { expected.shelf = new.shelf }
        // Only an M4A or an MP4 keeps the album's link.
        if old.format != "m4a", old.format != "mp4" { expected.albumLink = new.albumLink }
        guard expected == new else {
            log.error("written tags read back different: \(String(describing: new), privacy: .public) instead of \(String(describing: expected), privacy: .public)")
            throw TagEdit.Failure.notWritten
        }
    }

    /// The length of the longest audio track of a file, nil when it has none that AVFoundation reads.
    private static func audioLength(_ url: URL) async -> Double? {
        let tracks = (try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio)) ?? []
        var longest: Double?
        for track in tracks {
            guard let range = try? await track.load(.timeRange), range.duration.seconds.isFinite else { continue }
            longest = max(longest ?? 0, range.duration.seconds)
        }
        return longest
    }

    /// The chapters that AVFoundation reads in a file, which come from its chapter track.
    static func chapterCount(_ url: URL) async -> Int {
        let asset = AVURLAsset(url: url)
        guard let locale = try? await asset.load(.availableChapterLocales).first else { return 0 }
        return (try? await asset.loadChapterMetadataGroups(withTitleLocale: locale, containingItemsWithCommonKeys: []))?.count ?? 0
    }

    // MARK: M4A and MP4

    /// The export writes the tags into a whole new file, which has no chapter track and moves every chunk of audio.
    /// So only its tags go into a copy of the song, which keeps the rest byte for byte. The whole new file is kept
    /// only for a song laid out in a way that `MPEG4Tags` doesn't handle, and then only when it has no chapters.
    private static func writeMPEG4(_ change: TagEdit.Change, from url: URL, to temporary: URL, tags: TagEdit.Tags) async throws {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { throw TagEdit.Failure.unreadable }
        let merged = await merge(items, change: change, tags: tags)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { throw TagEdit.Failure.notWritten }
        export.metadata = merged
        let type: AVFileType = url.pathExtension.lowercased() == "mp4" ? .mp4 : .m4a
        let exported = temporary.deletingPathExtension().appendingPathExtension("export.\(temporary.pathExtension)")
        defer { try? FileManager.default.removeItem(at: exported) }
        do {
            try await export.export(to: exported, as: type)
        } catch {
            log.error("export failed: \(error.localizedDescription, privacy: .public)")
            throw TagEdit.Failure.notWritten
        }
        if MPEG4Tags.splice(tagsOf: exported, into: url, writing: temporary) { return }
        log.info("tags of \(url.lastPathComponent, privacy: .public) written as a whole new file")
        try? FileManager.default.removeItem(at: temporary)
        do {
            try FileManager.default.moveItem(at: exported, to: temporary)
        } catch {
            throw TagEdit.Failure.notWritten
        }
    }

    /// The tags of the file with the change merged in: every item of a changed field goes, in every key space, and the
    /// new value comes in once. Everything else stays.
    static func merge(_ items: [AVMetadataItem], change: TagEdit.Change, tags: TagEdit.Tags) async -> [AVMetadataItem] {
        var removed: Set<String> = []
        var commonKeys: Set<AVMetadataKey> = []
        var added: [AVMetadataItem] = []
        func text(_ value: String?, _ identifier: AVMetadataIdentifier, also: [String], common: AVMetadataKey? = nil) {
            guard let value else { return }
            removed.insert(identifier.rawValue)
            removed.formUnion(also)
            if let common { commonKeys.insert(common) }
            let cleaned = TagEdit.clean(value)
            guard !cleaned.isEmpty else { return }
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = cleaned as NSString
            added.append(item)
        }
        text(change.title, .iTunesMetadataSongName, also: ["itsk/sonm", "udta/%A9nam"], common: .commonKeyTitle)
        text(change.artist, .iTunesMetadataArtist, also: ["itsk/soar", "udta/%A9ART"], common: .commonKeyArtist)
        text(change.albumArtist, .iTunesMetadataAlbumArtist, also: ["itsk/soaa"])
        text(change.album, .iTunesMetadataAlbum, also: ["itsk/soal", "udta/%A9alb"], common: .commonKeyAlbumName)
        text(change.year, .iTunesMetadataReleaseDate, also: ["udta/%A9day"])
        text(change.genre, .iTunesMetadataUserGenre, also: ["itsk/gnre", "udta/%A9gen"])
        if let link = change.link {
            removed.insert("itlk/\(TagEdit.linkKey)")
            if !TagEdit.clean(link).isEmpty {
                let item = AVMutableMetadataItem()
                item.keySpace = AVMetadataKeySpace(rawValue: "itlk")
                item.key = TagEdit.linkKey as NSString
                item.value = TagEdit.clean(link) as NSString
                item.dataType = kCMMetadataBaseDataType_UTF8 as String
                added.append(item)
            }
        }
        if let albumLink = change.albumLink {
            removed.insert("itlk/\(TagEdit.albumLinkKey)")
            if !TagEdit.clean(albumLink).isEmpty {
                let item = AVMutableMetadataItem()
                item.keySpace = AVMetadataKeySpace(rawValue: "itlk")
                item.key = TagEdit.albumLinkKey as NSString
                item.value = TagEdit.clean(albumLink) as NSString
                item.dataType = kCMMetadataBaseDataType_UTF8 as String
                added.append(item)
            }
        }
        if let shelf = change.shelf {
            removed.insert("itlk/\(TagEdit.shelfKey)")
            if let mark = AlbumShelfMark(text: shelf) {
                let item = AVMutableMetadataItem()
                item.keySpace = AVMetadataKeySpace(rawValue: "itlk")
                item.key = TagEdit.shelfKey as NSString
                item.value = mark.rawValue as NSString
                item.dataType = kCMMetadataBaseDataType_UTF8 as String
                added.append(item)
            }
        }
        if let session = change.session {
            removed.insert("itlk/\(TagEdit.sessionKey)")
            if !TagEdit.clean(session).isEmpty {
                let item = AVMutableMetadataItem()
                item.keySpace = AVMetadataKeySpace(rawValue: "itlk")
                item.key = TagEdit.sessionKey as NSString
                item.value = TagEdit.clean(session) as NSString
                item.dataType = kCMMetadataBaseDataType_UTF8 as String
                added.append(item)
            }
        }
        if let albumCover = change.albumCover {
            removed.insert("itlk/\(TagEdit.albumCoverKey)")
            if albumCover {
                added.append(TagEdit.albumCoverMark())
            }
        }
        // Freeform atoms that other apps may have written in another case.
        var removedFreeform: Set<String> = []
        func freeform(_ value: String?, _ key: String) {
            guard let value else { return }
            removedFreeform.insert("itlk/" + key.lowercased())
            let cleaned = TagEdit.clean(value)
            guard !cleaned.isEmpty else { return }
            let item = AVMutableMetadataItem()
            item.keySpace = AVMetadataKeySpace(rawValue: "itlk")
            item.key = key as NSString
            item.value = cleaned as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            added.append(item)
        }
        freeform(change.shelfCover.map { $0 ? "1" : "" }, TagEdit.shelfCoverKey)
        freeform(change.albumPicture?.base64EncodedString(), TagEdit.albumPictureKey)
        freeform(change.lyricsTiming, TagEdit.lyricsTimingKey)
        freeform(change.sound, TagEdit.soundKey)
        freeform(change.key, TagEdit.initialKeyKey)
        freeform(change.trackGain, TagEdit.trackGainKey)
        freeform(change.trackPeak, TagEdit.trackPeakKey)
        if let bpm = change.bpm {
            removed.insert(AVMetadataIdentifier.iTunesMetadataBeatsPerMin.rawValue)
            if bpm > 0 {
                let item = AVMutableMetadataItem()
                item.identifier = .iTunesMetadataBeatsPerMin
                item.value = NSNumber(value: Int16(clamping: bpm))
                item.dataType = kCMMetadataBaseDataType_SInt16 as String
                added.append(item)
            }
        }
        func pair(_ identifier: AVMetadataIdentifier, number: Int?, count: Int?, oldNumber: Int?, oldCount: Int?, length: Int) {
            guard number != nil || count != nil else { return }
            removed.insert(identifier.rawValue)
            let number = number ?? oldNumber ?? 0, count = count ?? oldCount ?? 0
            guard number > 0 || count > 0 else { return }
            var bytes = [UInt8](repeating: 0, count: length)
            bytes[2] = UInt8(clamping: number >> 8)
            bytes[3] = UInt8(clamping: number & 0xFF)
            bytes[4] = UInt8(clamping: count >> 8)
            bytes[5] = UInt8(clamping: count & 0xFF)
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = Data(bytes) as NSData
            item.dataType = kCMMetadataBaseDataType_RawData as String
            added.append(item)
        }
        pair(.iTunesMetadataTrackNumber, number: change.track, count: change.trackCount, oldNumber: tags.track, oldCount: tags.trackCount, length: 8)
        pair(.iTunesMetadataDiscNumber, number: change.disc, count: change.discCount, oldNumber: tags.disc, oldCount: tags.discCount, length: 6)
        if let cover = change.cover {
            removed.insert(AVMetadataIdentifier.iTunesMetadataCoverArt.rawValue)
            commonKeys.insert(.commonKeyArtwork)
            if !cover.isEmpty {
                let item = AVMutableMetadataItem()
                item.identifier = .iTunesMetadataCoverArt
                item.value = cover as NSData
                item.dataType = (cover.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? kCMMetadataBaseDataType_PNG : kCMMetadataBaseDataType_JPEG) as String
                added.append(item)
            }
        }
        let kept = items.filter { item in
            guard let id = item.identifier?.rawValue else { return true }
            if removed.contains(id) || removedFreeform.contains(id.lowercased()) { return false }
            // The same field in the key spaces of QuickTime, which players read through the common keys. Items of
            // the iTunes key space that share a common key with another field, like the album artist, stay.
            if let key = item.commonKey, commonKeys.contains(key), !id.hasPrefix("itsk/"), !id.hasPrefix("itlk/") { return false }
            return true
        }
        return kept + added
    }

    // MARK: Putting the file in place

    /// Makes a written file a few bytes longer: a `free` box at the end of an MPEG-4 file, or more padding in an MP3's
    /// tag.
    static func lengthen(_ url: URL, format: String) throws {
        if format == "mp3" {
            try ID3Tag.pad(url, by: 16)
            return
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0, 0, 0, 8, 0x66, 0x72, 0x65, 0x65]))
    }

    /// Puts the written file in the place of the original. The original keeps its file number, which the Music app
    /// finds a moved song by: its bytes are overwritten, with a copy kept aside until that is done. A song that plays
    /// while its audio would move inside the file is replaced instead, so the player reads the old file to its end.
    static func commit(_ written: URL, over original: URL, playing: Bool) throws {
        let fm = FileManager.default
        if playing, !sameAudio(written, original) {
            let added = addedDate(original)
            _ = try fm.replaceItemAt(original, withItemAt: written, options: [.usingNewMetadataOnly])
            if let added { setAddedDate(original, added) }
            return
        }
        let backup = original.deletingLastPathComponent().appending(path: ".muskey-backup-\(UUID().uuidString).\(original.pathExtension)")
        if clonefile(original.path, backup.path, 0) != 0 { try fm.copyItem(at: original, to: backup) }
        defer { try? fm.removeItem(at: backup) }
        do {
            try FileClone.overwrite(original, with: written)
        } catch {
            log.error("overwrite failed, putting the old file back: \(error.localizedDescription, privacy: .public)")
            try? FileClone.overwrite(original, with: backup)
            throw TagEdit.Failure.notWritten
        }
    }

    /// The audio sits at the same place in both files with the same bytes, so a player that read the first file's
    /// index reads the same audio from the second.
    static func sameAudio(_ a: URL, _ b: URL) -> Bool {
        guard let first = audioRange(a), let second = audioRange(b), first == second,
              let one = try? FileHandle(forReadingFrom: a), let two = try? FileHandle(forReadingFrom: b)
        else { return false }
        defer {
            try? one.close()
            try? two.close()
        }
        do {
            try one.seek(toOffset: first.lowerBound)
            try two.seek(toOffset: first.lowerBound)
            var left = first.upperBound - first.lowerBound
            while left > 0 {
                let count = Int(min(left, 1 << 20))
                guard let x = try one.read(upToCount: count), let y = try two.read(upToCount: count), x == y, x.count == count else { return false }
                left -= UInt64(count)
            }
            return true
        } catch {
            return false
        }
    }

    /// Where the audio is: the `mdat` box of an MPEG-4 file, or what follows the ID3 tag of an MP3.
    static func audioRange(_ url: URL) -> Range<UInt64>? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        if url.pathExtension.lowercased() == "mp3" {
            guard let start = ID3Tag.audioStart(handle) else { return nil }
            return start ..< size
        }
        var offset: UInt64 = 0
        while offset + 8 <= size {
            guard (try? handle.seek(toOffset: offset)) != nil, let header = try? handle.read(upToCount: 16), header.count >= 8 else { return nil }
            let bytes = [UInt8](header)
            var length = UInt64(bytes[0]) << 24 | UInt64(bytes[1]) << 16 | UInt64(bytes[2]) << 8 | UInt64(bytes[3])
            let type = String(decoding: bytes[4 ..< 8], as: UTF8.self)
            if length == 1, bytes.count >= 16 {
                length = bytes[8 ..< 16].reduce(0) { $0 << 8 | UInt64($1) }
            } else if length == 0 {
                length = size - offset
            }
            guard length >= 8 else { return nil }
            if type == "mdat" { return offset ..< offset + length }
            offset += length
        }
        return nil
    }

    static func addedDate(_ url: URL) -> timespec? {
        var list = attrlist(bitmapcount: u_short(ATTR_BIT_MAP_COUNT), reserved: 0, commonattr: attrgroup_t(ATTR_CMN_ADDEDTIME), volattr: 0, dirattr: 0,
                            fileattr: 0, forkattr: 0)
        var buffer = [UInt8](repeating: 0, count: 4 + MemoryLayout<timespec>.size)
        guard getattrlist(url.path, &list, &buffer, buffer.count, 0) == 0 else { return nil }
        return buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: timespec.self) }
    }

    /// Keeps the date a song was added to its folder, which a move or a replace would make today: Recently added
    /// lists songs by it.
    static func setAddedDate(_ url: URL, _ date: timespec) {
        var list = attrlist(bitmapcount: u_short(ATTR_BIT_MAP_COUNT), reserved: 0, commonattr: attrgroup_t(ATTR_CMN_ADDEDTIME), volattr: 0, dirattr: 0,
                            fileattr: 0, forkattr: 0)
        var value = date
        _ = setattrlist(url.path, &list, &value, MemoryLayout<timespec>.size, 0)
    }
}

// MARK: Moving files

/// Moves songs to the place that the Music app gives them, inside their music folder.
enum TagMover {
    /// Moves a song to `newPlace` inside `root` when it sits where its old tags put it, or loose at the top of the
    /// folder. A song in a folder of its own choosing stays there. Gives where the song is now.
    static func place(_ url: URL, root: URL, oldPlace: String?, newPlace: String, host: TagEdit.Host) async throws -> URL {
        let relative = String(url.path.dropFirst(root.path.count + 1))
        guard !relative.isEmpty, relative != newPlace else { return url }
        guard await !MainActor.run(body: { host.skips(url) }) else { return url }
        // Already there, in another case: the name is fixed in place.
        if TagEdit.samePath(relative, newPlace) { return try await move(url, to: root.appending(path: newPlace), root: root, host: host) }
        // A song moves only when the edit changed its place.
        guard oldPlace != newPlace else { return url }
        let loose = !relative.contains("/")
        let atOldPlace = oldPlace.map { old in
            TagEdit.samePath(relative, old) || TagEdit.samePath((relative as NSString).deletingLastPathComponent, (old as NSString).deletingLastPathComponent)
        } ?? false
        guard loose || atOldPlace else { return url }
        return try await move(url, to: root.appending(path: newPlace), root: root, host: host)
    }

    /// Moves `url` to `target`, or to `Name 2.ext` when another file is there. A target that differs only in case
    /// renames the file in place. Empty folders left behind go, up to the music folder.
    static func move(_ url: URL, to target: URL, root: URL?, host: TagEdit.Host) async throws -> URL {
        let fm = FileManager.default
        if url.path == target.path { return url }
        let added = TagWriter.addedDate(url)
        let destination: URL
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        if TagEdit.samePath(url.path, target.path), TagEdit.sameFile(url, target) {
            // Another case of the same name, on a disk that ignores case: the name changes in place.
            destination = target
            await MainActor.run { host.willMove(url, destination) }
            guard rename(url.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else {
            destination = AlbumNames.unique(target)
            await MainActor.run { host.willMove(url, destination) }
            try renameExclusive(url, to: destination)
            if let added { TagWriter.setAddedDate(destination, added) }
        }
        removeEmptyFolders(from: url.deletingLastPathComponent(), upTo: root)
        let spelled = TagEdit.spelled(destination)
        log.info("moved a song to the place its tags give it")
        return spelled
    }

    /// Renames `from` to `to` without ever replacing a file at `to`.
    static func renameExclusive(_ from: URL, to: URL) throws {
        if renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 { return }
        let code = errno
        guard code == ENOTSUP || code == EINVAL else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        var info = stat()
        guard lstat(to.path, &info) != 0, errno == ENOENT else { throw POSIXError(.EEXIST) }
        guard rename(from.path, to.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Removes the folders that a move left empty, from `folder` up to (and never including) `root`. A folder with
    /// anything in it besides `.DS_Store` stays.
    static func removeEmptyFolders(from folder: URL, upTo root: URL?) {
        guard let root else { return }
        let fm = FileManager.default
        var current = folder
        while current.path.hasPrefix(root.path + "/") {
            guard let names = try? fm.contentsOfDirectory(atPath: current.path), names.allSatisfy({ $0 == ".DS_Store" }) else { return }
            for name in names { try? fm.removeItem(at: current.appending(path: name)) }
            guard (try? fm.removeItem(at: current)) != nil else { return }
            current = current.deletingLastPathComponent()
        }
    }

    /// Folders that the disk spells in another case than the tags of the songs that moved into them, like
    /// `mira vale/` for the artist Mira Vale. Such a folder is renamed when every song inside it was part of the change.
    /// Gives the new URL of each song that got one, by its old path.
    static func fixFolderCase(_ songs: [(url: URL, root: URL?, tags: TagEdit.Tags)]) -> [String: URL] {
        var renamed: [String: URL] = [:]
        let paths = Set(songs.map(\.url.path))
        var folders: [(disk: URL, wanted: String)] = []
        for song in songs {
            guard let root = song.root, song.url.path.hasPrefix(root.path + "/") else { continue }
            var place = MusicPlace()
            place.title = song.tags.title
            place.artist = song.tags.artist
            place.albumArtist = song.tags.albumArtist
            place.album = song.tags.album
            guard let wanted = place.place(ext: song.url.pathExtension) else { continue }
            let relative = String(song.url.path.dropFirst(root.path.count + 1))
            let have = relative.split(separator: "/").map(String.init)
            let want = wanted.split(separator: "/").map(String.init)
            guard have.count == want.count, have.count >= 3 else { continue }
            for depth in [have.count - 2, have.count - 3] where have[depth] != want[depth] && TagEdit.samePath(have[depth], want[depth]) {
                let disk = root.appending(path: have[0 ... depth].joined(separator: "/"))
                if !folders.contains(where: { $0.disk.path == disk.path }) { folders.append((disk, want[depth])) }
            }
        }
        // Albums before artists, so the paths of the songs stay right while the artist folder is renamed after.
        for folder in folders.sorted(by: { $0.disk.pathComponents.count > $1.disk.pathComponents.count }) {
            let current = folder.disk.path
            let inside = songFiles(in: folder.disk)
            guard !inside.isEmpty, inside.allSatisfy({ path in paths.contains(path) || renamed.values.contains { $0.path == path } }) else { continue }
            let target = folder.disk.deletingLastPathComponent().appending(path: folder.wanted)
            guard rename(current, target.path) == 0 else { continue }
            log.info("renamed a folder to the case of its tags")
            for song in songs {
                let now = renamed[song.url.path]?.path ?? song.url.path
                guard now.hasPrefix(current + "/") else { continue }
                renamed[song.url.path] = URL(fileURLWithPath: target.path + now.dropFirst(current.count))
            }
        }
        return renamed
    }

    /// The files inside a folder and its folders, without hidden ones.
    private static func songFiles(in folder: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        else { return [] }
        var files: [String] = []
        while let url = walker.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { files.append(url.path) }
        }
        return files
    }
}

// MARK: Tags into a copy of an M4A

/// The tags of one M4A or MP4 put into a copy of another, atom by atom. The `meta` atom inside `moov/udta`, where the
/// tags of iTunes live, comes from the file that AVFoundation exported with the new tags. Every other atom of the
/// song stays as it was: its tracks (a chapter track among them), the Nero chapters of `udta/chpl` and the audio.
///
/// When the `moov` atom sits before the audio, as in a file made for streaming, a new size of the tags would move the
/// audio. A smaller `udta` then gets a `free` atom for the difference, and a bigger one moves the offsets of the
/// chunks in each track's `stco` or `co64` table by the same number of bytes.
enum MPEG4Tags {
    struct Atom {
        let type: String
        let start: Int
        let header: Int
        let end: Int
        var body: Int { start + header }
    }

    /// The file's index (`moov`) comes before its audio (`mdat`), the way a file optimised for streaming is written.
    static func indexFirst(_ url: URL) -> Bool {
        guard let source = try? Data(contentsOf: url, options: .alwaysMapped), let top = atoms(source, 0, source.count),
              let moov = top.first(where: { $0.type == "moov" }), let mdat = top.first(where: { $0.type == "mdat" })
        else { return false }
        return moov.start < mdat.start
    }

    /// Writes `output`, false when a file is laid out in a way that this doesn't handle: fragmented (`moof`), with
    /// QuickTime metadata beside `udta`, or with atoms whose sizes don't add up.
    static func splice(tagsOf exported: URL, into original: URL, writing output: URL) -> Bool {
        guard let source = try? Data(contentsOf: original, options: .alwaysMapped),
              let tagged = try? Data(contentsOf: exported, options: .alwaysMapped),
              let top = atoms(source, 0, source.count), !top.contains(where: { $0.type == "moof" }),
              let moov = only("moov", in: top), let children = atoms(source, moov.body, moov.end),
              !children.contains(where: { $0.type == "meta" }),
              let newTags = tags(in: tagged)
        else { return false }

        // The new udta: the tags of the export, then the original's atoms that aren't tags, like chpl.
        let udta = children.first { $0.type == "udta" }
        var udtaBody = newTags
        if let udta {
            guard let parts = atoms(source, udta.body, udta.end) else { return false }
            for part in parts where !isTags(part.type) { udtaBody.append(source[part.start ..< part.end]) }
        }
        let oldSize = moov.end - moov.start
        let otherSize = children.filter { $0.type != "udta" }.reduce(0) { $0 + $1.end - $1.start }
        var delta = 8 + otherSize + 8 + udtaBody.count - oldSize
        let audioAfter = top.contains { $0.type == "mdat" && $0.start > moov.start }
        if audioAfter, delta <= -8 {
            udtaBody.append(box("free", Data(count: -delta - 8)))
            delta = 0
        }
        if !audioAfter { delta = 0 }
        // A clone shares its blocks with the same song in other albums (`FileClone`). Moving its audio to make room for
        // a longer index would give every block a copy of its own, so the old index becomes free space and the new one
        // goes at the end, where the audio's offsets stay right.
        let appended = delta > 0 && (try? original.resourceValues(forKeys: [.mayShareFileContentKey]))?.mayShareFileContent == true
        if appended { delta = 0 }

        var moovBody = Data()
        for child in children where child.type != "udta" {
            var bytes = Data(source[child.start ..< child.end])
            if child.type == "trak", delta != 0 {
                guard shiftChunks(in: &bytes, by: delta, after: moov.end) else { return false }
            }
            moovBody.append(bytes)
        }
        moovBody.append(box("udta", udtaBody))
        let newMoov = box("moov", moovBody)

        guard FileManager.default.createFile(atPath: output.path, contents: nil), let handle = try? FileHandle(forWritingTo: output) else { return false }
        defer { try? handle.close() }
        do {
            if appended {
                try copy(source, 0 ..< moov.start, to: handle)
                // The old index keeps its bytes under the name of a `free` box, which every reader skips.
                let typeAt = moov.start + 4
                try copy(source, moov.start ..< typeAt, to: handle)
                try handle.write(contentsOf: Data("free".utf8))
                try copy(source, typeAt + 4 ..< source.count, to: handle)
                try handle.write(contentsOf: newMoov)
            } else {
                try copy(source, 0 ..< moov.start, to: handle)
                try handle.write(contentsOf: newMoov)
                try copy(source, moov.end ..< source.count, to: handle)
            }
        } catch {
            return false
        }
        return true
    }

    /// The atoms of `udta` that hold tags: the iTunes `meta` and QuickTime's own text atoms, like `©nam`.
    private static func isTags(_ type: String) -> Bool { type == "meta" || type.hasPrefix("©") }

    /// The tag atoms of the exported file's `moov/udta`, nil when it has none or keeps tags elsewhere.
    private static func tags(in data: Data) -> Data? {
        guard let top = atoms(data, 0, data.count), let moov = only("moov", in: top), let children = atoms(data, moov.body, moov.end),
              !children.contains(where: { $0.type == "meta" }), let udta = only("udta", in: children),
              let parts = atoms(data, udta.body, udta.end), parts.contains(where: { $0.type == "meta" })
        else { return nil }
        var tags = Data()
        for part in parts where isTags(part.type) { tags.append(data[part.start ..< part.end]) }
        return tags
    }

    /// Adds `delta` to the offsets of a track's chunks that point past `after`, in its `stco` or `co64` table.
    private static func shiftChunks(in trak: inout Data, by delta: Int, after: Int) -> Bool {
        guard let top = atoms(trak, 0, trak.count), let atom = only("trak", in: top),
              let mdia = atoms(trak, atom.body, atom.end).flatMap({ only("mdia", in: $0) }),
              let minf = atoms(trak, mdia.body, mdia.end).flatMap({ only("minf", in: $0) }),
              let stbl = atoms(trak, minf.body, minf.end).flatMap({ only("stbl", in: $0) }),
              let tables = atoms(trak, stbl.body, stbl.end)
        else { return false }
        for table in tables where table.type == "stco" || table.type == "co64" {
            let width = table.type == "co64" ? 8 : 4
            guard table.body + 8 <= table.end else { return false }
            let count = Int(read(trak, table.body + 4, 4))
            guard table.body + 8 + count * width <= table.end else { return false }
            for i in 0 ..< count {
                let at = table.body + 8 + i * width
                let old = Int(read(trak, at, width))
                guard old >= after else { continue }
                let new = old + delta
                guard new >= 0, width == 8 || new <= Int(UInt32.max) else { return false }
                for k in 0 ..< width { trak[trak.startIndex + at + k] = UInt8(truncatingIfNeeded: UInt64(new) >> UInt64(8 * (width - 1 - k))) }
            }
        }
        return true
    }

    /// The atoms between `from` and `to`, nil when their sizes don't add up to exactly that range.
    static func atoms(_ data: Data, _ from: Int, _ to: Int) -> [Atom]? {
        var list: [Atom] = []
        var offset = from
        while offset < to {
            guard to - offset >= 8 else { return nil }
            var size = Int(read(data, offset, 4))
            var header = 8
            if size == 1 {
                guard to - offset >= 16 else { return nil }
                size = Int(read(data, offset + 8, 8))
                header = 16
            } else if size == 0 {
                size = to - offset
            }
            guard size >= header, size <= to - offset else { return nil }
            let start = data.startIndex + offset + 4
            let type = String(bytes: data[start ..< start + 4], encoding: .isoLatin1) ?? ""
            list.append(Atom(type: type, start: offset, header: header, end: offset + size))
            offset += size
        }
        return list
    }

    private static func only(_ type: String, in atoms: [Atom]) -> Atom? {
        let found = atoms.filter { $0.type == type }
        return found.count == 1 ? found[0] : nil
    }

    private static func read(_ data: Data, _ offset: Int, _ width: Int) -> UInt64 {
        var value: UInt64 = 0
        for k in 0 ..< width { value = value << 8 | UInt64(data[data.startIndex + offset + k]) }
        return value
    }

    private static func box(_ type: String, _ body: Data) -> Data {
        let size = UInt32(8 + body.count)
        var atom = Data([UInt8(size >> 24), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)])
        atom.append(contentsOf: Array(type.utf8))
        atom.append(body)
        return atom
    }

    /// Copies a range of a mapped file in pieces of 8 MB, so a long song never sits in memory whole.
    private static func copy(_ data: Data, _ range: Range<Int>, to handle: FileHandle) throws {
        var at = range.lowerBound
        while at < range.upperBound {
            let end = min(at + (8 << 20), range.upperBound)
            try handle.write(contentsOf: data[data.startIndex + at ..< data.startIndex + end])
            at = end
        }
    }
}
