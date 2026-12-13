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

    /// What the rules read of a song. A song without an album tag shows its folder's name as its album, which the
    /// rules don't count as an album.
    static func entry(_ song: Song) -> Entry {
        Entry(title: song.title, artist: song.artist, album: song.albumless ? nil : song.album, track: song.trackNumber,
              tagged: song.untagged != true)
    }
}
