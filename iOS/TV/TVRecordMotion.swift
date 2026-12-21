import Foundation

/// How the TV's record label turns. It turns clockwise at an even speed while the song plays, and through each loud
/// part of the song (TVEnergyPlan) it turns the other way:
///
/// - Before the loud part starts, the record winds a spring: it turns on a good way further, faster at first and then
///   slower as the spring stretches, until it stops at the spring's full stretch and waits there for the music.
/// - On the first moment of the loud part, the spring lets go: the record starts back from standing still, gathers speed
///   the way a released spring does, gives back the whole angle that it wound and runs on into its even speed the other
///   way, with no jump in speed anywhere.
/// - When the song calms down, the record slows over two seconds to a crawl, rests, and starts clockwise again slowly,
///   as if something held it back, until it turns at its even speed.
///
/// The angle is added up frame by frame, so each change starts from the speed that the record has at that moment.
/// It is a class that a view keeps in `@State` and asks on every frame of a TimelineView, without redrawing anything.
final class TVRecordMotion {
    /// Seconds before a loud part that the record starts winding the spring, and the seconds of that which it moves.
    /// The rest it waits at the full stretch, so it stops a moment before the spring lets go.
    static let windUp = 1.6
    static let winding = 1.25
    /// How far it winds, in seconds of its even turn: about 100° at the even speed of the TV's record. It went only a
    /// tenth of a turn when it just slowed to a stop, and the whip back looked forced.
    static let stretch = 4.0
    /// The longest that it waits stopped for the loud part, when the music comes later than the plan says.
    static let strain = 1.0
    /// When the released spring is fastest, in seconds after it lets go, and how long the backward turn takes to come up
    /// to its even speed.
    static let release = 0.16
    static let settle = 0.45
    /// Seconds after the release that the backward turn is the even one.
    static let whipLength = 2.6
    /// The calming down: seconds to slow to a crawl, to rest, and to come back to the even speed.
    static let slowing = 2.2
    static let rest = 0.5
    static let waking = 3.0

    private enum Phase {
        /// An even speed, clockwise for 1 and the other way for -1.
        case cruise(Double)
        /// Winding the spring before a loud part, from the speed and the angle that it had.
        case windUp(from: Double, start: Double, at: Date)
        /// Stopped at the full stretch, waiting for the loud part, with the angle that it wound.
        case strain(wound: Double, at: Date)
        /// The spring lets go and turns it the other way, from the speed that it had, giving back the wound angle.
        case whip(from: Double, wound: Double, at: Date)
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
            case (.cruise(1), .some), (.windUp, .some), (.strain, .some), (.calm, .some): phase = release(at: date, even: even)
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
                    phase = .windUp(from: speed, start: angle, at: date)
                } else if inside != nil, lastPosition == nil {
                    phase = release(at: date, even: even)
                }
            } else if inside == nil {
                phase = .calm(from: speed, at: date)
            }
        case let .windUp(_, start, at):
            if inside != nil || date.timeIntervalSince(at) > Self.windUp + Self.strain {
                phase = release(at: date, even: even)
            } else if date.timeIntervalSince(at) >= Self.winding {
                phase = .strain(wound: angle - start, at: date)
            }
        case let .strain(_, at):
            if inside != nil || date.timeIntervalSince(at) > Self.windUp - Self.winding + Self.strain {
                phase = release(at: date, even: even)
            }
        case let .whip(_, _, at):
            if inside == nil, next == nil, date.timeIntervalSince(at) > 1 {
                phase = .calm(from: speed, at: date)
            } else if date.timeIntervalSince(at) > Self.whipLength {
                phase = .cruise(-1)
            }
        case .calm(_, let at):
            if next != nil {
                phase = .windUp(from: speed, start: angle, at: date)
            } else if date.timeIntervalSince(at) >= Self.slowing + Self.rest + Self.waking {
                phase = .cruise(1)
            }
        }

        speed = Self.speed(of: phase, at: date, even: even)
        angle += speed * dt
        return angle
    }

    /// The spring lets go, from the speed that the record has and with the angle that it wound: the whole stretch
    /// when it waited at the full stretch, less when the music came early, and a little when there was no wind-up.
    private func release(at date: Date, even: Double) -> Phase {
        let wound = switch phase {
        case let .windUp(_, start, _): angle - start
        case let .strain(wound, _): wound
        default: even
        }
        return .whip(from: speed, wound: max(even, wound), at: date)
    }

    private static func speed(of phase: Phase, at date: Date, even: Double) -> Double {
        switch phase {
        case .cruise(let direction):
            return even * direction
        case let .windUp(from, _, at):
            // The speed that it had eases away, and a push that rises and falls covers the stretch. Both end with no
            // speed and no change in speed, so the record comes to rest softly at the full stretch. Over the winding,
            // the angle is (from + push) / 2 × winding, which the push makes `stretch` seconds of the even turn.
            let s = min(1, date.timeIntervalSince(at) / winding)
            let push = max(0, 2 * stretch * even / winding - from)
            let ease = 1 - s * s * (3 - 2 * s)
            let rise = sin(.pi * s)
            return from * ease + push * rise * rise
        case .strain:
            return 0
        case let .whip(from, wound, at):
            // A released spring: no speed at first, the fastest at `release`, then fading, which gives back the wound
            // angle (t/r × e^(1 − t/r) adds up to r × e). Under it, the even backward turn comes up from nothing, and
            // any speed left from a wind-up that the music cut short fades out at once.
            let t = date.timeIntervalSince(at)
            let r = release
            let spring = wound / (r * M_E) * (t / r) * exp(1 - t / r)
            let backward = even * (1 - exp(-t / settle))
            return from * exp(-t / 0.08) - spring - backward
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
