import SwiftUI

/// A level against the quietest and the loudest that it was over the last seconds, from 0 to 1. The levels of a dense
/// song stay high between its beats, and this spreads what is left of their movement over the whole range.
private struct TVLevelRange {
    private var low = 1.0
    private var high = 0.0

    mutating func spread(_ level: Float, over seconds: TimeInterval) -> Double {
        let level = Double(level)
        let drift = min(1, seconds / 2.5)
        low = level < low ? level : low + (level - low) * drift
        high = level > high ? level : high + (level - high) * drift
        // Sound that hardly changes, or silence, isn't stretched into beats.
        return min(1, max(0, (level - low) / max(high - low, 0.15)))
    }
}

/// The sound of the song that plays, travelling out through the grooves of its record in the vinyl cabinet: each beat
/// lights the grooves near the label and moves to the edge in under a second. The record's vinyl looks the same at every
/// angle beside its sleeve, so its turning alone doesn't show that the music plays.
struct TVGroovePulse: View {
    @Environment(TVPlayer.self) private var player
    let size: CGFloat
    /// The covers are riffled fast, and the grooves rest.
    let paused: Bool
    @State private var history = History()

    /// The grooves that light up, by their share of the record's radius: the ones that the sleeve doesn't cover.
    private static let radii: ClosedRange<CGFloat> = 0.56 ... 0.97
    private static let grooves = 18
    /// Seconds from the first groove to the last.
    private static let travel = 0.8

    @MainActor private final class History {
        private var values: [(time: TimeInterval, level: Double)] = []
        private var range = TVLevelRange()

        func add(_ level: Float, at time: TimeInterval) {
            let last = values.last?.time ?? time - 1 / 30
            guard time > last else { return }
            // Squared, so a beat is a narrow wave with dark grooves around it.
            let spread = range.spread(level, over: min(0.1, time - last))
            values.append((time, spread * spread))
            values.removeAll { time - $0.time > 1 }
        }

        func level(at time: TimeInterval) -> Double {
            values.last { $0.time <= time }?.level ?? 0
        }

        var silent: Bool { !values.contains { $0.level > 0.01 } }
    }

    var body: some View {
        let playing = player.playing
        TimelineView(.animation(minimumInterval: 1 / 30, paused: paused || !playing && history.silent)) { context in
            let now = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, area in
                let levels = player.levels
                history.add(playing ? levels.bass * 0.7 + levels.mid * 0.3 : 0, at: now)
                let middle = CGPoint(x: area.width / 2, y: area.height / 2)
                for i in 0 ..< Self.grooves {
                    let share = Double(i) / Double(Self.grooves - 1)
                    let lit = history.level(at: now - share * Self.travel)
                    guard lit > 0.01 else { continue }
                    let radius = area.width / 2 * (Self.radii.lowerBound + (Self.radii.upperBound - Self.radii.lowerBound) * share)
                    let ring = Path(ellipseIn: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2))
                    canvas.stroke(ring, with: .color(Theme.honeyText.opacity(lit * (0.75 - 0.35 * share))), lineWidth: 2)
                }
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Bars that move with the bass, the voices and the cymbals of the song that plays, and rest while it is paused.
struct TVPlayingBars: View {
    @Environment(TVPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Of the button that they are on, whose white plate takes black bars.
    @Environment(\.isFocused) private var focused
    @State private var ranges = Ranges()

    static let height: CGFloat = 28
    private static let rest: [Double] = [0.35, 0.7, 0.5, 0.25]

    @MainActor private final class Ranges {
        private var bass = TVLevelRange(), mid = TVLevelRange(), high = TVLevelRange()
        private var last: TimeInterval = 0
        private var heights = TVPlayingBars.rest

        func heights(_ levels: TVLevels, at time: TimeInterval) -> [Double] {
            guard time > last else { return heights }
            let dt = min(0.1, time - last)
            last = time
            let b = bass.spread(levels.bass, over: dt), m = mid.spread(levels.mid, over: dt), h = high.spread(levels.high, over: dt)
            let next = [b, (b + m) / 2, m, h].map { 0.18 + 0.82 * $0 }
            // Up at once with a beat, and down a little slower.
            heights = zip(heights, next).map { $0 + ($1 - $0) * min(1, dt * ($1 > $0 ? 24 : 12)) }
            return heights
        }
    }

    var body: some View {
        let moving = player.playing && !reduceMotion
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { context in
            let heights = moving ? ranges.heights(player.levels, at: context.date.timeIntervalSinceReferenceDate) : Self.rest
            HStack(spacing: 4) {
                ForEach(heights.indices, id: \.self) { i in
                    Capsule().frame(width: 5, height: Self.height * heights[i])
                }
            }
            .frame(height: Self.height)
        }
        .foregroundStyle(focused ? Color.black : player.playing ? Theme.honeyText : Theme.muted)
        .accessibilityHidden(true)
    }
}
