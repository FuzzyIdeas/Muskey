import Foundation

/// The albums hidden on this Mac, by `MacAlbum.id`, with the time that each one was hidden (seconds since 1970). The
/// vinyl cabinet leaves them out of Albums and Artists and shows them in the Hidden tab, newest first. Nothing is
/// deleted, and the iPhone keeps a list of its own.
enum HiddenAlbums {
    private static let key = "hiddenAlbums"
    /// Where the list is kept: the app's defaults, or a domain of their own in self-tests.
    nonisolated(unsafe) static var defaults = UserDefaults.standard

    static var all: [String: Double] {
        defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
    }

    /// Hides an album, or shows it again. `at` keeps the time of an album that a tag edit gave another id.
    static func set(_ id: String, hidden: Bool, at time: Double? = nil) {
        var all = all
        all[id] = hidden ? time ?? Date().timeIntervalSince1970 : nil
        defaults.set(all, forKey: key)
    }
}
