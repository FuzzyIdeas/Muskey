import Foundation

/// The two shelves and the hidden albums of this Mac's library (`ShelfMarks`), which the vinyl cabinet shows and every
/// iPhone, iPad and Apple TV that shows the Mac's albums reads and changes through `/api/shelves`. The Mac keeps every
/// change with its time, and each device merges by album, so the newest change wins.
///
/// The hidden albums that the Mac kept by themselves before the lists were shared come over with the times they were
/// hidden, and are kept in the shared lists from their first change.
@MainActor
enum AlbumMarks {
    private static let key = "shelfMarks"
    /// The list of hidden albums that the Mac kept before the lists were shared, by `MacAlbum.id` with the time each was
    /// hidden.
    private static let oldHiddenKey = "hiddenAlbums"
    /// Where the lists are kept: the app's defaults, or a domain of their own in self-tests.
    static var defaults = UserDefaults.standard {
        didSet { cache = nil }
    }

    /// Posted on the main thread after a device changed the lists.
    static let changed = Notification.Name("com.lowtechguys.Muskey.albumMarksChanged")

    /// Told when an album was hidden or shown again, here or on another device.
    static var onHidden: () -> Void = {}

    private static var cache: ShelfMarks?

    static var marks: ShelfMarks {
        if let cache { return cache }
        let marks: ShelfMarks
        if let data = defaults.data(forKey: key), let stored = try? JSONDecoder().decode(ShelfMarks.self, from: data) {
            marks = stored
        } else {
            // Read again on every launch until the first change, so that a launch (or a self-test) writes nothing.
            marks = ShelfMarks.migrated(hidden: defaults.dictionary(forKey: oldHiddenKey) as? [String: Double] ?? [:])
        }
        cache = marks
        return marks
    }

    private static func save(_ marks: ShelfMarks) {
        let hidden = cache?.hiddenTimes.keys
        cache = marks
        defaults.set(try? JSONEncoder().encode(marks), forKey: key)
        if hidden != marks.hiddenTimes.keys { onHidden() }
    }

    /// Changes the lists on this Mac.
    static func change(_ body: (inout ShelfMarks) -> Void) {
        var marks = marks
        body(&marks)
        guard marks != self.marks else { return }
        save(marks)
    }

    /// Takes the changes that a device sent, the newer ones of each album, and gives the lists after them.
    static func merge(_ incoming: ShelfMarks) -> ShelfMarks {
        var marks = marks
        if marks.merge(incoming) {
            save(marks)
            NotificationCenter.default.post(name: changed, object: nil)
        } else if marks != self.marks {
            // Only names that the Mac didn't have.
            save(marks)
        }
        return marks
    }
}

/// The albums hidden on this Mac, by `MacAlbum.id`, with the time that each one was hidden (seconds since 1970), from
/// the shared lists. The vinyl cabinet leaves them out of Albums and Artists and shows them in the Hidden tab, newest
/// first. Nothing is deleted.
@MainActor
enum HiddenAlbums {
    /// Where the lists are kept: the app's defaults, or a domain of their own in self-tests.
    static var defaults: UserDefaults {
        get { AlbumMarks.defaults }
        set { AlbumMarks.defaults = newValue }
    }

    static var all: [String: Double] { AlbumMarks.marks.hiddenTimes }

    /// Hides an album, or shows it again. `at` keeps the time of an album that a tag edit gave another id.
    static func set(_ id: String, hidden: Bool, at time: Double? = nil, title: String? = nil, artist: String? = nil) {
        AlbumMarks.change { $0.setHidden(id, hidden, at: time ?? Date().timeIntervalSince1970, title: title, artist: artist) }
    }
}
