import Foundation

// Compiled into the Mac app, the `muskey` tool, the iPhone and iPad app and the Apple TV app, which all share a Mac's
// shelves and hidden albums.

/// The albums put on the top shelf, the ones put on the bottom shelf and the hidden ones in the library of one Mac, which
/// the Mac keeps for every iPhone, iPad and Apple TV that shows its albums (`GET` and `POST /api/shelves`).
///
/// Each album keeps the last change of each list with the time it was made: put on a shelf or taken off it, hidden or
/// shown again. A merge keeps the newer change of each album, so a device that was away while another one
/// changed an album doesn't undo that change when it comes back with its older one. Changes are never removed, since
/// an album taken off the shelf has to stay off on the devices that saw it on.
///
/// Albums are named by the id that the iPhone's `Song.albumID` and the Mac's `MacAlbum.id` both make from the album's
/// artist and title in lower case (`AlbumShelves.albumKey`), and by `AlbumShelves.id` for an artist's Singles and Live.
struct ShelfMarks: Codable, Equatable, Sendable {
    struct Mark: Codable, Equatable, Sendable {
        /// On the shelf, or hidden. False after the album was taken off the shelf, or shown again.
        var on: Bool
        /// When it changed, in seconds since 1970. For an album on a shelf, the time that it was put there, which orders the
        /// shelf; for a hidden album, the time that it was hidden, which orders the list of them.
        var at: Double
        /// The album's title and artist, for the list of hidden albums on a device that doesn't have the album's songs.
        var title: String?
        var artist: String?
    }

    /// The top shelf, by album id.
    var top: [String: Mark] = [:]
    /// The bottom shelf, by album id.
    var bottom: [String: Mark] = [:]
    /// The hidden albums, by album id. A hidden album stands on no shelf, and goes back to its own once it is shown again.
    var hidden: [String: Mark] = [:]

    init(top: [String: Mark] = [:], bottom: [String: Mark] = [:], hidden: [String: Mark] = [:]) {
        self.top = top
        self.bottom = bottom
        self.hidden = hidden
    }

    /// The lists kept or sent by a version without the bottom shelf have no `bottom`.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        top = try values.decodeIfPresent([String: Mark].self, forKey: .top) ?? [:]
        bottom = try values.decodeIfPresent([String: Mark].self, forKey: .bottom) ?? [:]
        hidden = try values.decodeIfPresent([String: Mark].self, forKey: .hidden) ?? [:]
    }

    /// A change older than every real one: the time of the changes that came from the lists kept before the lists were
    /// shared, which didn't keep when each change was made. Any change made on another device since wins over them.
    static let unknownTime: Double = 1

    var isEmpty: Bool { top.isEmpty && bottom.isEmpty && hidden.isEmpty }

    /// When the album was put on the top shelf, or nil while it isn't there. Two devices can put an album on both shelves,
    /// each while the other was away, and then it stands on the one that it was put on last.
    func topTime(of id: String) -> Double? {
        guard let mark = top[id], mark.on else { return nil }
        if let other = bottom[id], other.on, other.at > mark.at { return nil }
        return mark.at
    }

    /// When the album was put on the bottom shelf, or nil while it isn't there.
    func bottomTime(of id: String) -> Double? {
        guard let mark = bottom[id], mark.on else { return nil }
        if let other = top[id], other.on, other.at >= mark.at { return nil }
        return mark.at
    }

    /// The albums on the top shelf with the time each was put there.
    var topTimes: [String: Double] { Dictionary(uniqueKeysWithValues: top.keys.compactMap { id in topTime(of: id).map { (id, $0) } }) }
    /// The albums on the bottom shelf with the time each was put there.
    var bottomTimes: [String: Double] { Dictionary(uniqueKeysWithValues: bottom.keys.compactMap { id in bottomTime(of: id).map { (id, $0) } }) }
    /// The hidden albums with the time each was hidden.
    var hiddenTimes: [String: Double] { hidden.compactMapValues { $0.on ? $0.at : nil } }
    /// The ids of the hidden albums, the one hidden last first.
    var hiddenOrder: [String] {
        hidden.filter(\.value.on).sorted { $0.value.at != $1.value.at ? $0.value.at > $1.value.at : $0.key < $1.key }.map(\.key)
    }

    /// Whether `new` is the change that a merge keeps over `old`: the newer one, and for two made at the same time the
    /// one that puts the album on the shelf or hides it, so every device ends with the same lists.
    static func wins(_ new: Mark, over old: Mark?) -> Bool {
        guard let old else { return true }
        if new.at != old.at { return new.at > old.at }
        return new.on && !old.on
    }

    /// Takes every change of `other` that is newer than this one's for the same album. Returns whether a list changed.
    @discardableResult
    mutating func merge(_ other: ShelfMarks) -> Bool {
        let top = Self.merged(self.top, other.top), bottom = Self.merged(self.bottom, other.bottom), hidden = Self.merged(self.hidden, other.hidden)
        let changed = top.changed || bottom.changed || hidden.changed
        self.top = top.marks
        self.bottom = bottom.marks
        self.hidden = hidden.marks
        return changed
    }

    private static func merged(_ mine: [String: Mark], _ theirs: [String: Mark]) -> (marks: [String: Mark], changed: Bool) {
        var marks = mine, changed = false
        for (id, mark) in theirs {
            let old = marks[id]
            if wins(mark, over: old) {
                var mark = mark
                if mark.title == nil { (mark.title, mark.artist) = (old?.title, old?.artist) }
                marks[id] = mark
                changed = true
            } else if var kept = old, kept.title == nil, mark.title != nil {
                // The album's name, which only the other side knew.
                (kept.title, kept.artist) = (mark.title, mark.artist)
                marks[id] = kept
            }
        }
        return (marks, changed)
    }

    /// Puts an album on the top shelf, off the bottom one, or takes it off, at `time`.
    mutating func setTop(_ id: String, _ on: Bool, at time: Double = Date().timeIntervalSince1970, title: String? = nil, artist: String? = nil) {
        if on, bottom[id]?.on == true { setBottom(id, false, at: time) }
        top[id] = Mark(on: on, at: time, title: title ?? top[id]?.title, artist: artist ?? top[id]?.artist)
    }

    /// Puts an album on the bottom shelf, off the top one, or takes it off, at `time`.
    mutating func setBottom(_ id: String, _ on: Bool, at time: Double = Date().timeIntervalSince1970, title: String? = nil, artist: String? = nil) {
        if on, top[id]?.on == true { setTop(id, false, at: time) }
        bottom[id] = Mark(on: on, at: time, title: title ?? bottom[id]?.title, artist: artist ?? bottom[id]?.artist)
    }

    /// Hides an album or shows it again, at `time`.
    mutating func setHidden(_ id: String, _ on: Bool, at time: Double = Date().timeIntervalSince1970, title: String? = nil, artist: String? = nil) {
        hidden[id] = Mark(on: on, at: time, title: title ?? hidden[id]?.title, artist: artist ?? hidden[id]?.artist)
    }

    /// A tag edit gave an album another id: the new id takes the album's place on its shelf and among the hidden albums,
    /// with the times it had, and the old id is taken off them at `time` unless an album still has it.
    mutating func carry(from old: String, to new: String, keepOld: Bool = false, at time: Double = Date().timeIntervalSince1970) {
        guard old != new else { return }
        func carry(_ marks: inout [String: Mark]) {
            guard let mark = marks[old], mark.on else { return }
            if Self.wins(mark, over: marks[new]) { marks[new] = mark }
            if !keepOld { marks[old] = Mark(on: false, at: max(time, mark.at), title: mark.title, artist: mark.artist) }
        }
        carry(&top)
        carry(&bottom)
        carry(&hidden)
    }

    /// The lists kept before they were shared: the times that albums were put on the top shelf by id (0 for an album
    /// taken off it), and the hidden albums with the times they were hidden, or with no time, oldest first. A change
    /// whose time is unknown counts as older than every change made since.
    static func migrated(top: [String: Double] = [:], hidden: [String: Double] = [:], hiddenInOrder: [(id: String, title: String?, artist: String?)] = []) -> ShelfMarks {
        var marks = ShelfMarks()
        for (id, time) in top {
            marks.top[id] = time > 0 ? Mark(on: true, at: time) : Mark(on: false, at: unknownTime)
        }
        for (id, time) in hidden {
            marks.hidden[id] = Mark(on: true, at: time)
        }
        for (i, album) in hiddenInOrder.enumerated() where marks.hidden[album.id] == nil {
            marks.hidden[album.id] = Mark(on: true, at: unknownTime + Double(i), title: album.title, artist: album.artist)
        }
        return marks
    }

    /// A title for an album that only its id names, in lower case as ids are: the part after the artist.
    static func fallbackTitle(of id: String) -> String {
        let parts = id.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
        let title = parts.count > 1 ? parts[1] : Substring(id)
        return String(title.drop { $0 == "\u{1E}" })
    }

    /// The artist part of an album's id, in lower case.
    static func fallbackArtist(of id: String) -> String? {
        let parts = id.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
        return parts.count > 1 && !parts[0].isEmpty ? String(parts[0]) : nil
    }
}
