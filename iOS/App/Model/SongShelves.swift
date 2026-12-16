import Foundation

/// The iPhone's songs on the shelves of `AlbumShelves`, whose rules the Mac's library shares.
extension AlbumShelves {
    /// The shelf of each song that goes in one, by song id.
    static func shelves(of songs: [Song]) -> [String: AlbumShelf] {
        let found = shelves(of: songs.map(entry))
        var shelves: [String: AlbumShelf] = [:]
        for (song, shelf) in zip(songs, found) {
            if let shelf { shelves[song.id] = shelf }
        }
        return shelves
    }

    /// The ids of the songs that are the only one of their album.
    static func aloneIDs(of songs: [Song]) -> Set<String> {
        Set(zip(songs, alone(songs.map(entry))).filter(\.1).map(\.0.id))
    }

    /// What the rules read of a song. A song without an album tag shows its folder's name as its album, which the
    /// rules don't count as an album. A track of a session stays in its album, even when the session has one track.
    static func entry(_ song: Song) -> Entry {
        Entry(title: song.title, artist: song.albumOwner, album: song.albumless ? nil : song.album, track: song.trackNumber,
              tagged: song.untagged != true, mark: song.session != nil ? .album : song.shelfMark)
    }
}
