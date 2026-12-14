import AVFoundation

enum ChordDetector {
    static func duration(_ url: URL) async -> Double {
        let seconds = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
        return seconds.isFinite ? seconds : 0
    }

    /// Reads the whole file and finds its beats and chords (`SongGrid.analyse`).
    static func analyse(_ url: URL, duration: Double) async -> SongGrid? {
        let samples = await LoopSnap.excerpt(url, from: 0, to: duration + 1)
        guard samples.count > Int(LoopSnap.rate * 10) else { return nil }
        return SongGrid.analyse(samples, duration: duration)
    }
}

/// The chords over the lyrics: the song's chords, moved with the pitch change and down by the capo.
struct SongChords: Equatable {
    let marks: [ChordMark]
    let shift: Int
    let capo: Int

    var move: Int { shift - capo }
}
