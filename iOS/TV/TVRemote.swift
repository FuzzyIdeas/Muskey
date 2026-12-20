import SwiftUI
import UIKit

/// The Siri Remote on Now Playing: a click on the left or the right of the touch surface (or of the clickpad's ring)
/// seeks 10 seconds back or forward, a click in its middle plays or pauses, and a swipe scrubs through the song, which
/// seeks once the finger lifts. The Play/Pause button is handled by `onPlayPauseCommand`.
///
/// The recognizers sit on the window: presses and touches of the remote reach the focused view and every view above
/// it, and the window is above all of them, whatever SwiftUI focuses.
struct TVRemoteGestures: UIViewRepresentable {
    var skip: (Double) -> Void
    var select: () -> Void
    var scrub: (TVRemoteGestureView.Scrub) -> Void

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
        view.skip = skip
        view.select = select
        view.scrub = scrub
    }
}

final class TVRemoteGestureView: UIView {
    enum Scrub {
        /// The finger moved this many points across the touch surface since it touched it. The whole surface is about
        /// as wide as the screen.
        case moved(CGFloat)
        case ended
        case cancelled
    }

    var skip: (Double) -> Void = { _ in }
    var select: () -> Void = {}
    var scrub: (Scrub) -> Void = { _ in }

    private weak var installed: UIWindow?
    private var recognizers: [UIGestureRecognizer] = []

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window !== installed else { return }
        for recognizer in recognizers {
            installed?.removeGestureRecognizer(recognizer)
        }
        recognizers = []
        installed = window
        guard let window else { return }
        recognizers = [
            press(.leftArrow, #selector(back)),
            press(.rightArrow, #selector(forward)),
            press(.select, #selector(selected)),
            swipe(),
        ]
        for recognizer in recognizers {
            window.addGestureRecognizer(recognizer)
        }
    }

    private func press(_ type: UIPress.PressType, _ action: Selector) -> UIGestureRecognizer {
        let tap = UITapGestureRecognizer(target: self, action: action)
        tap.allowedPressTypes = [NSNumber(value: type.rawValue)]
        tap.allowedTouchTypes = []
        return tap
    }

    private func swipe() -> UIGestureRecognizer {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        return pan
    }

    @objc private func back() { skip(-10) }
    @objc private func forward() { skip(10) }
    @objc private func selected() { select() }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .changed: scrub(.moved(pan.translation(in: pan.view).x))
        case .ended: scrub(.ended)
        case .cancelled, .failed: scrub(.cancelled)
        default: break
        }
    }
}
