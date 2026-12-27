import CoreImage
import CoreText
import QuartzCore
import SwiftUI
import Synchronization
import UIKit

// The vinyl cabinet's parts that the iPhone's songs face and the Apple TV's library share: where the flow stands on the
// screen, its model, the sleeves that SwiftUI draws near the front with the record, the blur at its ends and the title
// of the front album. The iPhone's view, gestures and VoiceOver are in SongsSleeveFlow.swift, and the TV's in TVFlow.swift.

/// Where the flow stands on the screen. In portrait the front sleeve is as wide as the screen, in the middle of its
/// safe area. In a row it is almost as tall as the screen, with its title and artist under it. The stacks on both sides
/// reach the edges of the screen, where they go on under a blur.
struct SleeveFlowLayout: Equatable {
    let size: CGSize
    let vertical: Bool
    let side: CGFloat
    /// The centre of the front sleeve, in the flow's coordinates, which start at the top left corner of the screen.
    private(set) var centre: CGPoint
    /// The screen's safe area, which text keeps clear of.
    let insets: EdgeInsets
    /// The space between two stacked sleeves, as a share of the side, and the sleeves drawn on each side of the front. In
    /// a riffle the stack before the front sleeve has a space of its own, `stepBefore`.
    private(set) var step: Double
    private(set) var range: Double
    private(set) var stepBefore: Double?
    /// In a riffle placed for the flow's position (`placed`): the heights of the sleeves along the column, and the place
    /// of the front sleeve, in the motion's places.
    private(set) var spine: SleeveFlowSpine?
    private(set) var spineFront: Double = 0
    /// In the iPad's rail, whose front sleeve rests at the top of the riffle.
    let rail: Bool
    /// In the left column of the songs face in an upright iPad window, whose front sleeve rests in the middle of the
    /// column, and whose tilted sleeves stay inside it, clear of the album's details on the right.
    let column: Bool
    /// In the column: how far its frame reaches past the column on each side, where the blur of the stacks spreads out.
    /// The frame reaches the screen's left edge and the middle of the gap before the album's details.
    let bleed: CGFloat
    /// In the column: the room under it that the front sleeve stays clear of, for the row of buttons, which the stacks
    /// go on under.
    let foot: CGFloat
    /// The Vinyl cabinet motion setting is Riffle.
    let riffle: Bool
    /// The window's safe area, where the flow lays out under the status bar and the home indicator and has none of its
    /// own, as on an iPhone. A riffle keeps its places and its front sleeve clear of both.
    let screen: EdgeInsets
    /// How much larger than on an iPhone the title and artist under a row's front sleeve are set: larger on a TV, which
    /// is read from a sofa.
    let textScale: CGFloat

    /// A column in Riffle motion: the front sleeve stands at its own height on the spine, from the first album at the
    /// top of the flow to the last one at its foot, with the stacks before and after it filling the flow above and below
    /// it (SleeveFlowSpine), and a drag thumbs through the albums one at a time, faster with a faster finger. Otherwise
    /// the front sleeve keeps its place and the stacks scroll, with momentum after a flick.
    var riffles: Bool { vertical && riffle }

    /// The space between the front sleeve and the sides of the screen in portrait.
    static let margin: CGFloat = 12
    /// The depth of the bands at the top and bottom of the screen where the stacks go on under a blur, past the safe
    /// area, and past the mini player at the bottom (SleeveFlowFocus), and of the fade at the column's ends that stop
    /// above the row of buttons.
    static let edgeBand: CGFloat = 34
    /// How much wider than its side a tilted sleeve shows at its edge nearest to the eye, the widest moment of its turn
    /// included: about 8%, from the flow's perspective.
    static let tiltedWidth: CGFloat = {
        let side: CGFloat = 100
        let geometry = SleeveFlowGeometry(side: side, vertical: true)
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: side, y: 0), CGPoint(x: side, y: side), CGPoint(x: 0, y: side)]
        var widest = side
        for i in 1 ... 20 {
            let xs = corners.map { SleeveFlowGeometry.project($0, geometry.place(Double(i) / 20).transform).x }
            widest = max(widest, (xs.max() ?? side) - (xs.min() ?? 0))
        }
        return widest / side
    }()
    /// The most space between two stacked sleeves, as a share of the side, before the stacks draw more sleeves instead.
    static let widestStep = 0.07
    /// The height under a row's front sleeve for its title and artist.
    static let rowCaption: CGFloat = 66
    /// Room under a row's front sleeve: its title, and the glass button beside the record, which sits lower and would
    /// otherwise cover the corner of the last sleeves.
    static let rowBottom: CGFloat = 78

    /// The most space between two stacked sleeves in the iPad's rail, and the most sleeves that its stack draws. The
    /// small sleeves would otherwise stack short of the rail's foot, since the front sleeve rests at its top.
    static let railStep = 0.8
    static let railRange = 22.0
    /// The most sleeves that each stack of a riffle draws. They spread from the front sleeve to their end of the screen,
    /// so a stack reads as a stack rather than a band of hundreds of slivers, and each frame costs the same whatever the
    /// size of the library.
    static let riffleStack = 14.0
    /// Points of slow travel for each album in a riffle, about a fingertip. A faster drag gains speed (SleeveFlowMotion),
    /// so a fast swipe still reaches the end of a long library.
    static let rifflePointsPerAlbum = 22.0

    /// `side` keeps the sleeves at that size, for the frames of the rail's animated change of height: a new side on
    /// every frame would blur a new shadow for each one.
    init(size: CGSize, vertical: Bool, insets: EdgeInsets = EdgeInsets(), rail: Bool = false, column: Bool = false,
         bleed: CGFloat = 0, foot: CGFloat = 0, riffle: Bool = false, screen: EdgeInsets = EdgeInsets(),
         side fixedSide: CGFloat? = nil, textScale: CGFloat = 1) {
        let w = max(size.width, 120), h = max(size.height, 120)
        self.size = CGSize(width: w, height: h)
        self.vertical = vertical
        self.insets = insets
        self.rail = rail
        self.column = column
        self.bleed = column ? bleed : 0
        self.foot = column ? foot : 0
        self.riffle = riffle
        self.screen = screen
        self.textScale = textScale
        let side: CGFloat, centre: CGPoint
        if vertical {
            // A third of the height or more is left to the stack above and below. On an iPhone the width is the
            // limit; on an upright iPad the height is, and the sleeves come within a tenth of the sides. In the column
            // the tilted sleeves, wider than the front one, keep the margin from its sides.
            let width = column ? ((w - 2 * self.bleed - 2 * Self.margin) / Self.tiltedWidth).rounded(.down) : w - 2 * Self.margin
            side = fixedSide ?? max(40, min(width, h * 0.62).rounded())
            // In the iPad's rail the front sleeve rests at the top, as the first row of a list does, and the stack of
            // the albums after it fills the rail under it. In the column it rests in the middle, above the row of
            // buttons. A riffle stands it at its own place instead (`placed`).
            if rail {
                centre = CGPoint(x: w / 2, y: (insets.top + Self.margin + side / 2).rounded())
            } else if column {
                let span = Self.anchorSpan(height: h, side: side, insets: insets, column: true, foot: self.foot)
                centre = CGPoint(x: w / 2, y: ((span.lowerBound + span.upperBound) / 2).rounded())
            } else {
                centre = CGPoint(x: w / 2, y: ((insets.top + h - insets.bottom) / 2).rounded())
            }
        } else {
            let top = insets.top + 10, bottom = max(insets.bottom, 8) + Self.rowBottom * textScale
            // Even, so the rounded middle keeps the sleeve on whole points.
            side = max(40, (min(h - top - bottom, w * 0.45) / 2).rounded(.down) * 2)
            // Centred between the safe edges with its title under it, and left of the middle by half of the record beside it.
            let y = top + max(0, (h - top - bottom - side) / 2)
            centre = CGPoint(x: (w / 2 - side * SongsSleeveLayout.restingPeek / 2).rounded(), y: (y + side / 2).rounded())
        }
        self.side = side
        self.centre = centre
        // The farther edge of the screen from the front sleeve, along the flow. In the rail that is the foot, from the
        // front sleeve at rest at its top.
        let reach = vertical ? max(centre.y - side / 2, h - centre.y - side / 2) : max(centre.x - side / 2, w - centre.x - side / 2)
        (step, range) = vertical && (rail || column)
            ? Self.stack(side: side, vertical: vertical, reach: reach, widest: Self.railStep, most: Self.railRange)
            : Self.stack(side: side, vertical: vertical, reach: reach)
    }

    /// The spacing and the number of stacked sleeves that make a stack end at `reach` points past the front sleeve:
    /// the sleeve before the last, half faded, ends at the edge of the screen, and the last one goes past it. Stacks
    /// that would spread wider than `widestStep` draw more sleeves instead.
    static func stack(side: CGFloat, vertical: Bool, reach: CGFloat, widest: Double = 0.12,
                      most: Double = SleeveFlowGeometry.maxScreenRange) -> (step: Double, range: Double) {
        var range = SleeveFlowGeometry.screenRange
        while true {
            let d = range - 1
            let none = end(side: side, vertical: vertical, step: 0, d: d)
            let tenth = end(side: side, vertical: vertical, step: 0.1, d: d)
            let step = tenth > none ? 0.1 * Double(reach - none) / Double(tenth - none) : 0.05
            if step <= widestStep || range >= most { return (min(max(step, 0.03), widest), range) }
            range += 1
        }
    }

    /// How far past the front sleeve the sleeve `d` albums away ends once projected, along the flow.
    private static func end(side: CGFloat, vertical: Bool, step: Double, d: Double) -> CGFloat {
        let m = SleeveFlowGeometry(side: side, vertical: vertical, step: step).place(d).transform
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: side, y: 0), CGPoint(x: side, y: side), CGPoint(x: 0, y: side)]
        let far = corners.map { SleeveFlowGeometry.project($0, m) }.map { vertical ? $0.y : $0.x }.max() ?? side
        return far - side
    }

    var geometry: SleeveFlowGeometry {
        SleeveFlowGeometry(side: side, vertical: vertical, range: range, step: step, stepBefore: stepBefore)
    }
    /// The length of the screen along the flow, of which one fast swipe crosses `SleeveFlowMotion.reach`.
    var screenLength: Double { Double(vertical ? size.height : size.width) }
    var pointsPerAlbum: Double { riffles ? Self.rifflePointsPerAlbum : SleeveFlowMotion.pointsPerAlbum(side: Double(side)) }

    /// Where the front sleeve stands in a riffle: the heights that its centre stays between. In the rail, from its place
    /// at rest at the top of the riffle to the same distance from its foot. In the column, clear of the status bar and of
    /// the row of buttons, where the stacks go on under their strongest blur.
    var anchorSpan: ClosedRange<CGFloat> {
        guard rail || column else {
            // The iPhone's front sleeve, with its title inside it, stays between the status bar and the controls.
            let top = (max(insets.top, screen.top) + Self.margin + side / 2).rounded()
            let bottom = size.height - max(insets.bottom, screen.bottom) - crateFoot - Self.margin - side / 2
            return top ... max(top, bottom.rounded())
        }
        return Self.anchorSpan(height: size.height, side: side, insets: insets, column: column && !rail, foot: foot)
    }

    private static func anchorSpan(height: CGFloat, side: CGFloat, insets: EdgeInsets, column: Bool, foot: CGFloat) -> ClosedRange<CGFloat> {
        let top = column ? insets.top + edgeBand + margin : insets.top + margin
        let bottom = column ? insets.bottom + foot + edgeBand + margin : insets.bottom + margin
        let high = (top + side / 2).rounded()
        return high ... max(high, (height - bottom - side / 2).rounded())
    }

    /// The heights of a riffle with `count` sleeves: the first one's at the top of the flow, under the status bar, and
    /// the last one's above the row of buttons under the column, or above the iPhone's mini player.
    func spine(count: Int) -> SleeveFlowSpine {
        let top = max(insets.top, screen.top) + Self.margin
        let bottom = max(top + 1, size.height - max(insets.bottom, screen.bottom) - crateFoot - Self.margin)
        return SleeveFlowSpine(top: top, bottom: bottom, count: count)
    }

    @MainActor func spine(for flow: SleeveFlowModel) -> SleeveFlowSpine { spine(count: flow.crateCount) }

    /// The layout for the flow's position. In a riffle the front sleeve stands at its height on the spine, kept inside
    /// `anchorSpan`, and each stack spreads to its end of the screen. Elsewhere the front sleeve keeps its place.
    @MainActor func placed(_ flow: SleeveFlowModel) -> SleeveFlowLayout { placed(flow, pos: flow.pos) }

    /// The same for the flow at `pos`, which the sleeves drawn by Core Animation read on every frame without SwiftUI
    /// observing it.
    @MainActor func placed(_ flow: SleeveFlowModel, pos: Double) -> SleeveFlowLayout {
        guard riffles else { return self }
        return placed(spine(for: flow), at: pos + Double(flow.lead))
    }

    /// The layout of a riffle with its front sleeve at `place`, in the motion's places: each stack spreads its
    /// `riffleStack` sleeves, or fewer near an end of the library, over the room on its side.
    func placed(_ spine: SleeveFlowSpine, at place: Double) -> SleeveFlowLayout {
        var layout = self
        let span = anchorSpan
        // On half points, so a sleeve at rest stays sharp.
        let y = (min(max(spine.height(of: place), span.lowerBound), span.upperBound) * 2).rounded() / 2
        layout.centre.y = y
        layout.stepBefore = Self.crateStep(room: y, sleeves: min(max(place, 0), Self.riffleStack), side: side)
        layout.step = Self.crateStep(room: size.height - y, sleeves: min(max(spine.last - place, 0), Self.riffleStack), side: side)
        layout.range = Self.riffleStack + 1
        layout.spine = spine
        layout.spineFront = place
        return layout
    }

    /// The room under a riffle's spine: the column's row of buttons, or the iPhone's mini player and search bar.
    private var crateFoot: CGFloat { column ? foot : rail ? 0 : Self.miniPlayerRoom }

    /// The space that spreads `sleeves` stacked sleeves over `room` points from the front sleeve's centre. A sleeve `a`
    /// places away, from the second on, stands 0.57 + (a − 1) × step sides away and 0.32 sides deeper, which the
    /// perspective of 2.8 sides draws 2.8 / 3.12 as far. A few sleeves in a tall flow spread no wider than the rail's.
    private static func crateStep(room: CGFloat, sleeves: Double, side: CGFloat) -> Double {
        guard sleeves > 1 else { return railStep }
        let step = (Double(room / side) * 3.12 / 2.8 - 0.57) / (sleeves - 1)
        return min(max(step, 0.002), railStep)
    }

    /// Where the front sleeve moves along the flow: how much of the sleeves before it show, and of those after it.
    /// Each stack shows once the front sleeve has `railReveal` points between it and its end of the riffle, so a sliver
    /// of the shaded sleeve next to it never darkens that end while the front sleeve stands there.
    var revealedStacks: (before: Double, after: Double) {
        guard riffles || (vertical && rail) else { return (1, 1) }
        let sleeve = front
        let before = (sleeve.minY - insets.top - Self.margin) / Self.railReveal
        let after = (size.height - insets.bottom - Self.margin - sleeve.maxY) / Self.railReveal
        return (Double(min(max(before, 0), 1)), Double(min(max(after, 0), 1)))
    }

    /// In the column: how many albums before and after the front sleeve the stacks reach before they leave the
    /// flow's frame, plus one, so the sleeves past its ends aren't drawn. The column's stacks are as long as the whole
    /// column, for the front sleeve at either end, and half of them lie past an end while it stands in the middle.
    /// Elsewhere every sleeve of the range.
    func shownStacks(_ geometry: SleeveFlowGeometry) -> (before: Double, after: Double) {
        // A riffle's stacks end at the ends of the screen.
        if spine != nil { return (geometry.range, geometry.range) }
        guard column, vertical, !rail else { return (geometry.range, geometry.range) }
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: side, y: 0), CGPoint(x: side, y: side), CGPoint(x: 0, y: side)]
        let top = front.minY, height = size.height
        func reach(_ s: Double) -> Double {
            var d = 1.0
            while d < geometry.range {
                let ys = corners.map { SleeveFlowGeometry.project($0, geometry.place(s * d).transform).y + top }
                if s > 0 ? (ys.min() ?? 0) > height : (ys.max() ?? 0) < 0 { return d }
                d += 1
            }
            return geometry.range
        }
        return (reach(-1), reach(1))
    }

    static let railReveal: CGFloat = 24
    /// A record shows beside the front sleeve in a row. In portrait the sleeve fills the width, which leaves no room.
    var showsRecord: Bool { !vertical }
    /// How far a title moves for each album that the flow moves: further than the sleeves, so it floats in front of them.
    var parallax: CGFloat { side * 0.78 }
    /// The corners of the sleeves, rounder than the small sleeves of the grid since these fill the screen.
    var radius: CGFloat { (side * 0.025).rounded() }

    var front: CGRect { CGRect(x: centre.x - side / 2, y: centre.y - side / 2, width: side, height: side) }

    /// Where the title and artist of the front album stand. In a column, on the part of the sleeve for `textSide`,
    /// past its edge where the screen has room, or else inside it near that edge, and a little past its bottom. In a
    /// row, centred under it.
    func caption(_ textSide: SleeveFlowTextSide) -> CGRect {
        let sleeve = front
        guard vertical, textSide != .below else {
            let width = min(size.width - 32 - insets.leading - insets.trailing, max(side * 1.4, 280))
            return CGRect(x: (sleeve.midX - width / 2).rounded(), y: sleeve.maxY + 8 * textScale, width: width,
                          height: (Self.rowCaption - 8) * textScale)
        }
        let width = (side * 0.84).rounded()
        let height = (side * 0.5).rounded()
        let bottom = sleeve.maxY + (side * 0.035).rounded()
        // Text keeps 10 points from the screen's edge, and reaches past the sleeve only with 8 points of room for it.
        let room = sleeve.minX - 10
        let past = room >= 8 ? min(room, side * 0.06) : -18
        let x = textSide == .left ? sleeve.minX - past : sleeve.maxX + past - width
        return CGRect(x: x.rounded(), y: bottom - height, width: width, height: height)
    }
}

/// The heights along the column of a riffle, from the first sleeve's at `top` to the last one's at `bottom`. The front
/// sleeve stands at its own, so its height shows how far through the library the riffle is, as a hand does in a crate.
struct SleeveFlowSpine: Equatable {
    let top: CGFloat
    let bottom: CGFloat
    /// The sleeves of the spine, in the motion's places: the Recordings box and the top shelf come first, and the hidden
    /// albums of the bottom shelf stay out.
    let count: Int

    var last: Double { Double(max(count - 1, 0)) }

    func height(of place: Double) -> CGFloat {
        guard count > 1 else { return top }
        return top + (bottom - top) * CGFloat(min(max(place / last, 0), 1))
    }
}

// MARK: Model

/// The flow's position, moved by the finger and by a display link while it coasts or springs, with a selection tick
/// for each sleeve that passes the front, and the side of the front sleeve that its title floats on. Kept by the songs
/// face, so the flow stays where it was while search results show or the page turns.
///
/// Positions and indexes count albums from the first one, also when the Recordings box and the presets stand before it:
/// those count back from -1, and the motion, which counts sleeves from the first one, is shifted by `lead`. The albums of the top shelf come
/// first, and the flow starts on the album after them, at `start`.
@MainActor @Observable
final class SleeveFlowModel {
    /// Where the flow stands, which the sleeves and the titles read on every frame.
    private(set) var pos: Double = 0
    /// The same, for the sleeves that Core Animation draws, which read it on every frame without SwiftUI observing it.
    @ObservationIgnored private(set) var framePos: Double = 0
    /// The views of those sleeves, which move on every change of the position.
    @ObservationIgnored private let watchers = NSHashTable<SleeveFlowStackView>.weakObjects()
    /// The flow passes albums faster than a title can be read: the title hides, and `front` keeps the album where the
    /// flow sped up until it slows down again, so SwiftUI doesn't build a title and the page again for every album.
    private(set) var fast = false
    /// Albums a second, smoothed over a few frames.
    @ObservationIgnored private var speed: Double = 0
    @ObservationIgnored private var lastPos: Double = 0
    /// The album that the last haptic tick was for.
    @ObservationIgnored private var ticked = 0
    static let fastSpeed = 14.0
    static let slowSpeed = 7.0
    /// The album in front, which VoiceOver reads when it changes, or a place under 0 for the Recordings box or a preset.
    private(set) var front = 0
    /// Sleeves before the first album: the Recordings box while there are recordings, and the presets. Observed, so the
    /// flow draws them as soon as they are there.
    private(set) var lead = 0
    /// The albums of the top shelf, which stand behind the soft stop with the Recordings box.
    private(set) var shelf = 0
    /// The hidden albums of the bottom shelf, which stand behind the soft stop after the last album.
    private(set) var tail = 0
    /// The part of the front sleeve that its title sits on, across from where the last drag was.
    private(set) var textSide: SleeveFlowTextSide = .left
    /// The flow stands as a column, and not as a row. The songs face's probe reports it for UI tests.
    var vertical = true
    /// The album whose front cover is turned over to its songs, or on its way there or back.
    private(set) var flippedID: String?
    /// The turn of that cover in degrees, which the sleeves read on every frame of it: 0 for its front, 180 or -180 for
    /// its back.
    private(set) var turn: Double = 0
    /// The back of the turned cover has landed facing the eye, where its list scrolls and its songs play.
    private(set) var backReady = false
    /// The height of the heading on the back, where a swipe across the cover turns it back to its front.
    @ObservationIgnored var backHeading: CGFloat = 0
    /// Where the songs on the back end, from the top of their list. Under a short list, a swipe across the empty part
    /// of the cover turns it back too, as there is no song there to show its buttons.
    @ObservationIgnored var backSongsEnd: CGFloat = .infinity
    @ObservationIgnored private(set) var flip = CoverFlipMotion()
    @ObservationIgnored private(set) var motion = SleeveFlowMotion(count: 0)
    /// The draw of the albums that the flow last stood for, so a new draw starts at its first album.
    @ObservationIgnored var draw = -1
    /// The last touch caught the flow while it moved, so letting go only lets it settle.
    @ObservationIgnored private(set) var caught = false
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var lastFrame: CFTimeInterval = 0
    @ObservationIgnored private var lastTick: CFTimeInterval = 0

    /// Ticks at most this often, so a fast riffle doesn't buzz.
    static let tickInterval: CFTimeInterval = 0.04

    /// The number of albums.
    var count: Int { motion.count - lead }
    /// The sleeves of a riffle's spine: every one but the hidden albums of the bottom shelf.
    var crateCount: Int { max(motion.count - tail, 0) }
    /// The first album after the top shelf, where the flow starts.
    var start: Int { shelf }

    func setCount(_ n: Int) {
        guard n + lead != motion.count else { return }
        motion.setCount(n + lead)
        sync(tick: false)
    }

    /// The Recordings box or a preset comes before the first album, or goes, or the top shelf holds another number of albums. The
    /// flow stays on the sleeve that it stood on, or on the first album when that was the box, so a launch that lists
    /// the recordings late still starts on the first album. The bottom shelf comes after every album, so its length
    /// moves no album.
    func setLead(_ new: Int, shelf albums: Int = 0, hidden: Int = 0, count n: Int) {
        if hidden != tail {
            tail = hidden
            motion.softEnd = hidden
        }
        guard new != lead || albums != shelf else { return setCount(n) }
        // The albums after the shelf move by the change in its length, as when the library is read late at launch or a
        // session is saved, so the flow stays on the album that it stood on.
        let at = front >= start ? front + albums - shelf : front
        lead = new
        shelf = albums
        motion.softStart = new + albums
        motion.setCount(n + new)
        jump(to: max(at, -new))
    }

    /// A touch lands. The Apple TV passes limits on the gain and on the flick, which the iPhone's finger doesn't need.
    func touchDown(at time: TimeInterval, screenLength: Double, pointsPerAlbum: Double, tuning: SleeveFlowMotion.Tuning = .init()) {
        motion.screenLength = screenLength
        motion.pointsPerAlbum = pointsPerAlbum
        motion.tuning = tuning
        caught = motion.touchDown(at: time)
        sync()
        run()
    }

    func start(after travel: Double, at time: TimeInterval) {
        motion.start(after: travel, at: time)
    }

    func drag(_ travel: Double, at time: TimeInterval) {
        motion.drag(travel, at: time)
        sync()
    }

    /// The finger lifts. A flick carries on with `coast`, and a riffle settles on the sleeve nearest to where it lifted,
    /// as a record stays in front when the hand stops in a crate. With `fastest`, a flick carries on with the fastest
    /// speed of its last moments (SleeveFlowMotion.release(at:fastest:)), for the Siri Remote's small touch surface.
    func release(at time: TimeInterval, coast: Bool = true, fastest: Bool = false) {
        if coast { motion.release(at: time, fastest: fastest) } else { motion.release(velocity: 0) }
        sync()
        run()
    }

    /// A drag whose touches lie at `averageX` on average, on a screen `width` points wide, moves the title across from
    /// the finger, with a spring that slides it over, or a fade with Reduce Motion.
    func noteDrag(averageX: Double, width: Double, reduceMotion: Bool) {
        let side = SleeveFlowTextSide.across(averageX: averageX, width: width, current: textSide)
        guard side != textSide else { return }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.3) : .spring(duration: 0.55, bounce: 0.12)) { textSide = side }
    }

    /// After a touch that didn't riffle: the flow settles on the nearest sleeve.
    func settle() {
        guard motion.mode == .drag else { return }
        motion.release(velocity: 0)
        run()
    }

    func goTo(_ index: Int, omega: Double = 10) {
        motion.goTo(index + lead, omega: omega)
        run()
    }

    func jump(to index: Int) {
        stop()
        motion.jump(to: index + lead)
        sync(tick: false)
    }

    func stand(at position: Double) {
        stop()
        motion.stand(at: position + Double(lead))
        sync(tick: false)
    }

    /// Riffles back to the first album of a new draw, from a few sleeves in when the flow stands near the start. The
    /// top shelf and the Recordings box before it stay one swipe back.
    func riffleToStart(reduceMotion: Bool) {
        guard motion.count > 1, !reduceMotion else { return jump(to: start) }
        if pos < Double(start) + 4 { motion.jump(to: min(motion.count - 1 - tail, 10 + lead + start)) }
        sync(tick: false)
        goTo(start, omega: 7)
    }

    // MARK: Turning the front cover

    /// The cover shows its back, or more of its back than of its front mid-turn.
    var showsBack: Bool { flippedID != nil && cos(turn * .pi / 180) < 0 }

    /// The finger catches the front cover of `id` to turn it, or the turned cover to turn it back.
    func beginFlip(id: String, at time: TimeInterval) {
        if flippedID != id {
            flip.set(0)
            flippedID = id
        }
        flip.begin(at: time)
        syncFlip()
        run()
    }

    /// The finger moved `share` of the cover's side across it since it caught the cover.
    func dragFlip(_ share: Double, at time: TimeInterval) {
        flip.drag(share, at: time)
        syncFlip()
    }

    func releaseFlip(at time: TimeInterval) {
        flip.release(at: time)
        settleFlip()
    }

    func releaseFlip() {
        guard flip.dragging else { return }
        flip.release(velocity: 0)
        settleFlip()
    }

    /// Turns the front cover of `id` over to its songs, or back to its front, as VoiceOver's actions do.
    func showBack(_ back: Bool, id: String?) {
        if back {
            guard let id else { return }
            if flippedID != id {
                flip.set(0)
                flippedID = id
            }
        } else if flippedID == nil {
            return
        }
        flip.turn(toBack: back)
        settleFlip()
    }

    /// The front cover turns back at once, as when another album comes to the front, or with the spring.
    func unflip(animated: Bool = false) {
        guard flippedID != nil else { return }
        if animated { return showBack(false, id: nil) }
        flip.set(0)
        syncFlip()
    }

    /// Holds the front cover of `id` part of the way over, for screenshots: 1 shows its back.
    func holdFlip(id: String, at share: Double) {
        flippedID = id
        flip.set(min(max(share, 0), 1) * 180)
        syncFlip()
    }

    /// The spring takes the cover the rest of the way. With Reduce Motion the same spring drives a crossfade instead of
    /// the turn, since the sleeves are drawn without SwiftUI's animations.
    private func settleFlip() {
        syncFlip()
        run()
    }

    private func syncFlip() {
        if turn != flip.angle { turn = flip.angle }
        let ready = flippedID != nil && flip.landedOnBack
        if backReady != ready { backReady = ready }
        if flip.restsOnFront, flippedID != nil { flippedID = nil }
    }

    func watch(_ view: SleeveFlowStackView) { watchers.add(view) }

    private func sync(tick: Bool = true) {
        let new = motion.pos - Double(lead)
        if framePos != new {
            framePos = new
            for view in watchers.allObjects { view.flowMoved() }
        }
        pos = new
        let now = motion.front - lead
        if !fast, now != front { front = now }
        guard now != ticked else { return }
        ticked = now
        guard tick, motion.mode != .idle else { return }
        let time = CACurrentMediaTime()
        guard time - lastTick >= Self.tickInterval else { return }
        lastTick = time
        Haptics.tick()
    }

    private func run() {
        guard link == nil else { return }
        let link = CADisplayLink(target: SleeveFlowTicker { [weak self] link in self?.frame(link) }, selector: #selector(SleeveFlowTicker.fire))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        lastFrame = CACurrentMediaTime()
        lastPos = motion.pos
    }

    private func stop() {
        link?.invalidate()
        link = nil
        speed = 0
        if fast {
            fast = false
            sync(tick: false)
        }
        if !SleeveFlowMeter.sweeps { SleeveFlowMeter.finish() }
    }

    private func frame(_ link: CADisplayLink) {
        SleeveFlowMeter.frame(link)
        let now = link.timestamp
        let dt = min(0.05, max(0, now - lastFrame))
        lastFrame = now
        let moving = motion.step(dt)
        let turning = flip.step(dt)
        if dt > 0 {
            speed = speed * 0.6 + abs(motion.pos - lastPos) / dt * 0.4
            let now = fast ? speed > Self.slowSpeed : speed > Self.fastSpeed
            if now != fast { fast = now }
        }
        lastPos = motion.pos
        sync()
        if flippedID != nil { syncFlip() }
        // The link keeps running while the finger is down, which keeps the screen at its highest rate.
        if !moving, !turning, motion.mode != .drag, !flip.dragging { stop() }
    }
}

/// The display link's target, which holds the model weakly, since a display link holds its target.
private final class SleeveFlowTicker: NSObject {
    let tick: @MainActor (CADisplayLink) -> Void

    init(_ tick: @escaping @MainActor (CADisplayLink) -> Void) {
        self.tick = tick
    }

    @objc func fire(_ link: CADisplayLink) {
        MainActor.assumeIsolated { tick(link) }
    }
}

/// A sleeve that stands before the first album: the Recordings box, or a preset. The last one is at -1.
struct SleeveFlowOpener: Equatable, Identifiable {
    let id: String
    /// Its picture, once it is drawn.
    let image: UIImage?

    /// Another picture of the same sleeve is another sleeve for the layers that show it.
    var key: String { "\(id)|\(image.map { ObjectIdentifier($0).hashValue } ?? 0)" }
}

/// The sleeves that SwiftUI draws over the ones of Core Animation (SleeveFlowStacks): a cover that turns over to its
/// back, and in a row the sleeves near the front, between which the record stands. The rest of the time this view
/// draws nothing and reads nothing on the frames of a riffle.
struct SleeveFlowStage: View {
    let albums: [Album]
    let flow: SleeveFlowModel
    let layout: SleeveFlowLayout
    let expandedID: String?
    let playingID: String?
    let spinning: Bool
    /// The front album, when every one of its songs waits for a Mac that doesn't answer.
    let waitingID: String?
    /// The album whose cover turns over to its back, which `SleeveFlowBack` draws.
    let flippedID: String?
    /// The Recordings box and the presets, which stand before the first album while they are there.
    let openers: [SleeveFlowOpener]
    /// The sleeves nearer than this to the front, which Core Animation leaves out.
    let near: Double
    /// What moves with the music over the record of the album that plays, for a record of that size.
    var pulse: ((CGFloat) -> AnyView)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How near to the front SwiftUI draws the sleeves of a row, where the record stands between them: the front one and
    /// its neighbours while they tilt.
    static let rowNear = SleeveFlowMeter.near ?? 1.5

    var body: some View {
        let layout = layout.placed(flow)
        if SleeveFlowMeter.enabled { SleeveFlowMeter.drawn = 0 }
        let pos = flow.pos
        let (first, lo, hi) = shownRange(layout)
        let nearby = Set((openerPlaces(first) + (lo <= hi ? Array(lo ... hi) : [])).filter {
            abs(Double($0) - pos) < near || $0 >= 0 && albums[$0].id == flippedID || $0 < 0 && flippedID == RecordingsBox.flipID
        })
        return sleeves(layout: layout, only: nearby, record: layout.showsRecord)
            .offset(x: layout.front.minX, y: layout.front.minY)
            .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
            .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The places of the sleeves before the albums from `first` on.
    private func openerPlaces(_ first: Int) -> [Int] {
        let from = max(first, -openers.count)
        return from < 0 ? Array(from ... -1) : []
    }

    /// The first place that the stage draws, which is under 0 for the sleeves before the albums, and the albums.
    private func shownRange(_ layout: SleeveFlowLayout) -> (first: Int, lo: Int, hi: Int) {
        let pos = flow.pos
        let shown = layout.shownStacks(layout.geometry)
        let first = Int((pos - shown.before).rounded(.up))
        return (first, max(0, first), min(albums.count - 1, Int((pos + shown.after).rounded(.down))))
    }

    /// The sleeves, laid out on the front sleeve's square: all of them, or `only` those, by their place, where the
    /// sleeves before the albums are under 0. The record beside the front sleeve shows with `record`.
    private func sleeves(layout: SleeveFlowLayout, only: Set<Int>? = nil, record: Bool = false) -> some View {
        let pos = flow.pos
        let count = albums.count
        let side = layout.side
        let geometry = layout.geometry
        let (first, lo, hi) = shownRange(layout)
        let drawn: [(album: Album, d: Double)] = lo <= hi
            ? (lo ... hi).compactMap { i in only?.contains(i) ?? true ? (albums[i], Double(i) - pos) : nil }
            : []
        let before: [(opener: SleeveFlowOpener, d: Double)] = openerPlaces(first).filter { only?.contains($0) ?? true && Double($0) <= pos + layout.shownStacks(geometry).after }
            .map { (openers[openers.count + $0], Double($0) - pos) }
        if SleeveFlowMeter.enabled { SleeveFlowMeter.drawn += drawn.count }
        // Read only while a cover turns, so a riffle doesn't redraw for it.
        let turn = flippedID == nil ? 0 : flow.turn
        let radians = turn * .pi / 180
        let stacks = layout.revealedStacks
        return ZStack {
            // The box and the presets, as sleeves without a record, a sheen or wear. Only the Apple TV turns the box over,
            // to the recordings on its back, as a cover turns.
            ForEach(before, id: \.opener.id) { opener, d in
                let placement = geometry.place(d)
                let turned = opener.id == RecordingsBox.flipID && flippedID == opener.id
                let face = !turned ? 1 : reduceMotion ? (1 + cos(radians)) / 2 : cos(radians) >= 0 ? 1.0 : 0
                let shade = turned && !reduceMotion ? abs(sin(radians)) * 0.35 : 0
                SleeveFlowBoxFace(image: opener.image, side: side, radius: layout.radius)
                    .equatable()
                    .overlay { RoundedRectangle(cornerRadius: layout.radius, style: .continuous).fill(.black.opacity(placement.shade + shade)) }
                    .projectionEffect(ProjectionTransform(turned && !reduceMotion
                            ? CATransform3DConcat(geometry.turn(turn), placement.transform) : placement.transform))
                    .opacity(placement.opacity * face)
                    .zIndex(placement.zIndex)
            }
            ForEach(drawn, id: \.album.id) { album, d in
                let placement = geometry.place(d)
                let turned = album.id == flippedID
                // Its front faces the eye until the turn passes edge-on. With Reduce Motion it fades instead.
                let face = !turned ? 1 : reduceMotion ? (1 + cos(radians)) / 2 : cos(radians) >= 0 ? 1.0 : 0
                let shade = turned && !reduceMotion ? abs(sin(radians)) * 0.35 : 0
                let wear = SleeveWear.of(album: album.id)
                // A sleeve fades with its stack as it tilts away from the front.
                let stack = d < 0 ? 1 + (stacks.before - 1) * min(-d, 1) : 1 + (stacks.after - 1) * min(d, 1)
                SleeveFlowFace(album: album, side: side, radius: layout.radius, wear: wear, open: album.id == expandedID,
                               waiting: album.id == waitingID)
                    .equatable()
                    .overlay {
                        if let sheen = wear.sheen {
                            // Gone by the time the sleeve reaches the stacks, as SleeveFlowStacks draws it.
                            SleeveSheen(song: album.coverSong, shape: sheen, side: side, radius: layout.radius, offset: d,
                                        vertical: layout.vertical)
                                .opacity((album.id == waitingID ? SongsSleeve.waitingOpacity : 1) * min(max((1.5 - abs(d)) / 0.5, 0), 1))
                        }
                    }
                    .overlay { RoundedRectangle(cornerRadius: layout.radius, style: .continuous).fill(.black.opacity(placement.shade + shade)) }
                    .projectionEffect(ProjectionTransform(turned && !reduceMotion
                            ? CATransform3DConcat(geometry.turn(turn), placement.transform) : placement.transform))
                    .opacity(placement.opacity * face * stack)
                    .zIndex(placement.zIndex)
            }
            // None while the box or a preset is in front, which hold no record. With the front sleeve, never blurred.
            if record, layout.showsRecord, lo <= hi, pos.rounded() >= 0 {
                let front = min(max(Int(pos.rounded()), 0), count - 1)
                let placement = geometry.place(Double(front) - pos)
                let album = albums[front]
                let record = side * 0.92
                let peek = album.id == expandedID || album.id == playingID ? SongsSleeveLayout.pulledPeek : SongsSleeveLayout.restingPeek
                // One record for whichever sleeve is in front, behind it, so the records don't pile up in the stacks.
                SongsRecord(song: album.coverSong, size: record, spinning: spinning && album.id == playingID, shadow: false)
                    .overlay { if let pulse, album.id == playingID { pulse(record) } }
                    .background { SleeveFlowShadow(width: record, height: record, circle: true, blur: side * 0.025, y: side * 0.02) }
                    .offset(x: side * (1 + peek) - record)
                    .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.2), value: peek)
                    .frame(width: side, height: side, alignment: .leading)
                    .opacity(album.id == waitingID ? SongsSleeve.waitingOpacity : 1)
                    .projectionEffect(ProjectionTransform(placement.transform))
                    .zIndex(placement.zIndex - 0.5)
            }
        }
        .frame(width: side, height: side)
    }
}

/// The blur of the stacks in the column of an upright iPad window. The sleeves stay sharp for a third of the way from
/// the front sleeve to each end of the screen, and the blur then grows with the square of the distance, to its largest
/// at the end. Each sleeve of the stacks shows the blur at its centre (SleeveFlowStacks).
struct SleeveFlowFocus {
    /// Where the sleeves blur: in the column of an upright iPad window, from a third of the way to each end of the screen,
    /// and elsewhere in the bands at the screen's edges, where the stacks go on behind the status bar, the mini player
    /// and the buttons. Each band's depth is in points.
    enum Kind: Equatable {
        case column
        case bands(start: CGFloat, end: CGFloat)
    }

    /// The blur at the very ends of the screen, in points.
    static let largest: CGFloat = 24
    /// The share of the way to each end of the screen that stays sharp in the column.
    static let sharp: CGFloat = 1.0 / 3

    /// Where the blur starts before the front sleeve and after it along the flow, and the flow's length.
    let start: CGFloat
    let end: CGFloat
    let length: CGFloat
    let vertical: Bool
    /// In a band, the blur grows evenly and is full before the edge, as behind the status bar. In the column it grows
    /// slowly at first, over the long way to each end.
    let bands: Bool

    init(_ kind: Kind, layout: SleeveFlowLayout) {
        vertical = layout.vertical
        length = vertical ? layout.size.height : layout.size.width
        if case .bands = kind { bands = true } else { bands = false }
        switch kind {
        case .column:
            let top = layout.front.minY, bottom = layout.front.maxY
            start = top * (1 - Self.sharp)
            end = bottom + (length - bottom) * Self.sharp
        case let .bands(near, far):
            start = near
            end = length - far
        }
    }

    /// The blur of a sleeve whose centre shows at `point` of the flow, in points.
    func radius(at point: CGPoint) -> CGFloat {
        let p = vertical ? point.y : point.x
        let t: CGFloat
        if p < start {
            t = start > 0 ? 1 - p / start : 1
        } else if p > end {
            t = (p - end) / max(length - end, 1)
        } else {
            return 0
        }
        if bands { return Self.largest * min(max(t / 0.7, 0), 1) }
        let s = min(max(t, 0), 1)
        return Self.largest * s * s
    }
}

/// The title and artist of the album in front, floating over its sleeve at a depth of their own: while the flow
/// moves they slide further than the sleeves, the old title fading out as the next one fades in, and they settle
/// with the flow. A change of side slides them across. With Reduce Motion they only fade.
struct SleeveFlowCaption: View {
    /// The artist, or for a folder of songs without tags (named after the folder, like its artist), its song count.
    static func subtitle(_ album: Album) -> String {
        guard album.untagged else { return album.artist }
        return album.songs.count == 1 ? "1 song" : "\(spacedCount(album.songs.count)) songs"
    }

    let albums: [Album]
    let flow: SleeveFlowModel
    let layout: SleeveFlowLayout
    let waitingID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let textSide: SleeveFlowTextSide = layout.vertical ? flow.textSide : .below
        let slide = textSide == .below || reduceMotion ? 0 : layout.side * 0.22
        // A fast riffle passes albums faster than their titles can be read, so the title waits for it to slow down.
        ZStack(alignment: .topLeading) {
            if !flow.fast {
                titles(textSide)
                    .id(textSide)
                    .transition(.opacity.combined(with: .offset(x: textSide == .left ? slide : -slide)))
            }
        }
        .animation(.easeOut(duration: 0.15), value: flow.fast)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func titles(_ textSide: SleeveFlowTextSide) -> some View {
        let layout = layout.placed(flow)
        let rect = layout.caption(textSide)
        let pos = flow.pos
        return ZStack(alignment: .topLeading) {
            if reduceMotion {
                let front = flow.front
                if albums.indices.contains(front) {
                    title(albums[front], textSide: textSide, rect: rect)
                        .offset(x: rect.minX, y: rect.minY)
                        .id(albums[front].id)
                        .transition(.opacity)
                }
            } else {
                // The titles within three quarters of an album of the front, so two of them cross-fade between sleeves.
                let lo = max(0, Int((pos - 0.75).rounded(.up))), hi = min(albums.count - 1, Int((pos + 0.75).rounded(.down)))
                if lo <= hi {
                    ForEach(Array(albums[lo ... hi].enumerated()), id: \.element.id) { offset, album in
                        let d = Double(lo + offset) - pos
                        let shift = CGFloat(d) * layout.parallax
                        title(album, textSide: textSide, rect: rect)
                            .offset(x: rect.minX + (layout.vertical ? 0 : shift), y: rect.minY + (layout.vertical ? shift : 0))
                            .opacity(max(0, 1 - abs(d) * 1.6))
                    }
                }
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.25) : nil, value: flow.front)
    }

    private func title(_ album: Album, textSide: SleeveFlowTextSide, rect: CGRect) -> some View {
        SleeveFlowTitle(title: album.title, subtitle: SleeveFlowCaption.subtitle(album), textSide: textSide,
                        width: rect.width, height: rect.height, waiting: album.id == waitingID, scale: layout.textScale)
            .equatable()
    }
}

/// One album's title and artist, with a soft glow of the page's colour under them, so they read over any cover. The
/// glow is drawn once into a picture, which then only moves and fades on the frames of a riffle.
private struct SleeveFlowTitle: View, Equatable {
    let title: String
    let subtitle: String
    let textSide: SleeveFlowTextSide
    let width: CGFloat
    let height: CGFloat
    let waiting: Bool
    /// The text's size against the iPhone's.
    var scale: CGFloat = 1

    /// Room around the text for its glow, which the drawing group would cut off.
    private static let glowRoom: CGFloat = 28
    /// SF Pro's semi-condensed width, between the standard width and `.condensed` (-0.2).
    private static let semiCondensed = Font.Width(-0.1)

    var body: some View {
        let below = textSide == .below
        let alignment: HorizontalAlignment = textSide == .left ? .leading : textSide == .right ? .trailing : .center
        let text: TextAlignment = textSide == .left ? .leading : textSide == .right ? .trailing : .center
        // Over a cover the text is white with a dark shadow in both appearances. Under a row's cover it sits on the
        // background, in the text colours with a glow of the background.
        let glow = below ? Theme.background : Color.black
        VStack(alignment: alignment, spacing: (below ? 1 : 3) * scale) {
            // The album's name is set in the plain system face, at its heaviest weight and semi-condensed, like the type on a sleeve.
            let name = Text(title)
                .font(.system(size: (below ? 26 : 34) * scale, weight: .black).width(Self.semiCondensed))
                .foregroundStyle(below ? Theme.ink : .white)
            // On one line under the cover, a name too long for the width scrolls. Over the cover it takes two lines.
            if below {
                Marquee { name }
            } else {
                name.lineLimit(2)
            }
            let artist = SleeveArtistStyle.current
            Marquee {
                Text(artist.text(subtitle))
                    .font(artist.font((below ? 17 : 20) * scale))
                    .tracking(artist.tracking)
                    .foregroundStyle(below ? Theme.muted : .white.opacity(0.85))
            }
        }
        .multilineTextAlignment(text)
        .minimumScaleFactor(0.8)
        .shadow(color: glow.opacity(below ? 0.85 : 0.5), radius: 16)
        .shadow(color: glow.opacity(below ? 0.75 : 0.45), radius: 5)
        .shadow(color: glow.opacity(below ? 0.5 : 0.4), radius: 1.5)
        .padding(Self.glowRoom)
        .drawingGroup()
        .padding(-Self.glowRoom)
        .frame(width: width, height: height,
               alignment: textSide == .left ? .bottomLeading : textSide == .right ? .bottomTrailing : .top)
        .opacity(waiting ? SongsSleeve.waitingOpacity : 1)
    }
}

/// Muskey runs with made-up data, for UI tests and screenshots (`--mock`), which turns on the flags that hold the flow in
/// a state for a screenshot.
enum MockLaunch {
    static let enabled = ProcessInfo.processInfo.arguments.contains("--mock")
}

/// How the artist under the album's name is set. The app uses SF Compact Text at heavy, or SF Pro semi-condensed when
/// the SF Compact file is missing. With mocks,
/// `--artist-style=<face>-<weight>[-caps|-lower][-italic]` sets another one for screenshots that compare them, with a
/// face of rounded, sans, semicondensed, compact, mono or serif, and a weight from ultralight to black.
struct SleeveArtistStyle {
    enum Face: String { case rounded, sans, semicondensed, compact, mono, serif }
    enum Letters { case asWritten, caps, lower }

    var face = Face.compact
    var weight = Font.Weight.heavy
    var weightName = "heavy"
    var letters = Letters.asWritten
    var italic = false

    static let current: SleeveArtistStyle = {
        guard MockLaunch.enabled,
              let id = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--artist-style=") })?.dropFirst(15)
        else { return SleeveArtistStyle() }
        let weights: [Substring: Font.Weight] = ["ultralight": .ultraLight, "thin": .thin, "light": .light, "regular": .regular,
                                                 "medium": .medium, "semibold": .semibold, "bold": .bold, "heavy": .heavy, "black": .black]
        var style = SleeveArtistStyle()
        for part in id.split(separator: "-") {
            if let face = Face(rawValue: String(part)) { style.face = face }
            if let weight = weights[part] {
                style.weight = weight
                style.weightName = String(part)
            }
            if part == "caps" { style.letters = .caps }
            if part == "lower" { style.letters = .lower }
            if part == "italic" { style.italic = true }
        }
        return style
    }()

    func text(_ artist: String) -> String {
        switch letters {
        case .asWritten: artist
        case .caps: artist.uppercased()
        case .lower: artist.lowercased()
        }
    }

    var tracking: CGFloat { letters == .caps ? (face == .mono ? 1.2 : 1.6) : 0 }

    /// The face at `size`, the size of the rounded face. Capitals and the monospaced face run wider, so they are set a
    /// little smaller.
    func font(_ size: CGFloat) -> Font {
        let scale: CGFloat = letters == .caps ? (face == .mono ? 0.7 : 0.72) : face == .mono ? 0.88 : face == .serif ? 1.05 : 1
        let font: Font = switch face {
        case .rounded: .system(size: size * scale, weight: weight, design: .rounded)
        case .sans: .system(size: size * scale, weight: weight)
        case .semicondensed: .system(size: size * scale, weight: weight).width(Font.Width(-0.1))
        case .compact: Self.compact(size * scale, weightName).map { Font($0) }
            ?? .system(size: size * scale, weight: weight).width(Font.Width(-0.1))
        case .mono: .system(size: size * scale, weight: weight, design: .monospaced)
        case .serif: .system(size: size * scale, weight: weight, design: .serif)
        }
        return italic ? font.italic() : font
    }

    /// The faces of SF Compact, the Apple Watch's face, by PostScript name. iOS has the font but no API that asks for
    /// it, so it is read from the file beside the system font's. Empty when that file isn't there.
    private static let compactFaces: [String: CTFontDescriptor] = {
        let system = CTFontCreateUIFontForLanguage(.system, 17, nil)
        guard let url = system.flatMap({ CTFontCopyAttribute($0, kCTFontURLAttribute) as? URL }),
              let faces = CTFontManagerCreateFontDescriptorsFromURL(
                  url.deletingLastPathComponent().appendingPathComponent("SFCompact.ttf") as CFURL
              ) as? [CTFontDescriptor]
        else { return [:] }
        return Dictionary(faces.compactMap { face in
            (CTFontDescriptorCopyAttribute(face, kCTFontNameAttribute) as? String).map { ($0, face) }
        }, uniquingKeysWith: { first, _ in first })
    }()

    /// SF Compact Text at a named weight: the text optical size at any size, which spaces the letters wider than
    /// the display size that larger text gets by default.
    private static func compact(_ size: CGFloat, _ weight: String) -> CTFont? {
        let key = "\(weight) \(size)"
        if let font = compactFonts.withLock({ $0[key] }) { return font }
        guard let face = compactFaces[".SFCompact-" + weight.prefix(1).uppercased() + weight.dropFirst()] else { return nil }
        let font = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(face, [kCTFontOpticalSizeAttribute: 19] as CFDictionary), size, nil)
        compactFonts.withLock { $0[key] = font }
        return font
    }

    /// The fonts made so far, since the title is drawn again on every frame of a scroll through the sleeves.
    private static let compactFonts = Mutex<[String: CTFont]>([:])
}

/// A sleeve of the flow, which keeps its cover while only its place changes.
private struct SleeveFlowFace: View, Equatable {
    let album: Album
    let side: CGFloat
    let radius: CGFloat
    /// The styles drawn into its cover.
    let wear: SleeveWear
    let open: Bool
    let waiting: Bool

    static func == (a: Self, b: Self) -> Bool {
        a.album.id == b.album.id && a.album.coverSong?.id == b.album.coverSong?.id && a.album.coverSong?.coverID == b.album.coverSong?.coverID && a.side == b.side && a.radius == b.radius
            && a.wear == b.wear && a.open == b.open && a.waiting == b.waiting
    }

    var body: some View {
        ZStack {
            SleeveFlowShadow(width: side, height: side, corner: radius, blur: side * 0.035, y: side * 0.025)
            SongsSleeve(song: album.coverSong, side: side, open: open, shadow: false, radius: radius, wear: wear)
                .overlay {
                    // Faded toward the page like a dimmed sleeve of the grid, without showing the sleeves behind it.
                    if waiting { Theme.background.opacity(1 - SongsSleeve.waitingOpacity) }
                }
        }
        .frame(width: side, height: side)
    }
}

/// A soft shadow under a sleeve or a record, blurred once into a picture that then moves with its sleeve like the
/// cover does. A live shadow would be drawn offscreen again on every frame of a riffle.
struct SleeveFlowShadow: View {
    let width: CGFloat
    let height: CGFloat
    var corner: CGFloat = 0
    var circle = false
    /// The blur's standard deviation and the shadow's drop, in points.
    let blur: CGFloat
    let y: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var scale

    @MainActor private static var cache: [String: UIImage] = [:]

    var body: some View {
        let pad = blur * 3 + y
        if let image = Self.image(width: width, height: height, corner: corner, circle: circle, blur: blur, y: y, pad: pad, scale: scale) {
            Image(uiImage: image)
                .resizable()
                .frame(width: width + pad * 2, height: height + pad * 2)
                // Theme.shadow's two strengths, on a shadow drawn at full strength.
                .opacity(colorScheme == .dark ? 0.4 : 0.14)
                .allowsHitTesting(false)
        }
    }

    @MainActor static func image(width: CGFloat, height: CGFloat, corner: CGFloat, circle: Bool, blur: CGFloat, y: CGFloat,
                                         pad: CGFloat, scale: CGFloat) -> UIImage? {
        let key = "\(Int(width * 4))x\(Int(height * 4))|\(circle)|\(Int(blur * 4))|\(Int(y * 4))|\(Int(scale))"
        if let image = cache[key] { return image }
        let size = CGSize(width: width + pad * 2, height: height + pad * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let shape = CGRect(x: pad, y: pad + y, width: width, height: height)
        let solid = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor.black.setFill()
            (circle ? UIBezierPath(ovalIn: shape) : UIBezierPath(roundedRect: shape, cornerRadius: corner)).fill()
        }
        guard let source = CIImage(image: solid) else { return nil }
        let blurred = source.clampedToExtent().applyingGaussianBlur(sigma: Double(blur * scale)).cropped(to: source.extent)
        guard let cg = CIContext().createCGImage(blurred, from: source.extent) else { return nil }
        let image = UIImage(cgImage: cg, scale: scale, orientation: .up)
        cache[key] = image
        return image
    }
}

/// The box among the cabinet's sleeves, with the same soft shadow under it, drawn from its picture.
struct SleeveFlowBoxFace: View, Equatable {
    let image: UIImage?
    let side: CGFloat
    let radius: CGFloat
    var shadow = true

    static func == (a: Self, b: Self) -> Bool {
        a.image === b.image && a.side == b.side && a.radius == b.radius && a.shadow == b.shadow
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if shadow {
                SleeveFlowShadow(width: side, height: side, corner: radius, blur: side * 0.035, y: side * 0.025)
            }
            Group {
                if let image { Image(uiImage: image).resizable() } else { Color(red: 0.2, green: 0.19, blue: 0.21) }
            }
                .frame(width: side, height: side)
                .clipShape(shape)
                .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75) }
        }
        .frame(width: side, height: side)
    }
}
