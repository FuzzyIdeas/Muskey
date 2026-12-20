import CoreGraphics

/// How the lines of timed lyrics look around the one sung now, on the iPhone's and iPad's lyrics and on the TV.
enum LyricsLook {
    /// How much larger the current line is drawn. Every line is laid out at the same size and weight and the current
    /// one is only scaled up from its leading edge, so its words keep their places and line breaks as it becomes current.
    static let lift: CGFloat = 1.05

    /// The line just before and the two after the sharp one are easy to read, so the next words can be seen coming;
    /// the rest are dimmer. The sharp line itself is the current one, in honey, or the line that a finger scrolled to.
    static func opacity(_ distance: Int) -> Double {
        switch distance {
        case 0: 1
        case 1: 0.62
        case -1, 2: 0.46
        case -2, 3: 0.34
        default: 0.24
        }
    }

    /// Lines away from the current one go out of focus, a little more for each line, at the iPhone's size of the lines.
    static func blur(_ distance: Int) -> CGFloat {
        switch abs(distance) {
        case 0: 0
        case 1: 0.5
        case 2: 1.2
        default: 2
        }
    }
}
