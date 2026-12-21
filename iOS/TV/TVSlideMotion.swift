import QuartzCore
import SwiftUI

/// How the records slide between songs on the TV, frame by frame, as a weight on springs. The records have a place and
/// a speed, and every change of what pulls them starts from that place and that speed, so the motion never jumps:
///
/// - A sideways swipe on the touch surface pulls the records through a soft spring. The first part of the swipe moves
///   them much less than the finger, as if they had to be pried loose, and then they catch up with the finger.
/// - When the finger lifts, the records keep their speed, and the stiff spring that brings a record to the middle (or
///   back) takes hold over a tenth of a second, so a record that was slowing down with the finger isn't yanked forward.
/// - The record arrives in the middle quickly, damped enough that it overshoots by less than a hundredth of a record.
///
/// The offset counts records: 0 with the song that plays in the middle, up to 1 with the next song's record there, and
/// down to −1 with the previous song's.
@MainActor @Observable
final class TVSlideMotion {
    private(set) var offset: CGFloat = 0
    /// The song that `offset` counts from. When another song plays, the offset moves by one record the other way
    /// (`shift`), and the records stay where they are.
    @ObservationIgnored var entry: String?
    @ObservationIgnored private(set) var velocity: CGFloat = 0
    /// The speed in records a second, as of the last frame, for the motion blur of the records.
    private(set) var speed: CGFloat = 0
    /// The offset that the finger asks for, without the springs: what a swipe's release decides on.
    @ObservationIgnored private(set) var finger: CGFloat = 0
    @ObservationIgnored private var goal = Goal.rest
    @ObservationIgnored private var base: CGFloat = 0
    @ObservationIgnored private var clock: CFTimeInterval = 0
    @ObservationIgnored private var since: CFTimeInterval = 0
    @ObservationIgnored private var landed: (() -> Void)?
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last: CFTimeInterval?

    private enum Goal {
        case rest
        case finger(CGFloat)
        case settle(CGFloat, Spring)
    }

    /// A spring by its angular frequency (higher is stiffer) and damping ratio (1 is the least that never overshoots).
    struct Spring: Sendable {
        let frequency: CGFloat
        let damping: CGFloat
    }

    /// The records after the finger: soft enough to carry their speed through a flick that slows down at the edge of the
    /// touch surface. A remote shows no finger on the screen to keep up with.
    static let follow = Spring(frequency: 18, damping: 1)
    /// A record coming into the middle: fast, and damped so that it barely overshoots.
    static let landing = Spring(frequency: 20, damping: 0.82)
    /// A record that comes in from the edge at rest, after Next, Previous or the end of a song: a little softer, as
    /// nothing gave it a speed.
    static let step = Spring(frequency: 16, damping: 0.85)
    /// The records going back after a swipe that went too short.
    static let back = Spring(frequency: 20, damping: 0.9)
    /// The seconds over which a spring takes hold after the finger lifts, and the share of it at the start.
    static let takeHold: CFTimeInterval = 0.1
    static let firstHold: CGFloat = 0.25
    /// A swipe across half of the touch surface brings a record from the edge to the middle.
    static let swipeLength: CGFloat = 900
    /// How far the first part of a swipe goes, in records, before the records keep up with the finger, and how much they
    /// move at its start for each record of finger.
    static let pryLength: CGFloat = 0.3
    static let pryStart: CGFloat = 0.1
    /// How far the records give toward a side without a song, and past the middle at the end of a long swipe.
    static let emptyGive: CGFloat = 0.15
    static let pastGive: CGFloat = 0.06

    private static let logs = ProcessInfo.processInfo.arguments.contains("--slide-log")

    /// With `--slide-log`, the offset that Now Playing draws the records at, next to the motion's own, so a test sees a
    /// frame that draws the records anywhere else.
    func logDrawn(_ shown: CGFloat, entry: String) {
        guard Self.logs else { return }
        print(String(format: "DRAWN %.4f %.5f %@", CACurrentMediaTime(), shown, entry))
    }

    /// While a finger moves the records.
    var dragging: Bool {
        if case .finger = goal { true } else { false }
    }

    // MARK: Swipes

    /// A swipe starts from where the records are, even while they still move.
    func begin() {
        base = offset
        finger = offset
        landed = nil
        goal = .finger(offset)
        run()
    }

    /// The finger moved `x` points of the touch surface from where it touched down, to the left for the next song.
    func drag(_ x: CGFloat, next: Bool, previous: Bool) {
        let target = Self.pulled(base + Self.pried(-x / Self.swipeLength), next: next, previous: previous)
        finger = target
        goal = .finger(target)
        run()
    }

    /// The finger lifted: the records keep their speed and a spring brings `target` to the middle, calling `landed` the
    /// first time that the record reaches it.
    func release(to target: CGFloat, landed: (() -> Void)? = nil) {
        settle(to: target, spring: target == 0 ? Self.back : Self.landing, landed: landed)
    }

    /// The records come to rest at `target` from where they are, with the speed that they have.
    func settle(to target: CGFloat, spring: Spring? = nil, landed: (() -> Void)? = nil) {
        self.landed = landed
        goal = .settle(target, spring ?? Self.landing)
        since = clock
        run()
    }

    // MARK: Songs

    /// Another song plays, `way` songs on from `entry`: the offset counts from it now, by one record the other way, so
    /// the records stay where they are, and the new song's record comes to the middle from where it is, with the speed
    /// that it has. A finger that moves the records keeps moving them.
    func shift(by way: Int, to entry: String?) {
        self.entry = entry
        let way = CGFloat(way)
        offset -= way
        finger -= way
        base -= way
        switch goal {
        case let .finger(target):
            goal = .finger(target - way)
        case let .settle(target, spring) where target == way:
            // The record that a swipe sent to the middle goes on with the same spring.
            goal = .settle(0, spring)
            landed = nil
        default:
            settle(to: 0, spring: Self.step)
        }
    }

    /// Another song plays without a step from this one: its record is in the middle at once.
    func reset(to entry: String?) {
        self.entry = entry
        offset = 0
        velocity = 0
        speed = 0
        finger = 0
        landed = nil
        goal = .rest
        stop()
    }

    // MARK: Finger

    /// The first `pryLength` of a swipe with a slope from `pryStart` to 1, and the finger's offset beyond it, with no
    /// step in the slope anywhere.
    static func pried(_ raw: CGFloat) -> CGFloat {
        let r = abs(raw)
        guard r < pryLength else { return raw }
        let x = r / pryLength, a = pryStart
        return (raw < 0 ? -1 : 1) * pryLength * (a * x + 2 * (1 - a) * x * x + (a - 1) * x * x * x)
    }

    /// Toward a side without a song the records give a little and stop, and past the middle they give less.
    static func pulled(_ offset: CGFloat, next: Bool, previous: Bool) -> CGFloat {
        func give(_ r: CGFloat, _ most: CGFloat) -> CGFloat { most * (1 - exp(-abs(r) / (most * 2))) * (r < 0 ? -1 : 1) }
        if offset > 0, !next { return give(offset, emptyGive) }
        if offset < 0, !previous { return give(offset, emptyGive) }
        guard abs(offset) > 1 else { return offset }
        return (offset < 0 ? -1 : 1) * (1 + give(abs(offset) - 1, pastGive))
    }

    // MARK: Frames

    private func run() {
        guard link == nil else { return }
        let link = CADisplayLink(target: TVSlideTick(self), selector: #selector(TVSlideTick.tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        last = nil
    }

    private func stop() {
        link?.invalidate()
        link = nil
        last = nil
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = min(1.0 / 20, now - (last ?? now - link.duration))
        last = now
        advance(dt)
        if speed != velocity { speed = velocity }
        if Self.logs {
            print(String(format: "SLIDE %.4f %.5f %.4f %@", now, offset, velocity, goalName))
        }
        if case .rest = goal { stop() }
    }

    private var goalName: String {
        switch goal {
        case .rest: "rest"
        case .finger: "finger"
        case let .settle(target, _): "settle\(target)"
        }
    }

    /// Steps the springs by `dt` seconds in steps of a 480th of a second.
    private func advance(_ dt: CFTimeInterval) {
        let steps = max(1, Int((dt * 480).rounded(.up)))
        let h = CGFloat(dt) / CGFloat(steps)
        var place = offset
        for _ in 0 ..< steps {
            clock += Double(h)
            let target: CGFloat, spring: Spring
            var hold: CGFloat = 1
            switch goal {
            case .rest:
                offset = place
                return
            case let .finger(to):
                (target, spring) = (to, Self.follow)
            case let .settle(to, with):
                (target, spring) = (to, with)
                let x = min(1, CGFloat((clock - since) / Self.takeHold))
                hold = Self.firstHold + (1 - Self.firstHold) * x * x * (3 - 2 * x)
            }
            let w = spring.frequency
            let pull = hold * w * w * (target - place) - 2 * spring.damping * w * hold.squareRoot() * velocity
            velocity += pull * h
            let before = place - target
            place += velocity * h
            if case let .settle(to, _) = goal {
                if let landed, before * (place - to) <= 0 || abs(place - to) < 0.004 {
                    self.landed = nil
                    landed()
                }
                if abs(place - to) < 0.0008, abs(velocity) < 0.01 {
                    place = to
                    velocity = 0
                    goal = .rest
                }
            }
        }
        offset = place
    }
}

/// The display link's target, which holds the motion weakly so the link never keeps it alive.
private final class TVSlideTick: NSObject {
    weak var owner: TVSlideMotion?

    init(_ owner: TVSlideMotion) {
        self.owner = owner
    }

    @objc func tick(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            guard let owner else { return link.invalidate() }
            owner.tick(link)
        }
    }
}
