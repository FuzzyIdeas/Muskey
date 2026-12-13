import Foundation
import os

/// The artists and albums of the library on this Mac, for completing what is typed in a tag field, as iTunes did. Each
/// name counts the songs that have it, and the name with the most songs is offered first.
enum LibraryNames {
    private static let completions = OSAllocatedUnfairLock<(artists: LibraryCompletion, albums: LibraryCompletion)?>(initialState: nil)

    /// Counts the names of the library's songs, from the tags that the library read for its albums.
    static func remember(_ tags: [WebLibrary.AlbumTags?]) {
        var artists: [String: Int] = [:], albums: [String: Int] = [:]
        for tag in tags {
            guard let tag else { continue }
            if let artist = tag.artist?.trimmingCharacters(in: .whitespaces), !artist.isEmpty { artists[artist, default: 0] += 1 }
            if let album = tag.album?.trimmingCharacters(in: .whitespaces), !album.isEmpty { albums[album, default: 0] += 1 }
        }
        let made = (LibraryCompletion(names: artists.map { ($0.key, $0.value) }), LibraryCompletion(names: albums.map { ($0.key, $0.value) }))
        completions.withLock { $0 = made }
    }

    /// The names that complete `field`: the artists for Artist and Album artist, the albums for Album, none for the others.
    static func completion(for field: TagField) -> LibraryCompletion? {
        switch field {
        case .artist, .albumArtist: completions.withLock { $0?.artists }
        case .album: completions.withLock { $0?.albums }
        default: nil
        }
    }
}
