import GameController
import QuartzCore
import SwiftUI
import UIKit

/// The Siri Remote on the library's flow. The flow takes the focus, and this view takes its presses and touches:
///
/// - A swipe left or right on the touch surface riffles through the albums, with momentum after a flick, as a finger
///   does on the iPhone. A click on the left or the right of the clickpad steps one album, and a turn of the finger
///   around the clickpad's ring riffles one album for every twelfth of a turn.
/// - A swipe up, a click up or a click in the middle turns the front cover over to its tracks. On the tracks, the clicks
///   up and down move through them, a click in the middle plays the highlighted track and the album after it, and a
///   swipe down or the Back button turns the cover back.
/// - A swipe or a click down on the front cover moves the focus to the controls under the flow, and the Back button
///   leaves the app, as tvOS expects.
/// - Play/Pause plays the front album, or pauses and plays it again while it plays.
struct TVFlowRemote: UIViewRepresentable {
    struct Actions {
        /// One album forward or back.
        var step: (Int) -> Void
        var riffle: (TVFlowRemoteView.Riffle) -> Void
        /// Turns the front cover over to its tracks, or back to its front.
        var turn: (Bool) -> Void
        /// One track up or down on the turned cover.
        var moveTrack: (Int) -> Void
        /// Plays the highlighted track and the album after it.
        var playTrack: () -> Void
        var playPause: () -> Void
        /// The front cover shows its tracks, which keep the focus and the clicks.
        var showsTracks: () -> Bool
        var focused: (Bool) -> Void
    }

    let actions: Actions

    func makeUIView(context: Context) -> TVFlowRemoteView {
        let view = TVFlowRemoteView()
        view.actions = actions
        return view
    }

    func updateUIView(_ view: TVFlowRemoteView, context: Context) {
        view.actions = actions
    }
}

final class TVFlowRemoteView: UIView {
    enum Riffle {
        /// A finger touched the surface, which catches a moving flow.
        case down
        /// The finger moved this many points along the screen since the last event, at this time.
        case moved(CGFloat, TimeInterval)
        /// The finger lifted, at this time, and the flow coasts on.
        case lifted(TimeInterval)
        /// The touch didn't riffle: the flow settles on the nearest album.
        case settle
    }

    var actions: TVFlowRemote.Actions?
    private let pan = UIPanGestureRecognizer()
    private let ring = TVRing()
    /// The axis that the current swipe took: along the flow, or across it.
    private var axis: Axis?
    private var lastX: CGFloat = 0
    /// The presses that this view handled, whose ends don't go on to the focus engine either.
    private var handled: Set<UIPress.PressType> = []

    private enum Axis { case along, across }

    /// A swipe goes along or across once it has moved this far, in points of the screen.
    static let decided: CGFloat = 24
    /// A swipe up or down turns the cover once it has moved this far.
    static let turnTravel: CGFloat = 80

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        pan.addTarget(self, action: #selector(panned(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        pan.cancelsTouchesInView = false
        addGestureRecognizer(pan)
        ring.step = { [weak self] by in
            guard let self, self.isFocused, self.actions?.showsTracks() == false else { return }
            self.actions?.step(by)
        }
        ring.began = { [weak self] in
            // The finger turns around the ring rather than swiping: the riffle of this touch stops.
            guard let self, self.isFocused else { return }
            self.axis = nil
            self.actions?.riffle(.settle)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var canBecomeFocused: Bool { true }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        actions?.focused(isFocused)
        if isFocused { ring.start() } else { ring.stop() }
    }

    override func willMove(toWindow window: UIWindow?) {
        super.willMove(toWindow: window)
        if window == nil { ring.stop() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !Self.scripted, let script = TVMockLibrary.argument("--mock-remote") else { return }
        Self.scripted = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            for step in script.split(separator: ",") {
                guard let self else { return }
                await self.perform(String(step))
                try? await Task.sleep(for: .seconds(0.9))
            }
        }
    }

    // MARK: Scripted remote

    /// The script of `--mock-remote` runs once, also after Now Playing covered the library.
    private static var scripted = false

    /// One step of `--mock-remote=right,up,down,select,swipe-left`, for the simulator, which has no Siri Remote: the
    /// clicks go through the same handling as a press, and a swipe is a flick across about half of the touch surface.
    private func perform(_ step: String) async {
        let presses: [String: UIPress.PressType] = ["left": .leftArrow, "right": .rightArrow, "up": .upArrow, "down": .downArrow,
                                                    "select": .select, "menu": .menu, "playpause": .playPause]
        if let type = presses[step] {
            _ = handle(type)
            return
        }
        guard step == "swipe-left" || step == "swipe-right", let actions else { return }
        let sign: CGFloat = step == "swipe-left" ? -1 : 1
        actions.riffle(.down)
        for _ in 0 ..< 12 {
            try? await Task.sleep(for: .milliseconds(12))
            actions.riffle(.moved(sign * 50, CACurrentMediaTime()))
        }
        actions.riffle(.lifted(CACurrentMediaTime()))
    }

    /// While the cover shows its tracks, swipes and clicks belong to them, so the focus stays on the flow. During a
    /// swipe along the flow it stays too, so a riffle that drifts down doesn't land on the controls.
    override func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        if context.previouslyFocusedItem === self, actions?.showsTracks() == true || axis == .along || ring.turning { return false }
        return super.shouldUpdateFocus(in: context)
    }

    // MARK: Presses

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var others = Set<UIPress>()
        for press in presses {
            if handle(press.type) { handled.insert(press.type) } else { others.insert(press) }
        }
        if !others.isEmpty { super.pressesBegan(others, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let others = presses.filter { handled.remove($0.type) == nil }
        if !others.isEmpty { super.pressesEnded(others, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let others = presses.filter { handled.remove($0.type) == nil }
        if !others.isEmpty { super.pressesCancelled(others, with: event) }
    }

    /// Does what a press asks on the flow, and says whether it was taken. The press that isn't goes on to the focus
    /// engine and the system: a click down on the front cover moves the focus to the controls, and Back leaves the app.
    private func handle(_ type: UIPress.PressType) -> Bool {
        guard let actions else { return false }
        let tracks = actions.showsTracks()
        switch type {
        case .leftArrow:
            if !tracks { actions.step(-1) }
            return true
        case .rightArrow:
            if !tracks { actions.step(1) }
            return true
        case .upArrow:
            if tracks { actions.moveTrack(-1) } else { actions.turn(true) }
            return true
        case .downArrow:
            guard tracks else { return false }
            actions.moveTrack(1)
            return true
        case .select:
            if tracks { actions.playTrack() } else { actions.turn(true) }
            return true
        case .menu:
            guard tracks else { return false }
            actions.turn(false)
            return true
        case .playPause:
            if tracks { actions.playTrack() } else { actions.playPause() }
            return true
        default:
            return false
        }
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        axis = nil
        if actions?.showsTracks() == false { actions?.riffle(.down) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        if axis == nil { actions?.riffle(.settle) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        if axis == nil { actions?.riffle(.settle) }
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        guard let actions, !ring.turning else { return }
        let t = pan.translation(in: self)
        let time = CACurrentMediaTime()
        switch pan.state {
        case .began, .changed:
            if axis == nil {
                guard max(abs(t.x), abs(t.y)) > Self.decided else { return }
                axis = abs(t.x) > abs(t.y) ? .along : .across
                lastX = t.x
            }
            if axis == .along, !actions.showsTracks() {
                // A finger that moves left brings the next albums to the front, as on the iPhone.
                actions.riffle(.moved(t.x - lastX, time))
                lastX = t.x
            } else if axis == .across {
                let tracks = actions.showsTracks()
                if !tracks, t.y < -Self.turnTravel {
                    actions.turn(true)
                    axis = .none
                    pan.state = .ended
                } else if tracks, t.y > Self.turnTravel {
                    actions.turn(false)
                    axis = .none
                    pan.state = .ended
                }
            }
        case .ended:
            if axis == .along { actions.riffle(.lifted(time)) }
            axis = nil
        case .cancelled, .failed:
            if axis == .along { actions.riffle(.settle) }
            axis = nil
        default:
            break
        }
    }
}

/// The clickpad's ring of the Siri Remote, through the Game Controller framework: the remote reports where the finger
/// rests on its clickpad, and a finger that goes around near the rim turns the ring. Each twelfth of a turn is a step,
/// clockwise to the next album. A touch that starts in the middle, or swipes across, never turns it.
@MainActor
final class TVRing {
    var step: (Int) -> Void = { _ in }
    var began: () -> Void = {}
    /// The finger turns the ring now, which the swipe of the same touch gives way to.
    private(set) var turning = false

    private var observer: NSObjectProtocol?
    private var touching = false
    private var startRadius: CGFloat = 0
    private var lastAngle: CGFloat?
    private var turned: CGFloat = 0
    private var stepped: CGFloat = 0

    /// How far from the middle the finger starts for a turn, from 0 in the middle to 1 at the rim.
    static let rim: CGFloat = 0.6
    /// The turn that starts the ring, and the turn of each step, in radians.
    static let startAngle: CGFloat = .pi / 5
    static let stepAngle: CGFloat = .pi / 6

    func start() {
        guard observer == nil else { return }
        for controller in GCController.controllers() { watch(controller) }
        observer = NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            MainActor.assumeIsolated { self?.watch(controller) }
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        for controller in GCController.controllers() { controller.microGamepad?.dpad.valueChangedHandler = nil }
        lift()
    }

    private func watch(_ controller: GCController) {
        guard let pad = controller.microGamepad else { return }
        pad.reportsAbsoluteDpadValues = true
        pad.dpad.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated { self?.feed(CGFloat(x), CGFloat(y)) }
        }
    }

    private func lift() {
        touching = false
        lastAngle = nil
        turned = 0
        stepped = 0
        turning = false
    }

    private func feed(_ x: CGFloat, _ y: CGFloat) {
        // The remote reports the middle once the finger lifts.
        guard x != 0 || y != 0 else { return lift() }
        let radius = min(hypot(x, y), 1)
        let angle = atan2(y, x)
        guard touching else {
            touching = true
            startRadius = radius
            lastAngle = angle
            return
        }
        // Near the middle the angle jumps about, so only the rim counts.
        guard radius >= Self.rim * 0.85 else {
            lastAngle = nil
            return
        }
        guard let last = lastAngle else {
            lastAngle = angle
            return
        }
        var delta = angle - last
        if delta > .pi { delta -= 2 * .pi }
        if delta < -.pi { delta += 2 * .pi }
        lastAngle = angle
        turned += delta
        if !turning {
            guard startRadius >= Self.rim, abs(turned) >= Self.startAngle else { return }
            turning = true
            stepped = 0
            began()
        }
        stepped += delta
        // Clockwise lowers the angle and brings the next album.
        while stepped <= -Self.stepAngle {
            stepped += Self.stepAngle
            step(1)
        }
        while stepped >= Self.stepAngle {
            stepped -= Self.stepAngle
            step(-1)
        }
    }
}
