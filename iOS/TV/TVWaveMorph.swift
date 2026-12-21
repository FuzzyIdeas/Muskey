import Foundation

/// The bars that the TV's seek bar draws while one song's waveform turns into the next one's.
///
/// The player forgets a song's waveform when the next song starts, and gets the next one from the Mac or the file a
/// moment later. Drawn straight from the player, the seek bar went empty and then showed the new bars at once, which
/// read as a flicker. The seek bar keeps the bars that it drew until the new ones arrive, and then each bar grows or
/// shrinks to its new height over `length` seconds. A song whose waveform never comes flattens out after `patience`.
///
/// It is a class that the seek bar keeps in `@State` and asks on every frame, so the morph redraws nothing else.
final class TVWaveMorph {
    static let length = 0.7
    static let patience = 4.0

    private struct Source: Equatable {
        var bars: [Float]
        var duration: Double
    }

    private var from: Source?
    private var to: Source?
    private var start = Date.distantPast
    /// The columns of each source at the last width, which the morph mixes on every frame.
    private var cached: (width: CGFloat, pitch: CGFloat, from: [Float], to: [Float])?

    /// The bars of the song's waveform arrived, or the song has none after waiting for it (empty bars).
    func show(_ bars: [Float], duration: Double, at date: Date) {
        let next = Source(bars: bars, duration: duration)
        guard next != to else { return }
        guard to != nil else {
            to = next
            return
        }
        // Mid-way through a morph, the bars on screen are close enough to the ones that it was heading to.
        from = to
        to = next
        start = date
        cached = nil
    }

    /// Whether the bars are still changing at `date`.
    func moving(at date: Date) -> Bool {
        from != nil && date.timeIntervalSince(start) < Self.length
    }

    /// The columns to draw at `date`, laid out as `WaveBars.columnLevels` lays out one row of the whole song.
    func columns(width: CGFloat, pitch: CGFloat, at date: Date) -> WaveBars.Columns {
        guard let to else { return ([-1], 1, 0) }
        let count = Int(width / pitch) + 2
        if cached == nil || cached?.width != width || cached?.pitch != pitch {
            cached = (width, pitch, from.map { Self.levels($0, width: width, pitch: pitch, count: count) } ?? [],
                      Self.levels(to, width: width, pitch: pitch, count: count))
        }
        guard let cached else { return ([-1], 1, 0) }
        let t = min(1, max(0, date.timeIntervalSince(start) / Self.length))
        guard from != nil, t < 1, cached.from.count == cached.to.count else {
            if t >= 1 { from = nil }
            return (cached.to, count, 0)
        }
        let e = Float(t * t * (3 - 2 * t))
        let mixed = zip(cached.from, cached.to).map { old, new -> Float in
            // A column past the end of one of the songs grows from nothing or shrinks to nothing, and stays past the
            // end once the morph is over.
            let a = max(0, old), b = max(0, new)
            let level = a + (b - a) * e
            return new < 0 && e > 0.999 ? -1 : level
        }
        return (mixed, count, 0)
    }

    private static func levels(_ source: Source, width: CGFloat, pitch: CGFloat, count: Int) -> [Float] {
        guard !source.bars.isEmpty, source.duration > 0 else { return Array(repeating: 0, count: count) }
        let grid = WaveBars.columnLevels([source.bars], width: width, range: (0, source.duration), duration: source.duration, pitch: pitch)
        guard grid.levels.count == count else { return Array(grid.levels.prefix(count)) + Array(repeating: -1, count: max(0, count - grid.levels.count)) }
        return grid.levels
    }
}
