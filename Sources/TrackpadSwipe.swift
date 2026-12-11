import AppKit

/// One two-finger swipe on a trackpad, followed through its scroll events: how far the fingers went and which way,
/// whether the swipe goes up and down or sideways, how fast the fingers moved when they lifted, and the momentum that
/// macOS sends after it. The way is always the fingers' own, with natural scrolling or without, so a view that uses it
/// never reads the system's scroll direction. A mouse wheel sends no phases, and is never a swipe.
///
/// The HUD feeds it every scroll event over its glass: the swipe sideways that skips a song and the swipe up and down
/// that turns the record over both read it. Anything else that two fingers move can use it the same way.
struct TrackpadSwipe {
    enum Axis: Equatable { case sideways, upDown }

    /// What one scroll event did to the swipe.
    enum Step: Equatable {
        /// Not part of a swipe: a mouse wheel, or a scroll event after the fingers lifted.
        case none
        /// The fingers touched down or moved, but not yet far enough to say which way the swipe goes.
        case undecided
        /// The swipe goes this way from now on. Sent once in each swipe.
        case decided(Axis)
        /// The fingers moved on a swipe that already knows its way.
        case moved
        /// The fingers lifted, or macOS cancelled the swipe.
        case ended
        /// The momentum that macOS sends after the fingers lift.
        case momentum
    }

    /// The phase of a scroll event, as far as a swipe cares.
    enum Phase { case began, changed, ended, momentum, none }

    /// How far the fingers move along one axis before the swipe takes the way of the longer one, in points.
    var decideAfter: CGFloat = 8

    /// The fingers' travel since the swipe began, in points, with right and down positive.
    private(set) var travel = CGSize.zero
    /// The length of the fingers' path along each axis, with every move counted as positive: a swipe that went down
    /// and back up has a travel of 0 and a path of twice the way.
    private(set) var path = CGSize.zero
    private(set) var axis: Axis?
    /// The fingers are on the trackpad, from the start of the swipe until they lift.
    private(set) var active = false
    /// How fast the fingers moved in the last moments before they lifted, in points per second, with right and down
    /// positive. Zero while they are still on the trackpad.
    private(set) var velocity = CGSize.zero
    private var recent: [(time: TimeInterval, move: CGSize)] = []

    /// How far the fingers moved in one scroll event, in points, with right and down positive. With natural scrolling
    /// the deltas go the way the fingers go, and without it the other way.
    static func fingers(deltaX: CGFloat, deltaY: CGFloat, natural: Bool) -> CGSize {
        let sign: CGFloat = natural ? 1 : -1
        return CGSize(width: deltaX * sign, height: deltaY * sign)
    }

    static func phase(of event: NSEvent) -> Phase {
        if !event.momentumPhase.isEmpty { return .momentum }
        let phase = event.phase
        if phase.contains(.began) { return .began }
        if phase.contains(.changed) { return .changed }
        if phase.contains(.ended) || phase.contains(.cancelled) { return .ended }
        return .none
    }

    mutating func feed(_ event: NSEvent) -> Step {
        guard event.hasPreciseScrollingDeltas else { return .none }
        let move = Self.fingers(deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY, natural: event.isDirectionInvertedFromDevice)
        return feed(Self.phase(of: event), move: move, time: event.timestamp)
    }

    /// The same as `feed(_:)`, with the event's parts given apart, for the self-test.
    mutating func feed(_ phase: Phase, move: CGSize, time: TimeInterval) -> Step {
        switch phase {
        case .momentum:
            return .momentum
        case .none:
            return .none
        case .began:
            self = TrackpadSwipe(decideAfter: decideAfter)
            active = true
        case .ended:
            guard active else { return .none }
            active = false
            velocity = speed(at: time)
            return .ended
        case .changed:
            guard active else { return .none }
        }
        travel.width += move.width
        travel.height += move.height
        path.width += abs(move.width)
        path.height += abs(move.height)
        recent.append((time, move))
        recent.removeAll { time - $0.time > 0.1 }
        if axis != nil { return .moved }
        guard max(abs(travel.width), abs(travel.height)) >= decideAfter else { return .undecided }
        let decided: Axis = abs(travel.height) > abs(travel.width) ? .upDown : .sideways
        axis = decided
        return .decided(decided)
    }

    /// The fingers' speed over the last tenth of a second before `time`. Fingers that rested before they lifted have
    /// none.
    private func speed(at time: TimeInterval) -> CGSize {
        let last = recent.filter { time - $0.time <= 0.1 }
        guard let first = last.first else { return .zero }
        let span = max(1.0 / 60, time - first.time)
        let sum = last.reduce(CGSize.zero) { CGSize(width: $0.width + $1.move.width, height: $0.height + $1.move.height) }
        return CGSize(width: sum.width / span, height: sum.height / span)
    }

    static func selfTest(report: (Bool, String) -> Void) {
        // Natural scrolling: fingers moving down give a positive delta. Without it, a negative one.
        let natural = fingers(deltaX: 3, deltaY: 5, natural: true)
        report(natural == CGSize(width: 3, height: 5), "swipe: natural scrolling, deltas 3 and 5 are fingers right and down")
        let classic = fingers(deltaX: 3, deltaY: 5, natural: false)
        report(classic == CGSize(width: -3, height: -5), "swipe: classic scrolling, deltas 3 and 5 are fingers left and up")

        var swipe = TrackpadSwipe()
        var steps: [Step] = []
        steps.append(swipe.feed(.began, move: CGSize(width: 1, height: 2), time: 0))
        steps.append(swipe.feed(.changed, move: CGSize(width: 0, height: 4), time: 0.016))
        steps.append(swipe.feed(.changed, move: CGSize(width: -1, height: 6), time: 0.032))
        steps.append(swipe.feed(.changed, move: CGSize(width: 0, height: 8), time: 0.048))
        steps.append(swipe.feed(.ended, move: .zero, time: 0.056))
        steps.append(swipe.feed(.momentum, move: .zero, time: 0.07))
        report(steps == [.undecided, .undecided, .decided(.upDown), .moved, .ended, .momentum],
               "swipe: down 20 points decides up and down after 12, then ends and sends momentum (\(steps))")
        report(swipe.travel == CGSize(width: 0, height: 20) && swipe.velocity.height > 300,
               String(format: "swipe: travel 0 by 20, speed %.0f points per second down", swipe.velocity.height))

        var sideways = TrackpadSwipe()
        _ = sideways.feed(.began, move: CGSize(width: -6, height: 1), time: 0)
        let decided = sideways.feed(.changed, move: CGSize(width: -6, height: 2), time: 0.016)
        report(decided == .decided(.sideways), "swipe: 12 points left and 3 down go sideways")

        // A scroll event after the swipe ended, without a new start, is not part of it.
        report(sideways.feed(.ended, move: .zero, time: 0.03) == .ended && sideways.feed(.changed, move: CGSize(width: 1, height: 0), time: 0.05) == .none,
               "swipe: a move after the end belongs to no swipe")
    }
}
