import UIKit

/// Counts the strokes of a finger that rubs from side to side, as a DJ scratches a record. Four strokes in a row, each
/// long enough and mostly sideways, make a scratch. A swipe has one stroke, and a finger that riffles the albums past
/// one and back has two or three slow ones, so neither counts.
struct ScratchCounter {
    /// The shortest stroke that counts, in points.
    var stroke: CGFloat
    static let strokes = 4
    /// The longest time from the start of the first of the four strokes to the moment that the fourth one is long enough.
    static let window: TimeInterval = 1.2

    /// Where the stroke under way started, and the furthest point that it reached.
    private var start: (point: CGPoint, time: TimeInterval)?
    private var far: CGPoint = .zero
    /// When the stroke reached its furthest point, which is when the next one starts.
    private var farTime: TimeInterval = 0
    /// The stroke under way is long enough and was counted.
    private var counted = false
    /// When each stroke in a row started.
    private(set) var starts: [TimeInterval] = []

    init(stroke: CGFloat) { self.stroke = stroke }

    enum Step { case none, stroke, scratch }

    mutating func down(at point: CGPoint, time: TimeInterval) {
        start = (point, time)
        far = point
        farTime = time
        counted = false
        starts = []
    }

    mutating func moved(to point: CGPoint, time: TimeInterval) -> Step {
        guard let begun = start else { return .none }
        let way: CGFloat = far.x >= begun.point.x ? 1 : -1
        if far.x == begun.point.x || (point.x - far.x) * way >= 0 {
            far = point
            farTime = time
        } else if abs(point.x - far.x) > stroke * 0.3 {
            // The finger turned back, and a stroke the other way began where it turned. One that was too short to count
            // breaks the row.
            if !counted { starts = [] }
            start = (far, farTime)
            far = point
            farTime = time
            counted = false
        }
        guard let begun = start, !counted else { return .none }
        let dx = abs(far.x - begun.point.x), dy = abs(far.y - begun.point.y)
        guard dx >= stroke, dx > dy * 1.5 else { return .none }
        counted = true
        starts.append(begun.time)
        starts.removeAll { time - $0 > Self.window }
        guard starts.count >= Self.strokes else { return .stroke }
        starts = []
        start = nil
        return .scratch
    }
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

    private var counter: ScratchCounter
    private var finger: UITouch?

    init(stroke: CGFloat) {
        counter = ScratchCounter(stroke: stroke)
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
            case .stroke: if counter.starts.count > 1 { onStroke() }
            case .scratch:
                let others = (finger.gestureRecognizers ?? []).filter { $0 !== self && $0.isEnabled }
                state = .ended
                for other in others where Self.cancels(other) {
                    other.isEnabled = false
                    other.isEnabled = true
                }
                onScratch()
                return
            }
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

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { if state == .possible { state = .failed } }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { if state == .possible { state = .failed } }

    override func reset() {
        super.reset()
        finger = nil
    }

    func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
}
