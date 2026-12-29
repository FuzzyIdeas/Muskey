import UIKit

/// A finger that changes this device's volume, from the level and the height where the slide began.
@MainActor
struct VolumeSlide {
    /// Travel from silent to the full volume.
    static let travel: CGFloat = 190

    private let y: CGFloat
    private let level: Double

    init(from y: CGFloat) {
        SystemVolume.shared.read()
        self.y = y
        level = SystemVolume.shared.level
    }

    func moved(to y: CGFloat) {
        let volume = SystemVolume.shared
        let before = volume.level
        let next = max(0, min(1, level + (self.y - y) / Self.travel))
        guard next != before else { return }
        volume.set(next)
        if Int(before * 20) != Int(next * 20) || next == 0 { Haptics.tick() }
    }

    /// Puts the volume back to where the slide began.
    func undo() { SystemVolume.shared.set(level) }
}

/// A slide straight up or down on the backdrop beside the record, which changes the volume as a slide on Play does. It sits
/// on the window beside the scratch (ScratchZone.swift), and it starts only on a slope steeper than the strokes of a
/// scratch, so a touch is one or the other. The first moment of a scratch can still go straight up, and then the scratch
/// puts the volume back (`giveWay`).
final class VolumeSlideRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    /// Travel before the finger's way is known. Less than the flick on the key ring takes, which gets the touches from a
    /// few points around it too.
    static let slack: CGFloat = 16

    /// Whether a touch that lands on this point of the window can change the volume.
    var accepts: (CGPoint) -> Bool = { _ in false }

    private var finger: UITouch?
    private var start = CGPoint.zero
    private var slide: VolumeSlide?

    init() {
        super.init(target: nil, action: nil)
        delegate = self
        delaysTouchesEnded = false
    }

    /// True once a finger went straight up or down, false once it went another way, and nil before it went far enough to
    /// tell.
    static func upright(from start: CGPoint, to point: CGPoint) -> Bool? {
        let across = abs(point.x - start.x), along = abs(point.y - start.y)
        guard hypot(across, along) >= slack else { return nil }
        return atan2(along, across) * 180 / .pi > ScratchCounter.diagonal.upperBound
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // A second finger leaves a slide alone, and before one it means a pinch.
        guard slide == nil else { return touches.forEach { ignore($0, for: event) } }
        guard finger == nil, touches.count == 1, let touch = touches.first, accepts(touch.location(in: nil)) else {
            state = .failed
            return
        }
        finger = touch
        start = touch.location(in: nil)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        let point = finger.location(in: nil)
        if let slide {
            slide.moved(to: point.y)
            state = .changed
            return
        }
        switch Self.upright(from: start, to: point) {
        case nil: break
        case false?: state = .failed
        case true?:
            // Counts from here, so the volume doesn't jump as the slide begins.
            slide = VolumeSlide(from: point.y)
            SystemVolume.shared.sliding = true
            state = .began
            finger.cancelGestures(besides: self)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches, .ended) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches, .cancelled) }

    private func finish(_ touches: Set<UITouch>, _ end: UIGestureRecognizer.State) {
        guard let finger, touches.contains(finger) else { return }
        state = slide == nil ? .failed : end
    }

    override func reset() {
        super.reset()
        finger = nil
        guard slide != nil else { return }
        slide = nil
        SystemVolume.shared.sliding = false
    }

    /// The touch turned out to be a scratch.
    func giveWay() {
        slide?.undo()
        isEnabled = false
        isEnabled = true
    }

    func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
}
