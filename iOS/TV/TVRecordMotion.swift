import Foundation

/// How the TV's record label turns. It turns clockwise at an even speed while the song plays, and through each loud
/// part of the song (TVEnergyPlan) it turns the other way:
///
/// - Before the loud part starts, the record slows to a stop, the way a spring that reaches the end of its stretch
///   stops what pulls it, and waits there for the music.
/// - On the first moment of the loud part, the spring pulls it back: it whips the other way, fast for the first tenths
///   of a second, and settles at its even speed.
/// - When the song calms down, the record slows over two seconds to a crawl, rests, and starts clockwise again slowly,
///   as if something held it back, until it turns at its even speed.
///
/// The angle is added up frame by frame, so each change starts from the speed that the record has at that moment.
/// It is a class that a view keeps in `@State` and asks on every frame of a TimelineView, without redrawing anything.
final class TVRecordMotion {
    /// Seconds that the record takes to slow to a stop before a loud part.
    static let windUp = 0.7
    /// The longest that it waits stopped for the loud part, when the music comes later than the plan says.
    static let strain = 1.0
    /// How many times its even speed the whip back reaches, and how fast that fades, in seconds.
    static let whip = 12.0
    static let whipFade = 0.14
    /// The calming down: seconds to slow to a crawl, to rest, and to come back to the even speed.
    static let slowing = 2.2
    static let rest = 0.5
    static let waking = 3.0

    private enum Phase {
        /// An even speed, clockwise for 1 and the other way for -1.
        case cruise(Double)
        /// Slowing to a stop before a loud part, from the speed that it had.
        case windUp(from: Double, at: Date)
        /// Stopped, waiting for the loud part.
        case strain(at: Date)
        /// The spring pulls it the other way.
        case whip(at: Date)
        /// Slowing to a crawl, resting and starting clockwise again.
        case calm(from: Double, at: Date)
    }

    private var phase = Phase.cruise(1)
    private var angle = 0.0
    private var speed = 0.0
    private var last: Date?
    private var lastPosition: Double?

    /// The label's angle in degrees at `date`.
    /// - Parameters:
    ///   - turning: the song is heard, and the record turns
    ///   - even: the even speed, in degrees a second
    ///   - rate: the seconds of the song that go by in a second, for the tempo that it plays at
    ///   - position: the moment of the song that is heard
    ///   - lifts: the loud parts of the song
    func angle(at date: Date, turning: Bool, even: Double, rate: Double, position: Double, lifts: [TVEnergyPlan.Lift]) -> Double {
        guard turning else {
            last = nil
            lastPosition = nil
            return angle
        }
        let dt = last.map { min(0.1, max(0, date.timeIntervalSince($0))) } ?? 0
        last = date
        defer { lastPosition = position }

        let inside = lifts.first { position >= $0.start && position < $0.end }
        // A jump in the song, or a song that starts inside a loud part: the record changes direction the way it would
        // have, without waiting for a start that already went by.
        if let before = lastPosition, abs(position - before - dt * rate) > 1 {
            switch (phase, inside) {
            case (.cruise(1), .some), (.windUp, .some), (.strain, .some), (.calm, .some): phase = .whip(at: date)
            case (.cruise(-1), nil), (.whip, nil): phase = .calm(from: speed, at: date)
            default: break
            }
        }

        let lead = Self.windUp * rate
        let next = lifts.first { $0.start > position - 0.05 && $0.start - position <= lead }
        switch phase {
        case .cruise(let direction):
            if direction > 0 {
                if next != nil {
                    phase = .windUp(from: speed, at: date)
                } else if inside != nil, lastPosition == nil {
                    phase = .whip(at: date)
                }
            } else if inside == nil {
                phase = .calm(from: speed, at: date)
            }
        case .windUp(_, let at), .strain(let at):
            let waited = date.timeIntervalSince(at)
            if inside != nil || waited > Self.windUp + Self.strain {
                phase = .whip(at: date)
            } else if case .windUp = phase, waited >= Self.windUp {
                phase = .strain(at: date)
            }
        case .whip(let at):
            if inside == nil, next == nil, date.timeIntervalSince(at) > 1 {
                phase = .calm(from: speed, at: date)
            } else if date.timeIntervalSince(at) > 1.2 {
                phase = .cruise(-1)
            }
        case .calm(_, let at):
            if next != nil {
                phase = .windUp(from: speed, at: date)
            } else if date.timeIntervalSince(at) >= Self.slowing + Self.rest + Self.waking {
                phase = .cruise(1)
            }
        }

        speed = Self.speed(of: phase, at: date, even: even)
        angle += speed * dt
        return angle
    }

    private static func speed(of phase: Phase, at date: Date, even: Double) -> Double {
        switch phase {
        case .cruise(let direction):
            return even * direction
        case let .windUp(from, at):
            // A spring slows what it holds harder the further it stretches: the speed falls as a quarter of a cosine.
            let t = min(1, date.timeIntervalSince(at) / windUp)
            return from * cos(t * .pi / 2)
        case .strain:
            return 0
        case .whip(let at):
            let t = date.timeIntervalSince(at)
            // Fast for the first tenths of a second, then a small bounce back before the even speed.
            let pull = whip * exp(-t / whipFade)
            let bounce = 0.5 * exp(-t / 0.45) * sin(min(t, 1.2) * .pi / 0.6)
            return -even * (1 + pull - bounce)
        case let .calm(from, at):
            let t = date.timeIntervalSince(at)
            if t < slowing {
                return from * exp(-3 * t / slowing)
            }
            if t < slowing + rest {
                // From the crawl to a standstill.
                return from * exp(-3) * (1 - (t - slowing) / rest)
            }
            let u = min(1, (t - slowing - rest) / waking)
            // A slow start that gathers speed, unevenly at first, as if the record had to push through something.
            let ramp = u * u * (3 - 2 * u)
            let grip = 1 - 0.35 * (1 - ramp) * (0.5 + 0.5 * cos(2 * .pi * (t - slowing - rest) / 0.5))
            return even * ramp * grip
        }
    }
}
