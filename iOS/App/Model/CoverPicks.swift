import Foundation

/// The song picked for the cover of each album when its cover was last read. A device keeps the covers it has drawn, so
/// a pick made on another one, which arrives with the songs, has to make it read the album's cover again.
@MainActor
enum CoverPicks {
    private static let key = "coverPicks"

    /// The covers (`Song.coverID`) of the albums and shelves whose picked song or picture isn't the one that `defaults`
    /// remembers. Remembers the new ones.
    static func changed(in albums: [Album], defaults: UserDefaults = .standard) -> Set<String> {
        let old = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        var new = old, changed: Set<String> = []
        for album in albums {
            let picked = album.pickedCover.map { song in song.id + (song.albumPicture.map { "|" + $0 } ?? "") }
            guard picked != old[album.id] else { continue }
            new[album.id] = picked
            changed.insert(album.shelf == nil ? album.id : Album.shelfCoverID(album.id))
        }
        if !changed.isEmpty { defaults.set(new, forKey: key) }
        return changed
    }
}
