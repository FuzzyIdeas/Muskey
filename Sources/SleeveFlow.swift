import CoreGraphics
import Foundation
import QuartzCore

// The vinyl cabinet's motion and geometry, and the turn of its front cover over to the album's songs, shared by the
// iPhone's songs face and the Mac's album cabinet. The gestures, the display link and the drawing are each platform's
// own.

// MARK: Motion

/// How the sleeves of the flow move, in albums from the first one: the finger's travel turned into albums with a gain
/// that rises with its speed, the momentum after a flick, which always ends on a sleeve, the soft detent that keeps
/// the nearest sleeve in front while the finger rests, and the rubber band at both ends.
struct SleeveFlowMotion {
    enum Mode { case idle, drag, decay, spring }

    /// Points of slow travel for each album, for sleeves of `referenceSide` points. Bigger sleeves take more travel, so a
    /// slow drag moves them as fast against the finger as it moves small ones.
    static let basePointsPerAlbum: Double = 32
    static let referenceSide: Double = 143
    /// Finger speeds, in points a second, where the gain starts to rise and where it reaches its top.
    static let slowSpeed: Double = 280
    static let fastSpeed: Double = 2000
    /// Seconds that the finger's speed is smoothed over, so the gain doesn't jitter from one event to the next.
    static let speedSmoothing: Double = 0.045
    /// The share of the screen's length that one fast swipe needs to cross every album, whatever their number.
    static let reach: Double = 0.6
    /// The time constant of the momentum after a flick, in seconds.
    static let momentum: Double = 0.48
    /// How strongly the nearest sleeve holds the front while the finger rests, from 0 to 1.
    static let detent: Double = 0.5
    /// The share of the finger's travel that moves the flow past the soft stop, where the gain doesn't apply either.
    static let softResistance: Double = 0.42

    private(set) var count: Int
    /// The length of the screen along the flick, which sets the top gain.
    var screenLength: Double = 844
    /// Points of slow travel for each album, from the side of the sleeves.
    var pointsPerAlbum: Double = basePointsPerAlbum
    /// What a remote changes from a finger on glass: its thumb moves faster for the same intent, and a fast flick on it
    /// is meant to carry the flow further.
    struct Tuning {
        /// The most that a fast finger multiplies its travel by, below the top gain that crosses every album.
        var gainLimit = Double.infinity
        /// The fastest that a flick carries on after the finger lifts, in albums a second.
        var coastLimit = Double.infinity
        /// Finger speeds, in points of travel a second, where the gain starts to rise and where it reaches its top.
        var slowSpeed = SleeveFlowMotion.slowSpeed
        var fastSpeed = SleeveFlowMotion.fastSpeed
        /// The time constant of the momentum after a flick, in seconds.
        var momentum = SleeveFlowMotion.momentum
    }

    var tuning = Tuning()
    /// Sleeves at the start that stand behind a soft stop, like the iPhone's Recordings box and the albums of its top
    /// shelf before the first album. A drag that begins on the first sleeve after them, or on one of them, passes the
    /// stop against resistance. Any other drag or flick meets the stop as an end, with the rubber band, and comes back
    /// to that first sleeve.
    var softStart = 0
    /// Sleeves at the end that stand behind a soft stop, like the hidden albums of the iPhone's bottom shelf after the
    /// last album. The stop works as `softStart` does at the other end: only a drag that begins on the last album before
    /// them, or on one of them, passes it.
    var softEnd = 0

    private(set) var pos: Double = 0
    private(set) var vel: Double = 0
    private(set) var mode: Mode = .idle
    private(set) var target: Double = 0
    /// The finger's speed in points a second, smoothed, and the gain that it gives.
    private(set) var speed: Double = 0
    private(set) var gain: Double = 1
    private var tau = Self.momentum
    private var omega: Double = 13
    private var bounded = false
    /// The ends that a bounded flick stops at: the first and the last sleeve, or the sleeves at the soft stops.
    private var low: Double = 0
    private var high: Double = 0
    /// The touch began at the soft stop or before it, so the flow may go past it.
    private var fromStart = false
    /// The touch began at the soft stop of the end or after it.
    private var fromEnd = false
    /// Where the rubber band starts on the side of the first sleeve: the soft stop, unless the touch began there.
    private var edge: Double { fromStart ? 0 : Double(softStart) }
    /// The last album before the soft stop of the end, or the last sleeve while no sleeves stand behind it. A flow with
    /// no albums between its two shelves has no stop at the end.
    private var endStop: Double {
        softEnd > 0 && count - softEnd > softStart ? Double(count - 1 - softEnd) : last
    }
    /// Where the rubber band starts on the side of the last sleeve: the soft stop, unless the touch began there.
    private var endEdge: Double { fromEnd ? last : endStop }
    private var raw: Double = 0
    private var lastTime: Double = 0
    private var pending: Double = 0
    private var samples: [(time: Double, pos: Double)] = []

    init(count: Int) {
        self.count = count
    }

    var front: Int { count == 0 ? 0 : min(max(Int(pos.rounded()), 0), count - 1) }
    var moving: Bool { mode == .decay || mode == .spring }
    var topGain: Double { min(Self.topGain(count: count, screenLength: screenLength, pointsPerAlbum: pointsPerAlbum), max(tuning.gainLimit, 1)) }
    private var last: Double { Double(max(count - 1, 0)) }

    /// The slow travel for each album with sleeves of this side, never less than for the sleeves it was tuned on.
    static func pointsPerAlbum(side: Double) -> Double {
        max(basePointsPerAlbum, basePointsPerAlbum * side / referenceSide)
    }

    /// The gain at the top of the curve: enough for a fast swipe over `reach` of the screen to cross every album.
    static func topGain(count: Int, screenLength: Double, pointsPerAlbum: Double = basePointsPerAlbum) -> Double {
        max(1, Double(count) * pointsPerAlbum / (reach * max(screenLength, 1)))
    }

    /// One album per `pointsPerAlbum` below `slowSpeed`, `top` from `fastSpeed` on, and an eased curve between them
    /// that stays low for medium speeds, like pointer acceleration.
    static func gain(speed: Double, top: Double, slow: Double = slowSpeed, fast: Double = fastSpeed) -> Double {
        let s = min(max((speed - slow) / max(fast - slow, 1), 0), 1)
        let eased = s * s * (3 - 2 * s)
        return 1 + (max(top, 1) - 1) * pow(eased, 1.5)
    }

    // The detent bends the finger's position toward whole albums, and the rubber band past the ends gives less and
    // less. Each has its inverse, so a drag picks up from wherever the flow stands.
    static func shape(_ x: Double) -> Double {
        let whole = floor(x), f = x - whole
        return whole + f - detent * sin(2 * .pi * f) / (2 * .pi)
    }

    static func unshape(_ y: Double) -> Double {
        var x = y
        for _ in 0 ..< 5 {
            let f = x - floor(x)
            x -= (shape(x) - y) / (1 - detent * cos(2 * .pi * f))
        }
        return x
    }

    static func rub(_ x: Double) -> Double { x / (1 + x * 1.8) }
    static func unrub(_ y: Double) -> Double { y / max(0.05, 1 - y * 1.8) }

    private func fromRaw(_ r: Double) -> Double {
        let e = edge, h = endEdge
        if r < e { return e - Self.rub(e - r) }
        if r > h { return h + Self.rub(r - h) }
        return Self.shape(r)
    }

    private func toRaw(_ p: Double) -> Double {
        let e = edge, h = endEdge
        if p < e { return e - Self.unrub(e - p) }
        if p > h { return h + Self.unrub(p - h) }
        return Self.unshape(p)
    }

    /// A new number of albums. The flow stays where it is, or at the last album when it stood further.
    mutating func setCount(_ n: Int) {
        count = max(n, 0)
        guard count > 0 else {
            pos = 0; target = 0; vel = 0; mode = .idle
            return
        }
        if target > last { target = last }
        if mode == .idle || pos > last + 0.6 { pos = min(pos, last); target = pos.rounded(); vel = 0; mode = .idle }
    }

    /// The finger touches the flow, which stops under it. Returns whether it caught the flow while it still moved.
    mutating func touchDown(at time: Double) -> Bool {
        guard count > 0 else { return false }
        let caught = moving && abs(vel) > 0.8
        fromStart = pos < Double(softStart) + 0.5
        fromEnd = pos > endStop - 0.5
        raw = toRaw(pos)
        mode = .drag
        vel = 0
        speed = 0
        gain = 1
        pending = 0
        lastTime = time
        samples = [(time, pos)]
        return caught
    }

    /// The pan starts once the finger has moved `travel` points since it touched down. That distance isn't applied,
    /// so the flow doesn't jump, but it counts for the finger's speed, so a fast flick has its gain from the start.
    mutating func start(after travel: Double, at time: Double) {
        guard mode == .drag else { return }
        let dt = time - lastTime
        guard dt > 0.001 else { return }
        speed = abs(travel) / dt
        lastTime = time
    }

    /// The finger moved `travel` points along the flow at `time`, positive toward the last album.
    mutating func drag(_ travel: Double, at time: Double) {
        guard mode == .drag, count > 0 else { return }
        // Distance over time since the last event, smoothed. Events less than a millisecond apart count with the next.
        let dt = time - lastTime
        pending += abs(travel)
        if dt > 0.001 {
            speed += (pending / dt - speed) * (1 - exp(-dt / Self.speedSmoothing))
            pending = 0
            lastTime = time
        }
        gain = Self.gain(speed: speed, top: topGain, slow: tuning.slowSpeed, fast: tuning.fastSpeed)
        raw = advance(raw, by: travel)
        pos = fromRaw(raw)
        samples.append((time, pos))
        while samples.count > 2, time - samples[0].time > Self.flingWindow + 0.05 {
            samples.removeFirst()
        }
    }

    /// Moves a raw position by the finger's travel in points. On a drag that began at a soft stop, only a share of the
    /// travel counts over the one sleeve just behind the stop, at a gain of one, so the stop takes a slow drag to pass.
    /// The sleeves further behind it move with the gain again, so a row of them riffles as the albums do, and the end
    /// past the first or the last sleeve meets the resistance as well.
    private func advance(_ r: Double, by travel: Double) -> Double {
        let start = softStart > 0 && fromStart, end = fromEnd && endStop < last
        guard start || end else { return r + travel * gain / pointsPerAlbum }
        let stop = Double(softStart), band = stop - 1, endStop = endStop
        var marks: [Double] = []
        if start { marks += [0, band, stop] }
        if end { marks += [endStop, endStop + 1, last] }
        func resisted(_ x: Double) -> Bool {
            start && (x < 0 || (x >= band && x < stop)) || end && (x > last || (x > endStop && x <= endStop + 1))
        }
        var r = r, rest = travel
        // Each pass ends at a mark or uses up the travel.
        for _ in 0 ... marks.count where rest != 0 {
            let down = rest < 0
            let rate = (resisted(r + (down ? -1e-9 : 1e-9)) ? Self.softResistance : gain) / pointsPerAlbum
            let step = rest * rate
            let next = down ? marks.filter { $0 < r - 1e-12 }.max() : marks.filter { $0 > r + 1e-12 }.min()
            guard let next, down ? r + step < next : r + step > next else { return r + step }
            rest -= (next - r) / rate
            r = next
        }
        return r
    }

    /// The finger lifts at `time`. A flick carries on with the speed that the gain gave it, in albums: the speed over
    /// the last tenth of a second, or with `fastest` the fastest of the last fifth of a second.
    ///
    /// The Siri Remote's touch surface is small, and a thumb that flicks toward its edge slows down there and may rest a
    /// moment before it lifts. Its speed at the very end is slow, so the flow stopped dead after a fast swipe.
    mutating func release(at time: Double, fastest: Bool = false) {
        release(velocity: fastest ? flingSpeed(at: time) : recentSpeed(at: time))
    }

    /// The seconds before the finger stopped that `fastest` looks back over, and the longest that it rests before it
    /// lifts for a flick to still count.
    static let flingWindow = 0.2
    static let flingRest = 0.3

    private func recentSpeed(at time: Double) -> Double {
        guard samples.count >= 2, let end = samples.last, time - end.time < 0.07 else { return 0 }
        let first = samples.firstIndex { end.time - $0.time <= 0.1 } ?? 0
        let start = samples[min(first, samples.count - 2)]
        let dt = end.time - start.time
        return dt > 0.008 ? (end.pos - start.pos) / dt : 0
    }

    /// The fastest speed over any 30 milliseconds or more of the finger's last moves, in the way that it moved.
    private func flingSpeed(at time: Double) -> Double {
        guard samples.count >= 2, let end = samples.last, time - end.time < Self.flingRest else { return 0 }
        let recent = samples.filter { end.time - $0.time <= Self.flingWindow }
        let way = (end.pos - (recent.first?.pos ?? end.pos)).sign
        var best = 0.0
        for (i, a) in recent.enumerated() {
            guard let b = recent[(i + 1)...].first(where: { $0.time - a.time >= 0.03 }) else { break }
            let v = (b.pos - a.pos) / (b.time - a.time)
            if v.sign == way, abs(v) > abs(best) { best = v }
        }
        return best
    }

    mutating func release(velocity v: Double) {
        guard count > 0 else {
            mode = .idle
            return
        }
        let limit = min(70 * topGain, tuning.coastLimit)
        let v = min(max(v, -limit), limit)
        low = edge
        high = endEdge
        if pos < low || pos > high {
            target = pos < low ? low : high
            // Back from a soft stop with a short bounce, so the sleeves behind it don't swing into view.
            vel = low > 0 && pos < low || high < last && pos > high ? min(max(v * 0.4, -3), 3) : v * 0.4
            omega = 12
            mode = .spring
            return
        }
        if abs(v) < 1 {
            target = pos.rounded()
            vel = v
            omega = 13
            mode = .spring
            return
        }
        let end = pos + v * tuning.momentum
        if end < low - 0.45 || end > high + 0.45 {
            target = end
            tau = tuning.momentum
            bounded = true
            vel = v
            mode = .decay
            return
        }
        bounded = false
        target = min(max(end.rounded(), low), high)
        let t = (target - pos) / v
        vel = v
        if t < 0.08 {
            omega = 13
            mode = .spring
        } else {
            tau = min(t, 1)
            mode = .decay
        }
    }

    /// Moves on by `dt` seconds. Returns whether the flow still moves.
    @discardableResult
    mutating func step(_ dt: Double) -> Bool {
        switch mode {
        case .decay:
            let rem = (target - pos) * exp(-dt / tau)
            pos = target - rem
            vel = rem / tau
            if bounded, pos < low || pos > high {
                // A fast flick can pass an end by several sleeves in one frame, so it stops at the rubber band.
                pos = pos < low ? low - Self.rub(low - pos) : high + Self.rub(pos - high)
                target = pos < low ? low : high
                vel = min(max(vel, -6), 6)
                omega = 11
                mode = .spring
            } else if !bounded, abs(rem) < 0.1 {
                omega = 13
                mode = .spring
            }
        case .spring:
            var left = dt
            while left > 0 {
                let h = min(left, 1.0 / 240)
                vel += (-omega * omega * (pos - target) - 2 * omega * vel) * h
                pos += vel * h
                left -= h
            }
            if abs(pos - target) < 5e-4, abs(vel) < 0.02 {
                pos = target
                vel = 0
                mode = .idle
            }
        case .idle, .drag:
            break
        }
        return moving
    }

    /// Springs on toward a place between the albums, which the finger moves on every event of a riffle that picks the
    /// album under it (the iPhone's and iPad's Riffle motion). The spring catches up within a few frames, so a touch far
    /// from the front riffles there quickly rather than jumping.
    mutating func follow(_ place: Double, omega: Double = 30) {
        guard count > 0 else { return }
        target = min(max(place, 0), last)
        self.omega = omega
        mode = .spring
    }

    /// The finger lifts from such a riffle: the flow settles on the album nearest to where it was headed.
    mutating func settleOnTarget() {
        guard count > 0 else { return }
        target = min(max(target.rounded(), 0), last)
        omega = 13
        mode = .spring
    }

    /// Springs to an album, as a tap on a sleeve that isn't in front does.
    mutating func goTo(_ index: Int, omega: Double = 10) {
        guard count > 0 else { return }
        target = Double(min(max(index, 0), count - 1))
        self.omega = omega
        mode = .spring
    }

    /// Stands at an album at once, for VoiceOver and Reduce Motion.
    mutating func jump(to index: Int) {
        guard count > 0 else { return }
        pos = Double(min(max(index, 0), count - 1))
        target = pos
        vel = 0
        mode = .idle
    }

    /// Stands still between two albums, for screenshots of a riffle in the middle.
    mutating func stand(at position: Double) {
        guard count > 0 else { return }
        pos = min(max(position, 0), last)
        target = pos
        vel = 0
        mode = .idle
    }
}

// MARK: Geometry

/// Where each sleeve stands, as in the Spine riffle mockup: the front sleeve faces the eye, its first neighbours stand
/// almost edge-on 0.57 sleeves away and 0.32 sleeves deeper, and the rest stack `step` sleeves apart behind them. One
/// vanishing point at the centre of the flow lets the stacked sleeves show a strip of their covers.
struct SleeveFlowGeometry {
    /// The side of a sleeve.
    let side: CGFloat
    /// A column, or a row in landscape.
    let vertical: Bool
    /// Sleeves drawn on each side of the one in front, of which the last two fade out.
    var range = Self.range
    /// The space between two stacked sleeves, as a share of the side.
    var step = 0.05
    /// The space between the stacked sleeves before the one in front, where it differs from `step`: in a riffle whose
    /// stacks end at both ends of the screen, each one spreads over the room on its side.
    var stepBefore: Double?

    /// As many as the Spine riffle mockup draws. Sleeves that fill the screen draw at least `screenRange` and at most
    /// `maxScreenRange`, as many as their stacks need to reach the edges of the screen.
    static let range = 10.0
    static let screenRange = 7.0
    static let maxScreenRange = 14.0

    struct Placement {
        var transform: CATransform3D
        var zIndex: Double
        var opacity: Double
        var shade: Double
    }

    /// The sleeve `d` albums after the one in front, or before it for a negative `d`.
    func place(_ d: Double) -> Placement {
        let a = abs(d), f = min(max(d, -1), 1), s: Double = d < 0 ? -1 : 1
        let side = Double(side)
        let along = f * 0.57 * side + s * max(0, a - 1) * (d < 0 ? stepBefore ?? step : step) * side
        let depth = -0.32 * side * min(a, 1)
        let tilt = 84 * f * .pi / 180
        let fade = a <= range - 2 ? 1 : a >= range ? 0 : 1 - (a - range + 2) / 2
        return Placement(transform: transform(along: along, depth: depth, tilt: tilt), zIndex: 1000 - (a * 10).rounded(),
                         opacity: fade, shade: min(a, 1) * 0.5 + max(0, a - 1) * 0.012)
    }

    /// The projection of a sleeve laid out at the centre of the flow, in its own coordinates: tilted about its centre,
    /// moved along the flow and into depth, then seen through a perspective whose vanishing point is the flow's centre.
    func transform(along: Double, depth: Double, tilt: Double) -> CATransform3D {
        let half = Double(side) / 2
        var m = CATransform3DMakeTranslation(-half, -half, 0)
        m = CATransform3DConcat(m, vertical ? CATransform3DMakeRotation(tilt, 1, 0, 0) : CATransform3DMakeRotation(-tilt, 0, 1, 0))
        m = CATransform3DConcat(m, vertical ? CATransform3DMakeTranslation(0, along, depth) : CATransform3DMakeTranslation(along, 0, depth))
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / (2.8 * Double(side))
        m = CATransform3DConcat(m, perspective)
        return CATransform3DConcat(m, CATransform3DMakeTranslation(half, half, 0))
    }

    /// Where a point of a sleeve shows, both in the sleeve's own coordinates.
    static func project(_ p: CGPoint, _ m: CATransform3D) -> CGPoint {
        let x = Double(p.x), y = Double(p.y)
        let w = x * m.m14 + y * m.m24 + m.m44
        return CGPoint(x: (x * m.m11 + y * m.m21 + m.m41) / w, y: (x * m.m12 + y * m.m22 + m.m42) / w)
    }

    /// Whether a point in the sleeve's own coordinates falls on the sleeve once projected. `width` reaches past the
    /// sleeve for the record of the front one.
    static func contains(_ point: CGPoint, _ m: CATransform3D, width: CGFloat, height: CGFloat) -> Bool {
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: width, y: 0), CGPoint(x: width, y: height), CGPoint(x: 0, y: height)].map { project($0, m) }
        var sign = 0.0
        for i in 0 ..< 4 {
            let a = corners[i], b = corners[(i + 1) % 4]
            let cross = Double((b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x))
            if cross == 0 { continue }
            if sign == 0 { sign = cross } else if (sign > 0) != (cross > 0) { return false }
        }
        return true
    }
}

// MARK: Turn

/// The turn of the flow's front cover over to its back and again, in degrees: 0 shows the front, 180 or -180 the
/// back. A drag across half of the cover turns it a third of the way round, past edge-on, so a short swipe is enough.
/// On release it springs on to the next face when it was turned more than half way or flicked, and back otherwise.
struct CoverFlipMotion {
    /// Degrees of turn for a drag across the whole side of the cover.
    static let degreesPerSide: Double = 240
    /// Degrees a second from which a release completes the turn, wherever the cover stands.
    static let flick: Double = 300
    /// The spring that settles the cover, with a little bounce, like a card that lands.
    static let omega: Double = 15
    static let damping: Double = 0.78

    private(set) var angle: Double = 0
    private(set) var vel: Double = 0
    private(set) var target: Double = 0
    private(set) var dragging = false
    private(set) var moving = false
    /// The face that the cover showed when the finger caught it, in half turns.
    private var face: Double = 0
    private var start: Double = 0
    private var samples: [(time: Double, angle: Double)] = []

    private var radians: Double { angle * .pi / 180 }
    var showsBack: Bool { cos(radians) < 0 }
    /// The share of the way from the front to the back, for the crossfade of Reduce Motion.
    var progress: Double { (1 - cos(radians)) / 2 }
    /// Turned to the back and standing still.
    var restsOnBack: Bool { !dragging && !moving && abs(abs(angle) - 180) < 0.01 }
    /// Turned to the back, or landing there within a few degrees, where its list takes touches. The spring's last
    /// bounce would otherwise hold back a tap that comes as soon as the back looks still.
    var landedOnBack: Bool { !dragging && abs(abs(angle) - 180) < 6 && (abs(target) == 180 || !moving) }
    var restsOnFront: Bool { !dragging && !moving && angle == 0 }

    /// The finger catches the cover, also in the middle of a turn, which then stops under it.
    mutating func begin(at time: Double) {
        dragging = true
        moving = false
        vel = 0
        start = angle
        face = (angle / 180).rounded()
        samples = [(time, angle)]
    }

    /// The finger moved `share` of the cover's side since it caught the cover: positive to the right in a column, and
    /// up in a row. The cover turns at most half way round from the face it showed.
    mutating func drag(_ share: Double, at time: Double) {
        guard dragging else { return }
        angle = min(max(start + share * Self.degreesPerSide, (face - 1) * 180), (face + 1) * 180)
        samples.append((time, angle))
        while samples.count > 2, time - samples[0].time > 0.1 {
            samples.removeFirst()
        }
    }

    /// The finger lifts at `time`, with the speed of the last tenth of a second.
    mutating func release(at time: Double) {
        var v = 0.0
        if samples.count >= 2, let end = samples.last, time - end.time < 0.07 {
            let dt = end.time - samples[0].time
            if dt > 0.008 { v = (end.angle - samples[0].angle) / dt }
        }
        release(velocity: v)
    }

    mutating func release(velocity v: Double) {
        dragging = false
        let turned = angle - face * 180
        if abs(v) > Self.flick {
            // A flick turns the cover over in its direction. One against a turn that is well under way takes it back.
            target = v * turned >= 0 || abs(turned) < 30 ? (face + (v > 0 ? 1 : -1)) * 180 : face * 180
        } else {
            target = (angle / 180).rounded() * 180
        }
        vel = v
        moving = true
    }

    /// Turns the cover to its back or its front with the spring, as VoiceOver's actions and the Mac's T key do, turning
    /// the way that `direction` points.
    mutating func turn(toBack back: Bool, direction: Double = 1) {
        dragging = false
        target = back ? (showsBack ? (angle >= 0 ? 180 : -180) : (direction >= 0 ? 180 : -180)) : (angle / 360).rounded() * 360
        moving = target != angle
    }

    /// Stands at an angle at once, for Reduce Motion's end of a turn and for screenshots.
    mutating func set(_ degrees: Double) {
        angle = degrees
        target = degrees
        vel = 0
        dragging = false
        moving = false
    }

    /// Moves on by `dt` seconds. Returns whether the cover still turns.
    @discardableResult
    mutating func step(_ dt: Double) -> Bool {
        guard moving else { return false }
        var left = dt
        while left > 0 {
            let h = min(left, 1.0 / 240)
            vel += (-Self.omega * Self.omega * (angle - target) - 2 * Self.damping * Self.omega * vel) * h
            angle += vel * h
            left -= h
        }
        if abs(angle - target) < 0.05, abs(vel) < 1 {
            // A whole turn round is the front again, so the next turn starts from 0 or from one side of the back.
            angle = remainder(target, 360)
            if angle == -0 { angle = 0 }
            target = angle
            vel = 0
            moving = false
        }
        return moving
    }
}

extension SleeveFlowGeometry {
    /// The front sleeve turned by `degrees` about its vertical middle in a column, or its horizontal middle in a row,
    /// seen through the same perspective as the flow. Positive turns bring the left edge toward the eye in a column,
    /// and the bottom edge in a row. The result is flattened, so the flow's own perspective after it doesn't apply to
    /// its depth a second time.
    func turn(_ degrees: Double) -> CATransform3D {
        guard remainder(degrees, 360) != 0 else { return CATransform3DIdentity }
        let half = Double(side) / 2, radians = degrees * .pi / 180
        var m = CATransform3DMakeTranslation(-half, -half, 0)
        m = CATransform3DConcat(m, vertical ? CATransform3DMakeRotation(radians, 0, 1, 0) : CATransform3DMakeRotation(radians, 1, 0, 0))
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / (2.8 * Double(side))
        m = CATransform3DConcat(m, perspective)
        var flat = CATransform3DIdentity
        flat.m33 = 0
        m = CATransform3DConcat(m, flat)
        return CATransform3DConcat(m, CATransform3DMakeTranslation(half, half, 0))
    }
}

/// Where a touch, a press or a swipe on the flow starts: on the front cover, on the heading of its back or the list under it while it is
/// turned over, or elsewhere, on the stacks.
enum SleeveFlowZone {
    case front, backHeading, back, outside
}

/// The side of the front sleeve that its title and artist float over: across from the finger, so the thumb doesn't
/// cover them. A row shows them under the cover instead.
enum SleeveFlowTextSide: String, Equatable {
    case left, right, below

    /// Touches closer to the middle than this share of the screen's width keep the side as it is.
    static let deadZone = 0.08

    /// The side for a drag whose touches lie at `averageX` on average, on a screen `width` points wide: the left part
    /// of the sleeve for a finger mostly on the right half, and the right part for one mostly on the left half.
    static func across(averageX: Double, width: Double, current: Self) -> Self {
        let middle = width / 2, margin = width * deadZone
        if averageX > middle + margin { return .left }
        if averageX < middle - margin { return .right }
        return current
    }
}
