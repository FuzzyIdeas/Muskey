import GameController
import os
import QuartzCore
import SwiftUI
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVRemote")

/// The Siri Remote on the library's flow. The flow takes the focus, and this view takes its presses and touches:
///
/// - A swipe left or right on the touch surface riffles through the albums, with momentum after a flick. A swipe right
///   brings the next albums, as the focus moves with the finger everywhere else on tvOS. A click on the left or the
///   right of the clickpad steps one album, and a turn of the finger around the clickpad's ring riffles one album for
///   every twelfth of a turn. While the controls under the flow have the focus, the flow takes no swipes.
/// - A click in the middle plays the front album and opens Now Playing, once it is let go. Holding it instead opens the
///   album's menu of the top shelf and the hidden albums, and the album doesn't play.
/// - A swipe up or a click up turns the front cover over to its tracks. On the tracks, the clicks up and down move
///   through them, a click in the middle plays the highlighted track and the album after it, and a swipe down or the
///   Back button turns the cover back.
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
        /// Plays the front album from its start, or goes on with it when it is the paused one, and opens Now Playing.
        var playAlbum: () -> Void
        var playPause: () -> Void
        /// The front cover shows its tracks, which keep the focus and the clicks.
        var showsTracks: () -> Bool
        /// The click in the middle was held on the front cover.
        var hold: () -> Void = {}
        var focused: (Bool) -> Void
        /// The focus belongs elsewhere on the library: on a control under the flow, in the album's menu, or on the grid
        /// that takes the flow's place.
        var focusElsewhere: () -> Bool = { false }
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
    /// The touch began while the controls under the flow had the focus. A swipe up from them brings the focus up to
    /// the flow, and the rest of that swipe neither riffles nor turns the cover, until the finger lifts.
    private var ignoring = false
    private var lastX: CGFloat = 0
    /// The presses that this view handled, whose ends don't go on to the focus engine either.
    private var handled: Set<UIPress.PressType> = []
    /// A click in the middle on the front cover, which plays the album when it is let go, or opens the album's menu
    /// once it is held for `holdTime`.
    private var selectHold: Task<Void, Never>?

    /// Along the flow, across it, or along it until the thumb neared the edge of the touch surface, where the flow
    /// was let go to coast on.
    /// `spent` is a swipe that did what it does, or one that turned back, whose rest does nothing.
    private enum Axis { case along, across, coasting, spent }
    /// When the last movement along the flow came, and its speed in points of the surface a second, smoothed.
    private var lastMove: TimeInterval = 0
    private var moveSpeed: CGFloat = 0
    private var stallCheck: Task<Void, Never>?
    /// The thumb rested during a riffle, and the flow settled without waiting for it to lift.
    private var rested = false
    private var restX: CGFloat = 0
    private var restCheck: Task<Void, Never>?
    /// The way that a swipe up or down is about to turn the cover, and how far it went.
    private var turnDue: Bool?
    private var turnFar: CGFloat = 0
    private var turnWait: Task<Void, Never>?

    /// A swipe goes along or across once it has moved this far, in points of the screen.
    static let decided: CGFloat = 24
    /// A swipe up or down turns the cover once it has moved this far.
    static let turnTravel: CGFloat = 80
    /// Seconds until a swipe that went far enough turns the cover while the thumb still rests. The first stroke of a
    /// scratch turns back sooner, by more than `turnBack` points, and leaves the cover alone.
    static let turnRest: TimeInterval = 0.15
    static let turnBack: CGFloat = 30
    /// Seconds that a click in the middle is held for the album's menu.
    static let holdTime: TimeInterval = 0.5
    /// How far from the middle of the touch surface the thumb is near its edge, from 0 in the middle to 1 at the edge.
    /// A riffle that gets there lets the flow coast on, as if the thumb had lifted, so the edge never stops it dead.
    static let edge: CGFloat = 0.8
    /// Without the remote's position of the thumb, as in the simulator, a fast riffle whose thumb stops this long, in
    /// seconds, lets the flow coast on in the same way.
    static let stall: TimeInterval = 0.06
    /// Seconds without a move after which the covers settle, whether the thumb rests or its lift was never reported, so
    /// they never stay between two albums. A move shorter than `restTravel` points still counts as rest.
    static let rest: TimeInterval = 0.2
    static let restTravel: CGFloat = 12
    /// The speed of the thumb, in points of the surface a second, above which a stop counts as reaching the edge.
    static let stallSpeed: CGFloat = 600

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
        if isFocused {
            ring.start()
        } else {
            ring.stop()
            // A flow that still coasts stops on the nearest album once the controls take the focus.
            if context.previouslyFocusedItem === self {
                axis = nil
                restCheck?.cancel()
                actions?.riffle(.settle)
            }
        }
    }

    override func willMove(toWindow window: UIWindow?) {
        super.willMove(toWindow: window)
        if window == nil { ring.stop() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopWatchingFocus() } else { watchFocus() }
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

    // MARK: Focus

    /// Seconds after which the library has faded in, when it shows in place of another screen.
    static let screenFade: TimeInterval = 0.5
    private var focusWatch: NSObjectProtocol?
    private var focusCheck: Task<Void, Never>?

    /// The flow takes the focus once the library has faded in, and whenever a focus update leaves nothing focused. Back
    /// on Now Playing fades the library in while Now Playing fades out, and a focus that moves while the flow is still
    /// transparent finds nothing to land on: the remote then did nothing at all on the library, neither the clicks nor
    /// the swipes. A control under the flow and the album's menu keep the focus that they have.
    private func watchFocus() {
        if focusWatch == nil {
            focusWatch = NotificationCenter.default.addObserver(forName: UIFocusSystem.didUpdateNotification, object: nil,
                                                                queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
                    guard let self, let context, context.nextFocusedItem == nil else { return }
                    // After the library's own moves of the focus, such as the one to the control that picked the
                    // grid or the vinyl cabinet.
                    self.keepFocus(after: 0.15)
                }
            }
        }
        keepFocus(after: Self.screenFade)
    }

    private func stopWatchingFocus() {
        if let focusWatch { NotificationCenter.default.removeObserver(focusWatch) }
        focusWatch = nil
        focusCheck?.cancel()
        focusCheck = nil
    }

    /// Takes the focus after `delay` if nothing on the library has it, and tries again a few times while the library
    /// is still fading in.
    private func keepFocus(after delay: TimeInterval) {
        focusCheck?.cancel()
        focusCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            if let self, !Task.isCancelled {
                let state = self.isFocused ? "the flow" : self.focusLost ? "lost" : "elsewhere on the library"
                log.debug("library focus after \(delay, privacy: .public) seconds: \(state, privacy: .public)")
            }
            for _ in 0 ..< 10 {
                guard !Task.isCancelled, let self, self.focusLost else { return }
                self.takeFocus()
                try? await Task.sleep(for: .seconds(0.1))
            }
        }
    }

    /// The library shows, and neither the flow nor a control under it nor the album's menu has the focus: it is nowhere,
    /// or on a view of the screen that faded out.
    private var focusLost: Bool {
        window != nil && TVScreenShown.library && !isFocused && actions?.focusElsewhere() != true
    }

    private func takeFocus() {
        guard let system = UIFocusSystem.focusSystem(for: self) else { return }
        let before = system.focusedItem.map { String(describing: type(of: $0)) } ?? "nothing"
        system.requestFocusUpdate(to: self)
        system.updateFocusIfNeeded()
        if !isFocused, let window {
            // The focus system turns down a request from the flow while an item outside it has the focus. The window
            // holds every item, and the first one on the library is the flow at its top.
            system.requestFocusUpdate(to: window)
            system.updateFocusIfNeeded()
        }
        let after = isFocused ? "the flow" : system.focusedItem.map { String(describing: type(of: $0)) } ?? "nothing"
        log.notice("library focus was on \(before, privacy: .public), now on \(after, privacy: .public)")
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
            released(type)
            return
        }
        if step == "hold" {
            _ = handle(.select)
            try? await Task.sleep(for: .seconds(Self.holdTime + 0.1))
            released(.select)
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
        if context.previouslyFocusedItem === self, actions?.showsTracks() == true || axis == .along || ring.turning || TVRub.shared.rubbing { return false }
        return super.shouldUpdateFocus(in: context)
    }

    // MARK: Presses

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var others = Set<UIPress>()
        for press in presses {
            if handle(press.type) {
                handled.insert(press.type)
                repeatWhileHeld(press.type)
            } else {
                others.insert(press)
            }
        }
        if !others.isEmpty { super.pressesBegan(others, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { handled.contains($0.type) }) { repeater.stop() }
        for press in presses where handled.contains(press.type) { released(press.type) }
        let others = presses.filter { handled.remove($0.type) == nil }
        if !others.isEmpty { super.pressesEnded(others, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { handled.contains($0.type) }) { repeater.stop() }
        if presses.contains(where: { $0.type == .select }) {
            selectHold?.cancel()
            selectHold = nil
        }
        let others = presses.filter { handled.remove($0.type) == nil }
        if !others.isEmpty { super.pressesCancelled(others, with: event) }
    }

    /// A press that this view took was let go: a click in the middle on the front cover that wasn't held plays the
    /// album.
    private func released(_ type: UIPress.PressType) {
        guard type == .select, let hold = selectHold else { return }
        hold.cancel()
        selectHold = nil
        if actions?.showsTracks() == false { actions?.playAlbum() }
    }

    private let repeater = TVPressRepeat()

    /// A held click up or down keeps moving through the tracks, and a held click left or right through the covers.
    private func repeatWhileHeld(_ type: UIPress.PressType) {
        guard let actions else { return }
        let tracks = actions.showsTracks()
        let move: (() -> Void)? = switch type {
        case .upArrow where tracks: { actions.moveTrack(-1) }
        case .downArrow where tracks: { actions.moveTrack(1) }
        case .leftArrow where !tracks: { actions.step(-1) }
        case .rightArrow where !tracks: { actions.step(1) }
        default: nil
        }
        guard let move else { return }
        repeater.start(every: TVPressRepeat.slowest, fastest: TVPressRepeat.fastest) { [weak self] in
            guard let self, isFocused, self.actions?.showsTracks() == tracks else { return false }
            move()
            return true
        }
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
            if tracks {
                actions.playTrack()
                return true
            }
            // Plays the album once it's let go (`released`), or opens the album's menu once it's held.
            selectHold?.cancel()
            selectHold = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.holdTime))
                guard let self, !Task.isCancelled, self.selectHold != nil else { return }
                self.selectHold = nil
                if self.actions?.showsTracks() == false { self.actions?.hold() }
            }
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

    // The touches reach this view also while the controls under the flow have the focus, and the swipes there move
    // the focus between the controls, so the flow takes them only while it has the focus.

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        axis = nil
        ignoring = !isFocused
        rested = false
        if !ignoring, actions?.showsTracks() == false {
            actions?.riffle(.down)
            watchRest()
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        if axis != .along { actions?.riffle(.settle) }
        ignoring = false
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        if axis != .along { actions?.riffle(.settle) }
        ignoring = false
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        guard let actions, !ring.turning else { return }
        if pan.state == .began, !isFocused { ignoring = true }
        guard isFocused, !ignoring else {
            axis = nil
            if pan.state == .ended || pan.state == .cancelled || pan.state == .failed { ignoring = false }
            return
        }
        let t = pan.translation(in: self)
        let time = CACurrentMediaTime()
        switch pan.state {
        case .began, .changed:
            if axis == nil {
                guard max(abs(t.x), abs(t.y)) > Self.decided else { return }
                axis = abs(t.x) > abs(t.y) ? .along : .across
                lastX = t.x
                lastMove = time
                moveSpeed = 0
                if axis == .along {
                    rested = false
                    restX = t.x
                    watchRest()
                }
            }
            if axis == .coasting {
                let back = t.x - lastX
                if abs(back) >= Self.decided, back.sign != coastSign {
                    // The thumb comes back from the edge: it catches the flow and riffles it again.
                    actions.riffle(.down)
                    axis = .along
                    rested = false
                    restX = t.x
                    watchRest()
                    lastX = t.x
                    lastMove = time
                    moveSpeed = 0
                } else if back != 0, back.sign == coastSign {
                    // Further toward the edge, where a later return starts from.
                    lastX = t.x
                }
                return
            }
            if axis == .along, !actions.showsTracks() {
                if rested {
                    // A thumb that rests still trembles, which must not stop the covers on their way.
                    guard abs(t.x - lastX) >= Self.decided else { return }
                    rested = false
                    restX = t.x
                    watchRest()
                    lastX = t.x
                    lastMove = time
                    moveSpeed = 0
                    return
                }
                if abs(t.x - restX) > Self.restTravel {
                    restX = t.x
                    watchRest()
                }
                // A finger that moves right brings the next albums to the front.
                let delta = t.x - lastX
                let dt = time - lastMove
                if dt > 0.001 { moveSpeed += (abs(delta) / dt - moveSpeed) * 0.5 }
                lastMove = time
                actions.riffle(.moved(delta, time))
                lastX = t.x
                if let x = ring.position?.x, abs(x) >= Self.edge, delta != 0, (x > 0) == (delta > 0) {
                    coast(sign: delta.sign, at: time)
                } else if ring.position == nil {
                    watchStall(sign: delta.sign)
                }
            } else if axis == .across {
                swipedAcross(t.y)
            }
        case .ended:
            stallCheck?.cancel()
            restCheck?.cancel()
            if axis == .along, !rested { actions.riffle(.lifted(time)) } else { actions.riffle(.settle) }
            if axis == .across { turnCover() }
            dropTurn()
            axis = nil
        case .cancelled, .failed:
            stallCheck?.cancel()
            restCheck?.cancel()
            actions.riffle(.settle)
            dropTurn()
            axis = nil
        default:
            break
        }
    }

    /// A swipe up turns the front cover over to its tracks, and one down turns it back: as the thumb lifts, or once it
    /// rested for a moment.
    private func swipedAcross(_ y: CGFloat) {
        guard let actions, !TVRub.shared.rubbing else {
            dropTurn()
            axis = .spent
            return
        }
        if let due = turnDue {
            let far = due ? -y : y
            turnFar = max(turnFar, far)
            if turnFar - far > Self.turnBack {
                dropTurn()
                axis = .spent
            }
            return
        }
        let tracks = actions.showsTracks()
        guard tracks ? y > Self.turnTravel : y < -Self.turnTravel else { return }
        turnDue = !tracks
        turnFar = abs(y)
        turnWait = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.turnRest))
            guard !Task.isCancelled else { return }
            self?.turnCover()
        }
    }

    private func turnCover() {
        guard let due = turnDue else { return }
        dropTurn()
        axis = .spent
        if isFocused { actions?.turn(due) }
    }

    private func dropTurn() {
        turnWait?.cancel()
        turnWait = nil
        turnDue = nil
        turnFar = 0
    }

    /// The way that the flow coasts after the thumb neared the edge.
    private var coastSign: FloatingPointSign = .plus

    /// The thumb neared the edge of the touch surface: the flow coasts on with its speed, and the rest of the touch
    /// leaves it alone unless the thumb comes back the other way.
    private func coast(sign: FloatingPointSign, at time: TimeInterval) {
        stallCheck?.cancel()
        coastSign = sign
        axis = .coasting
        actions?.riffle(.lifted(time))
    }

    /// Settles the covers once the thumb hasn't moved for a moment.
    private func watchRest() {
        restCheck?.cancel()
        restCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.rest))
            guard !Task.isCancelled, let self, self.axis == nil || self.axis == .along else { return }
            // As a lift, so a flick that stops at the edge of the touch surface carries on.
            self.rested = self.axis == .along
            self.actions?.riffle(self.rested ? .lifted(CACurrentMediaTime()) : .settle)
        }
    }

    /// Without the thumb's position, a fast riffle that stops moving lets the flow coast on, as at the edge.
    private func watchStall(sign: FloatingPointSign) {
        stallCheck?.cancel()
        guard moveSpeed > Self.stallSpeed else { return }
        let moved = lastMove
        stallCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.stall))
            guard !Task.isCancelled, let self, self.axis == .along, self.lastMove == moved else { return }
            self.coast(sign: sign, at: moved)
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
    /// Where the thumb rests on the touch surface, from -1 to 1 on each side, while it touches. Nil without a remote
    /// that reports it.
    private(set) var position: CGPoint?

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

    /// The ring whose handlers the remotes have. The flow that shows starts its ring while the flow of a library that
    /// faded out may still stop its own, which must leave the new ring's handlers in place.
    private static weak var active: TVRing?

    func start() {
        Self.active = self
        for controller in GCController.controllers() { watch(controller) }
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            MainActor.assumeIsolated { self?.watch(controller) }
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if Self.active === self {
            Self.active = nil
            for controller in GCController.controllers() { controller.microGamepad?.dpad.valueChangedHandler = nil }
        }
        lift()
    }

    private func watch(_ controller: GCController) {
        guard Self.active === self, let pad = controller.microGamepad else { return }
        pad.reportsAbsoluteDpadValues = true
        pad.dpad.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated { self?.feed(CGFloat(x), CGFloat(y)) }
        }
    }

    private func lift() {
        position = nil
        touching = false
        lastAngle = nil
        turned = 0
        stepped = 0
        turning = false
    }

    private func feed(_ x: CGFloat, _ y: CGFloat) {
        // The remote reports the middle once the finger lifts.
        guard x != 0 || y != 0 else { return lift() }
        position = CGPoint(x: x, y: y)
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
