import Foundation

extension ReplayGain {
    /// The linear gain of loudness normalization for `song`, on the iPhone, the iPad and the TV. With `album`, the album
    /// that plays in its order, one artist's album whose songs all have a loudness gets one gain for all of them, so they
    /// keep the levels that they were mastered at. Otherwise the song gets its own. Nil while its loudness isn't known.
    static func level(of song: Song, playedIn album: Album?) -> Float? {
        var loudness = song.loudness, peak = song.peak
        if let album, album.masteredTogether, album.songs.count > 1, album.songs.allSatisfy({ $0.loudness != nil }),
           let shared = albumLoudness(album.songs.map { ($0.loudness ?? 0, max($0.duration, 1)) }) {
            loudness = shared
            peak = album.songs.compactMap(\.peak).max()
        }
        return loudness.map { level(loudness: $0, peak: peak) }
    }

    static func level(loudness: Double, peak: Double?) -> Float {
        Float(pow(10, playbackGain(loudness: loudness, peak: peak) / 20))
    }
}
