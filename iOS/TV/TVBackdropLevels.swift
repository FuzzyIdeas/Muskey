import simd

/// The levels that the backdrop's looks read for their light: bass, mids, highs and loudness, slowed down so the light
/// swells with the phrases of the music instead of jumping with each of its notes.
///
/// The levels themselves rise within a few hundredths of a second. Read directly, they lit up most of a big dark screen
/// with every plucked note or strum, three to ten times a second, which reads as flashing. Quiet songs with notes far
/// apart flashed the most, because their loudness drops back between notes. Two easing stages in a row let the light
/// follow changes that last half a second or more and drop the quicker ones, which the eye sees as flicker.
struct TVBackdropLevels {
    /// Seconds for each stage to move most of the way up to a louder reading, and down to a quieter one.
    static let rise: Float = 0.18
    static let fall: Float = 0.35

    private var first = SIMD4<Float>(repeating: 0)
    private(set) var value = SIMD4<Float>(repeating: 0)

    mutating func step(toward target: SIMD4<Float>, seconds: Float) {
        let up = 1 - exp(-seconds / Self.rise), down = 1 - exp(-seconds / Self.fall)
        func ease(_ current: SIMD4<Float>, _ goal: SIMD4<Float>) -> SIMD4<Float> {
            var next = current
            for i in 0 ..< 4 { next[i] += (goal[i] - current[i]) * (goal[i] > current[i] ? up : down) }
            return next
        }
        first = ease(first, target)
        value = ease(value, first)
    }
}
