import Foundation

extension SongSound {
    /// A measure made up from a song's title, the same at every launch: one of five kinds of music, from quiet piano to loud
    /// electronic music. The mocks of the iPhone and of the Apple TV measure their songs with it.
    static func mock(of song: Song) -> SongSound? {
        let hash = StudioRecording.stableHash(song.title + song.artist), kind = Double(hash % 5) / 4
        func near(_ value: Double, _ spread: Double, _ shift: UInt64) -> Double { value + (Double((hash >> shift) % 100) / 100 - 0.5) * spread }
        let features = (0 ..< SongSound.size).map { i in Float(sin(Double(i) * (0.7 + kind)) + near(0, 0.6, UInt64(i % 50))) }
        return SongSound(features: features, confidences: ["piano": kind < 0.3 ? 0.6 : 0.01, "electric_guitar": (0.4 ... 0.6).contains(kind) ? 0.7 : 0.01,
                                                           "singing": hash % 3 == 0 ? 0.02 : 0.6, "drum_kit": kind * 0.7, "synthesizer": kind > 0.7 ? 0.6 : 0.01],
                         danceability: near(0.9 + kind * 0.7, 0.3, 8), onsets: near(1 + kind * 4, 1, 16), brightness: near(900 + kind * 2400, 300, 24),
                         loudness: near(-20 + kind * 13, 2, 32), range: near(6, 4, 40))
    }
}
