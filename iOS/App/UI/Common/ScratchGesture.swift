import UIKit

/// Counts the strokes of a finger that rubs back and forth on a diagonal, the way that a thumb moves when one hand holds
/// the phone. Four quick strokes in a row, each long enough and back along the line of the one before, make a scratch.
/// A swipe or a scroll has one stroke, and a finger that riffles the albums past one and back turns more slowly.
struct ScratchCounter {
    /// The shortest stroke that counts, in points.
    var stroke: CGFloat
    static let strokes = 4
    /// The longest time from one turn of the finger to the next.
    static let slowest: TimeInterval = 0.16
    /// The slopes that count as a diagonal, in degrees from level.
    static let diagonal: ClosedRange<CGFloat> = 15 ... 75
    var slopes: ClosedRange<CGFloat>
    /// How much further the finger goes for a point up or down than for a point sideways. On the iPhone's screen they are
    /// the same.
    var rise: CGFloat

    private struct Moment { var point: CGPoint, time: TimeInterval }
    private struct Stroke { var way: CGVector, end: TimeInterval }

    /// Where the stroke under way started, and the furthest point that it reached.
    private var start: Moment?
    private var far = Moment(point: .zero, time: 0)
    /// The strokes in a row that ended with a turn.
    private var row: [Stroke] = []
    /// The strokes in a row with the one under way, once that one is long enough.
    private(set) var count = 0

    init(stroke: CGFloat, slopes: ClosedRange<CGFloat> = Self.diagonal, rise: CGFloat = 1) {
        self.stroke = stroke
        self.slopes = slopes
        self.rise = rise
    }

    enum Step { case none, stroke, scratch }

    mutating func down(at point: CGPoint, time: TimeInterval) {
        far = moment(point, time)
        start = far
        row = []
        count = 0
    }

    mutating func moved(to point: CGPoint, time: TimeInterval) -> Step {
        guard let begun = start else { return .none }
        let now = moment(point, time)
        if Self.distance(begun, now) >= Self.distance(begun, far) {
            far = now
        } else if Self.distance(far, now) > stroke * 0.3 {
            // The finger turned back, and the next stroke began where it turned.
            turn(from: begun)
            start = far
            far = now
        }
        guard let begun = start else { return .none }
        let before = count
        count = row.count + (reaches(from: begun, after: row.last) == nil ? 0 : 1)
        guard count >= Self.strokes else { return count > before ? .stroke : .none }
        start = nil
        return .scratch
    }

    /// Adds the stroke that ended to the row. One that doesn't go on from the last starts a new row, or none if it was
    /// too short or at another slope.
    private mutating func turn(from begun: Moment) {
        if let next = reaches(from: begun, after: row.last) {
            row.append(next)
        } else {
            row = reaches(from: begun, after: nil).map { [$0] } ?? []
        }
    }

    /// The stroke from its start to its furthest point, if it counts after the one before it.
    private func reaches(from begun: Moment, after last: Stroke?) -> Stroke? {
        let way = CGVector(dx: far.point.x - begun.point.x, dy: far.point.y - begun.point.y)
        let length = hypot(way.dx, way.dy)
        guard length >= stroke, slopes.contains(atan2(abs(way.dy), abs(way.dx)) * 180 / .pi) else { return nil }
        if let last {
            let along = (way.dx * last.way.dx + way.dy * last.way.dy) / (length * hypot(last.way.dx, last.way.dy))
            guard far.time - last.end <= Self.slowest, along < -0.6 else { return nil }
        }
        return Stroke(way: way, end: far.time)
    }

    private func moment(_ point: CGPoint, _ time: TimeInterval) -> Moment { Moment(point: CGPoint(x: point.x, y: point.y * rise), time: time) }

    private static func distance(_ a: Moment, _ b: Moment) -> CGFloat { hypot(a.point.x - b.point.x, a.point.y - b.point.y) }
}

/// A scratch with one finger, anywhere that `accepts` says. It sits on the window and watches the touch beside every
/// other gesture, which all work as usual until the scratch is recognized. Then the swipes under way are cancelled, so
/// a record goes back to its place and no button under the finger is pressed as it lifts.
final class ScratchRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    /// Whether a touch that lands on this point of the window can become a scratch.
    var accepts: (CGPoint) -> Bool = { _ in false }
    /// Each stroke from the second one on, which feels like the start of a scratch.
    var onStroke: () -> Void = {}
    var onScratch: () -> Void = {}
    /// The touch is over, or it became a scratch.
    var onEnd: () -> Void = {}

    private var counter: ScratchCounter
    private var finger: UITouch?

    init(_ counter: ScratchCounter) {
        self.counter = counter
        super.init(target: nil, action: nil)
        delegate = self
        cancelsTouchesInView = true
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard finger == nil, touches.count == 1, let touch = touches.first, accepts(touch.location(in: nil)) else {
            state = .failed
            return
        }
        finger = touch
        counter.down(at: touch.location(in: nil), time: touch.timestamp)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger), state == .possible else { return }
        for touch in event.coalescedTouches(for: finger) ?? [finger] {
            switch counter.moved(to: touch.location(in: nil), time: touch.timestamp) {
            case .none: break
            case .stroke: if counter.count > 1 { onStroke() }
            case .scratch:
                state = .ended
                finger.cancelGestures(besides: self)
                onScratch()
                return
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { if state == .possible { state = .failed } }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { if state == .possible { state = .failed } }

    override func reset() {
        super.reset()
        finger = nil
        onEnd()
    }

    func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
}

extension UITouch {
    /// Ends every other gesture that this finger is part of, once `recognizer` took it.
    func cancelGestures(besides recognizer: UIGestureRecognizer) {
        for other in gestureRecognizers ?? [] where other !== recognizer && other.isEnabled && Self.cancels(other) {
            other.isEnabled = false
            other.isEnabled = true
        }
    }

    /// The buttons and the rows of SwiftUI are recognizers of its hosting view, and would act on the lift. On the TV only
    /// the swipes are cancelled, since the focus engine's recognizers are not the app's.
    private static func cancels(_ other: UIGestureRecognizer) -> Bool {
        #if os(tvOS)
            other is UIPanGestureRecognizer && !(other.view is UIWindow && other.delegate == nil)
        #else
            other.view != nil && !(other.view is UIWindow)
        #endif
    }
}
