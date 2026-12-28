import Foundation

/// What Muskey asks noiseblend.com for while Noiseblend integration is on, as the card under the switch in Settings
/// lists it on the Mac and the iPhone. The web remote's Settings has the same list in `Web/remote.html`.
///
/// Spotify links that are pasted or dropped are read through Noiseblend with the switch off too, since that read is
/// the one way that Muskey has to list a Spotify album or playlist, so they aren't one of the features here.
enum NoiseblendFeature: CaseIterable, Identifiable {
    /// `KeyLookup`: the key of a song that a listen starts on.
    case keys
    /// `KeyLookup`: the tempo shown before a listen measured one, which also picks the octave of the tempo it measures.
    case tempo
    /// `NoiseblendMatch.match`: a suggestion in the tag editor.
    case tags
    /// `NoiseblendMatch.releaseYear` and `albumYear`: the year in the tags of an album or song that was downloaded.
    case years
    /// `ArtistGenres`: the genres that Smart order mixes similar albums by.
    case genres
    /// `ArtistTies`: which artists belong together, for the queues of the blends.
    case ties
    /// `OnlineLinks`: the Spotify page in Open in, in place of a search.
    case spotify
    /// `ArtistPicture`: the artist's picture as the cover of Singles and Live songs without cover art.
    case pictures

    var id: Self { self }

    /// The fields of a song that the requests carry: title, artist, album and length for a song, the album and its
    /// artist for a year, and the names of the library's artists for genres and for related artists.
    static let sent = "Song title · Artist · Album · Length"

    /// Noiseblend's site, which the arrow beside the switch opens.
    static let site = URL(string: "https://noiseblend.com")!

    /// The features that the iPhone asks Noiseblend for itself. Keys and tempos come only from a Mac's lookups.
    static let onIPhone: [Self] = [.tags, .years, .genres, .ties, .spotify, .pictures]

    var name: String {
        switch self {
        case .keys: "Song keys"
        case .tempo: "BPM"
        case .tags: "Tag suggestions"
        case .years: "Album years"
        case .genres: "Artist genres"
        case .ties: "Related artists"
        case .spotify: "Spotify pages"
        case .pictures: "Artist pictures"
        }
    }

    var symbol: String {
        switch self {
        case .keys: "pianokeys"
        case .tempo: "metronome"
        case .tags: "tag"
        case .years: "calendar"
        case .genres: "guitars"
        case .ties: "person.2"
        case .spotify: "arrow.up.right.square"
        case .pictures: "person.crop.square"
        }
    }

    var help: String {
        switch self {
        case .keys: "Show the key of a playing song before a listen detects it"
        case .tempo: "Show the BPM of a playing song before a listen measures it"
        case .tags: "Suggest Noiseblend's match of a song in the tag editor"
        case .years: "Write the release year into the tags of downloaded albums"
        case .genres: "Mix similar albums that were never played into Smart order"
        case .ties: "Pick artists that belong together for the queue of a blend"
        case .spotify: "Open the Spotify page of a song in Open in, instead of a search"
        case .pictures: "Use the artist's picture as the cover of Singles and Live songs without cover art"
        }
    }
}
