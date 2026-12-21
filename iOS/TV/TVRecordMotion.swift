import Foundation

/// How the TV's record label turns. It turns clockwise at an even speed while the song plays, and through each loud
/// part of the song (TVEnergyPlan) it turns the other way:
///
/// - Before the loud part starts, the record winds a spring: it keeps turning from its even speed, never faster, and
///   slows down as the spring takes up its turn, until it stops at the spring's full stretch and waits there for the
///   music.
/// - Just before the first beat of the loud part, the spring lets go, so that its kick shows on the beat: the record
///   snaps back the other way, several times faster than its even turn, and slows down over one or two seconds to its
///   even speed the other way, with no jump in speed anywhere.
/// - When the song calms down, the record slows over two seconds to a crawl, rests, and starts clockwise again slowly,
///   as if something held it back, until it turns at its even speed.
///
/// The angle is added up frame by frame, so each change starts from the speed that the record has at that moment.
/// It is a class that a view keeps in `@State` and asks on every frame of a TimelineView, without redrawing anything.
final class TVRecordMotion {
    /// Seconds before a loud part that the record starts winding the spring, and the seconds of that which it slows down.
    /// The rest it waits at the full stretch, so it stops a moment before the spring lets go.
    static let windUp = 1.9
    static let winding = 1.5
    /// The longest that it waits stopped for the loud part, when the music comes later than the plan says.
    static let strain = 1.0
    /// The released spring: seconds that it takes to snap up to speed, the extra speed that it gives at most, in even
    /// turns of the record, and seconds for that extra speed to fade most of the way. At those, the record turns back
    /// about four times faster than its even speed and slows to it over one or two seconds. A push that sped the record
    /// up before the release read as forced.
    static let snap = 0.1
    static let kick = 5.0
    static let fade = 0.55
    /// Seconds of the song that the record runs ahead of what is heard, for the loud parts only. The release needs
    /// about `snap` to show as a kick, and a frame takes a frame or two more to reach the screen, so a release started
    /// on the beat reads as late. A motion that comes a little before its sound still reads as on the beat, and one
    /// that comes after it doesn't, so the release starts this much before the loud part, and the wind-up with it.
    static let early = 0.15
    /// Seconds after the release that the backward turn is the even one, when the extra speed is under a hundredth of
    /// the even speed.
    static let whipLength = 3.5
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
        /// The spring lets go and turns it the other way, from the speed that it had, as strongly as the share of the
        /// full stretch that it wound.
        case whip(from: Double, wound: Double, at: Date)
        /// Slowing to a crawl, resting and starting clockwise again.
        case calm(from: Double, at: Date)
    }

    private var phase = Phase.cruise(1)
    private var angle = 0.0
    private var speed = 0.0
    private var last: Date?
    private var lastPosition: Double?

    /// The angle that the label had at the last frame, in degrees.
    var degrees: Double { angle }

    /// Starts again for another song, at rest, from the angle that its record showed at the edge of the screen.
    func restart(at degrees: Double) {
        angle = degrees
        speed = 0
        phase = .cruise(1)
        last = nil
        lastPosition = nil
    }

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

        let ahead = position + Self.early * rate
        let inside = lifts.first { ahead >= $0.start && ahead < $0.end }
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
        let next = lifts.first { $0.start > ahead - 0.05 && $0.start - ahead <= lead }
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

        let target = Self.speed(of: phase, at: date, even: even)
        // A record that starts from rest, for a new song, takes about a second to reach its even speed.
        if case .cruise = phase { speed += (target - speed) * min(1, dt / 0.3) } else { speed = target }
        angle += speed * dt
        return angle
    }

    /// The spring lets go, from the speed that the record has and as strongly as the share of the full stretch that it
    /// wound: all of it when it waited at the full stretch, less when the music came early, and a little when there was
    /// no wind-up.
    private func release(at date: Date, even: Double) -> Phase {
        let full = even * Self.winding / 2
        let wound = switch phase {
        case let .windUp(_, start, _): angle - start
        case let .strain(wound, _): wound
        default: 0.0
        }
        return .whip(from: speed, wound: min(1, max(0.4, full > 0 ? wound / full : 0)), at: date)
    }

    private static func speed(of phase: Phase, at date: Date, even: Double) -> Double {
        switch phase {
        case .cruise(let direction):
            return even * direction
        case let .windUp(from, _, at):
            // The speed that it had eases away as the spring takes it up, starting and ending with no change in speed,
            // so the record leaves its even turn and comes to rest at the full stretch softly.
            let s = min(1, date.timeIntervalSince(at) / winding)
            return from * (1 - s * s * (3 - 2 * s))
        case .strain:
            return 0
        case let .whip(from, share, at):
            // A released spring: the backward turn snaps up from standing still to its even speed plus the spring's
            // extra speed, which fades to nothing over one or two seconds. Any speed left from a wind-up that the music
            // cut short fades out at once.
            let t = date.timeIntervalSince(at)
            let snapped = 1 - exp(-t / snap)
            let extra = kick * share * exp(-t / fade)
            return from * exp(-t / 0.08) - even * (1 + extra) * snapped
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
