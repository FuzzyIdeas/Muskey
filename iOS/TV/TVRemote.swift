import SwiftUI
import UIKit

/// The TV's screen that shows, as the root view sets it, for the UIKit views that take the Siri Remote's presses and
/// touches on a screen. A screen that goes away fades out for a moment, and its views stay on the window until it's
/// gone, so they check here whether their screen still shows.
@MainActor enum TVScreenShown {
    static var nowPlaying = false
    static var library = false
}

/// The Siri Remote on Now Playing, where SwiftUI's focus doesn't reach: what a click or a swipe does on the record, on
/// the waveform and on a value of the Key, Tempo or Instruments row. Everywhere else, the clicks and the swipes move the
/// focus and select the controls as usual.
///
/// - Record: a click in the middle plays or pauses, a click on the left or the right seeks 10 seconds back or forward,
///   and a swipe left or right plays the next or the previous song, as a swipe on the iPhone's record does.
/// - Waveform: the same clicks, and a swipe scrubs through the song, which seeks once the finger lifts.
/// - A value (the key and the tempo, and in their rows an instrument): a click up or down steps it, a held click keeps
///   stepping it, and in its row a swipe up or down slides it.
/// - Record: a swipe up turns it over to the songs of its album. There, a click up or down moves the highlight, a held
///   click keeps moving it, a click in the middle plays the song, and a swipe down or Back turns the record back.
///
/// The recognizers sit on the window: presses and touches of the remote reach the focused view and every view above
/// it, and the window is above all of them, whatever SwiftUI focuses. Each one asks `area` whether it acts, and a swipe
/// runs alongside the focus engine's, which moves the focus up and down from the record and the waveform.
struct TVRemoteGestures: UIViewRepresentable {
    var area: () -> TVRemoteGestureView.Area
    /// A click of that button on that area, and the repeats of a click up or down while it is held, with `repeated`
    /// true.
    var press: (UIPress.PressType, _ repeated: Bool, TVRemoteGestureView.Area) -> Void
    var pan: (TVRemoteGestureView.Pan, TVRemoteGestureView.Area) -> Void

    func makeUIView(context: Context) -> TVRemoteGestureView {
        let view = TVRemoteGestureView()
        view.isUserInteractionEnabled = false
        update(view)
        return view
    }

    func updateUIView(_ view: TVRemoteGestureView, context: Context) {
        update(view)
    }

    private func update(_ view: TVRemoteGestureView) {
        view.area = area
        view.press = press
        view.pan = pan
    }
}

final class TVRemoteGestureView: UIView, UIGestureRecognizerDelegate {
    enum Area: Equatable {
        case record, waveform
        /// The songs on the back of the record.
        case tracks
        /// A value that up and down change.
        case adjust
        case none
    }

    enum Pan {
        /// The finger moved this far across the touch surface since it touched it. The whole surface is about as wide as
        /// the screen.
        case moved(CGPoint)
        /// The finger lifted, with its speed in points a second.
        case ended(CGPoint, velocity: CGPoint)
        case cancelled
    }

    /// A swipe across the waveform, as `TVPlayer.scrub` takes it.
    enum Scrub {
        /// The finger moved this many points across the touch surface since it touched it.
        case moved(CGFloat)
        case ended
        case cancelled
    }

    var area: () -> Area = { .none }
    var press: (UIPress.PressType, Bool, Area) -> Void = { _, _, _ in }
    var pan: (Pan, Area) -> Void = { _, _ in }

    private weak var installed: UIWindow?
    private var recognizers: [UIGestureRecognizer] = []
    /// The area that a swipe started on, which it keeps while the focus moves.
    private var panArea = Area.none
    /// The finger's last moves, for its speed when it lifts.
    private var moves: [(time: TimeInterval, point: CGPoint)] = []
    /// A swipe started here and hasn't ended yet.
    private var swiping = false
    /// A swipe on the record ends once the thumb hasn't moved for this long, in seconds, as if it had lifted, so the
    /// records never stay between two songs, even when the lift is never reported. A move shorter than `restTravel`
    /// points still counts as rest.
    static let rest: TimeInterval = 0.2
    static let restTravel: CGFloat = 12
    private var restAt = CGPoint.zero
    private var restCheck: Task<Void, Never>?

    /// The view of the Now Playing that showed last. A Now Playing that fades out while another one comes in leaves the
    /// remote to the new one, or a click in the middle would pause and play again at once.
    private static weak var newest: TVRemoteGestureView?

    /// Now Playing shows, and this is its view. Back hides Now Playing at once, but it fades out for a moment with its
    /// recognizers still on the window, and a click or a swipe then would seek, pause or change the song behind the
    /// library.
    private var acting: Bool { TVScreenShown.nowPlaying && Self.newest === self && window != nil }

    /// The remote is on the record of the Now Playing that shows.
    static var onRecord: Bool { newest.map { $0.acting && $0.area() == .record } ?? false }

    /// The presses that each area takes from the focus engine.
    static func takes(_ type: UIPress.PressType, in area: Area) -> Bool {
        switch area {
        case .record, .waveform: [.leftArrow, .rightArrow, .select].contains(type)
        case .adjust: [.upArrow, .downArrow].contains(type)
        // Every click, so none moves the focus or plays another song while the songs show.
        case .tracks: [.upArrow, .downArrow, .leftArrow, .rightArrow, .select].contains(type)
        case .none: false
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window !== installed else { return }
        // A removed recognizer never reports the end of the swipe or the held click that it was following.
        endGestures()
        for recognizer in recognizers {
            installed?.removeGestureRecognizer(recognizer)
        }
        recognizers = []
        installed = window
        guard let window else { return }
        Self.newest = self
        let clicks = [UIPress.PressType.leftArrow, .rightArrow, .select].map(pressRecognizer)
        // A click up or down steps a value as soon as it is pressed, and again and again while it is held.
        let steps = [UIPress.PressType.upArrow, .downArrow].map(stepRecognizer)
        recognizers = clicks + steps + [swipe()]
        for recognizer in recognizers {
            window.addGestureRecognizer(recognizer)
        }
    }

    private func pressRecognizer(_ type: UIPress.PressType) -> UIGestureRecognizer {
        let tap = UITapGestureRecognizer(target: self, action: #selector(pressed(_:)))
        tap.allowedPressTypes = [NSNumber(value: type.rawValue)]
        tap.allowedTouchTypes = []
        // A click taken here never reaches the focus engine, so it doesn't also move the focus.
        tap.delaysTouchesBegan = true
        tap.delegate = self
        return tap
    }

    private func stepRecognizer(_ type: UIPress.PressType) -> UIGestureRecognizer {
        let press = UILongPressGestureRecognizer(target: self, action: #selector(stepped(_:)))
        press.allowedPressTypes = [NSNumber(value: type.rawValue)]
        press.allowedTouchTypes = []
        press.minimumPressDuration = 0
        press.delaysTouchesBegan = true
        press.delegate = self
        return press
    }

    private let repeater = TVPressRepeat()

    private func swipe() -> UIGestureRecognizer {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        pan.delegate = self
        return pan
    }

    private static func type(of recognizer: UIGestureRecognizer) -> UIPress.PressType? {
        guard !(recognizer is UIPanGestureRecognizer), let raw = recognizer.allowedPressTypes.first?.intValue else { return nil }
        return UIPress.PressType(rawValue: raw)
    }

    /// Stops the repeats of a held click, and ends a swipe that is under way as cancelled: the records go back to
    /// their places and a scrub through the song doesn't seek.
    private func endGestures() {
        repeater.stop()
        restCheck?.cancel()
        guard swiping else { return }
        swiping = false
        moves = []
        pan(.cancelled, panArea)
    }

    /// As the recognizers' delegate. No recognizer sits on this view itself.
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        let area = acting ? area() : .none
        if let type = Self.type(of: recognizer) { return Self.takes(type, in: area) }
        panArea = area
        return area != .none
    }

    /// A swipe on the record or the waveform still moves the focus up and down.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        recognizer is UIPanGestureRecognizer
    }

    @objc private func pressed(_ tap: UITapGestureRecognizer) {
        guard acting, let type = Self.type(of: tap) else { return }
        press(type, false, area())
    }

    @objc private func stepped(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            guard let type = Self.type(of: recognizer) else { return }
            let area = area()
            press(type, false, area)
            repeater.start(every: TVPressRepeat.slowest, fastest: TVPressRepeat.fastest) { [weak self] in
                guard let self, self.acting, self.area() == area else { return false }
                self.press(type, true, area)
                return true
            }
        case .ended, .cancelled, .failed:
            repeater.stop()
        default:
            break
        }
    }

    @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
        // A swipe that Back interrupted ends there, and the rest of it does nothing.
        guard acting else { return endGestures() }
        let now = CACurrentMediaTime()
        switch recognizer.state {
        case .began:
            swiping = true
            moves = [(now, recognizer.translation(in: recognizer.view))]
            watchRest(at: recognizer.translation(in: recognizer.view))
        case .changed:
            // The thumb rested, and the swipe already ended.
            guard swiping else { return }
            let moved = recognizer.translation(in: recognizer.view)
            moves.append((now, moved))
            moves.removeAll { now - $0.time > 0.3 }
            if hypot(moved.x - restAt.x, moved.y - restAt.y) > Self.restTravel { watchRest(at: moved) }
            pan(.moved(moved), panArea)
        case .ended:
            restCheck?.cancel()
            guard swiping else { return }
            let speed = Self.flingSpeed(moves, at: now, lifted: recognizer.velocity(in: recognizer.view))
            swiping = false
            moves = []
            pan(.ended(recognizer.translation(in: recognizer.view), velocity: speed), panArea)
        case .cancelled, .failed:
            restCheck?.cancel()
            guard swiping else { return }
            swiping = false
            moves = []
            pan(.cancelled, panArea)
        default: break
        }
    }

    private func watchRest(at point: CGPoint) {
        restAt = point
        restCheck?.cancel()
        guard panArea == .record else { return }
        restCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.rest))
            guard !Task.isCancelled, let self, self.swiping else { return }
            self.swiping = false
            let moved = self.moves.last?.point ?? point
            let speed = Self.flingSpeed(self.moves, at: CACurrentMediaTime(), lifted: .zero)
            self.moves = []
            self.pan(.ended(moved, velocity: speed), self.panArea)
        }
    }

    /// The speed of a swipe when the finger lifts: the fastest over any 30 milliseconds or more of its last fifth of a
    /// second of moves, when that is faster than the speed at the very end. A thumb that flicks toward the edge of the
    /// small touch surface slows down there and may rest a moment before it lifts, and its speed at the very end then
    /// read as a slow swipe.
    static func flingSpeed(_ moves: [(time: TimeInterval, point: CGPoint)], at time: TimeInterval, lifted: CGPoint) -> CGPoint {
        guard let end = moves.last, time - end.time < 0.3 else { return lifted }
        let recent = moves.filter { end.time - $0.time <= 0.2 }
        var best = lifted
        for (i, a) in recent.enumerated() {
            guard let b = recent[(i + 1)...].first(where: { $0.time - a.time >= 0.03 }) else { break }
            let dt = b.time - a.time
            let v = CGPoint(x: (b.point.x - a.point.x) / dt, y: (b.point.y - a.point.y) / dt)
            if hypot(v.x, v.y) > hypot(best.x, best.y) { best = v }
        }
        return best
    }
}

/// Repeats what a click does while it is held on the Siri Remote, as a held key repeats on a keyboard: after a short
/// wait, slowly at first and then faster.
@MainActor
final class TVPressRepeat {
    /// The wait before the first repeat, and the time between repeats at the start and at their fastest, in seconds.
    static let wait = 0.4
    static let slowest = 0.16
    static let fastest = 0.07

    private var task: Task<Void, Never>?

    /// Runs `action` again and again until `stop`, or until it returns false.
    func start(every interval: Double, fastest: Double, _ action: @escaping @MainActor () -> Bool) {
        stop()
        task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.wait))
            var interval = interval
            while !Task.isCancelled, action() {
                try? await Task.sleep(for: .seconds(interval))
                interval = max(fastest, interval * 0.88)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
