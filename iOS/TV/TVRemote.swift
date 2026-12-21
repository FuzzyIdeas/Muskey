import SwiftUI
import UIKit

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
        for recognizer in recognizers {
            installed?.removeGestureRecognizer(recognizer)
        }
        recognizers = []
        installed = window
        guard let window else { return }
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

    /// As the recognizers' delegate. No recognizer sits on this view itself.
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        let area = area()
        if let type = Self.type(of: recognizer) { return Self.takes(type, in: area) }
        panArea = area
        return area != .none
    }

    /// A swipe on the record or the waveform still moves the focus up and down.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        recognizer is UIPanGestureRecognizer
    }

    @objc private func pressed(_ tap: UITapGestureRecognizer) {
        guard let type = Self.type(of: tap) else { return }
        press(type, false, area())
    }

    @objc private func stepped(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            guard let type = Self.type(of: recognizer) else { return }
            let area = area()
            press(type, false, area)
            repeater.start(every: TVPressRepeat.slowest, fastest: TVPressRepeat.fastest) { [weak self] in
                guard let self, self.area() == area else { return false }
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
        switch recognizer.state {
        case .changed: pan(.moved(recognizer.translation(in: recognizer.view)), panArea)
        case .ended: pan(.ended(recognizer.translation(in: recognizer.view), velocity: recognizer.velocity(in: recognizer.view)), panArea)
        case .cancelled, .failed: pan(.cancelled, panArea)
        default: break
        }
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
