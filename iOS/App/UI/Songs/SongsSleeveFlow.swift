import CoreImage
import CoreText
import QuartzCore
import SwiftUI
import Synchronization
import UIKit
import UIKit.UIGestureRecognizerSubclass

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
    /// In a riffle placed for the flow's position (`placed`): where each sleeve has its place, and the place of the
    /// front sleeve, in the motion's places.
    private(set) var crate: SleeveFlowCrate?
    private(set) var crateFront: Double = 0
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

    /// A column in Riffle motion: every sleeve has its place from the top of the flow to its foot, the finger picks the
    /// sleeve at its height, and the front sleeve stands at its own place, with the stacks before and after it filling
    /// the flow above and below it (SleeveFlowCrate). Otherwise the front sleeve keeps its place and the stacks scroll.
    var riffles: Bool { vertical && riffle }

    /// The space between the front sleeve and the sides of the screen in portrait.
    static let margin: CGFloat = 12
    /// The depth of the bands at the top and bottom of the screen where the stacks go on under a blur, past the safe
    /// area, and past the mini player at the bottom (SleeveFlowEdges), and of the fade at the column's ends that stop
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
    /// The fewest points between the places of two sleeves in a riffle. A library with more albums than fit shows a
    /// window of them, which moves on while the finger stays near an end (`SleeveFlowModel.scrollCrate`).
    static let crateGap: CGFloat = 3
    /// The fewest points between two of the far sleeves that a riffle draws. Where the places are closer, only every
    /// second or third sleeve past `crateNear` is drawn, which shows the same under the blur and costs less.
    static let crateStrip: CGFloat = 6
    static let crateNear = 24.0

    /// `side` keeps the sleeves at that size, for the frames of the rail's animated change of height: a new side on
    /// every frame would blur a new shadow for each one.
    init(size: CGSize, vertical: Bool, insets: EdgeInsets = EdgeInsets(), rail: Bool = false, column: Bool = false,
         bleed: CGFloat = 0, foot: CGFloat = 0, riffle: Bool = false, screen: EdgeInsets = EdgeInsets(),
         side fixedSide: CGFloat? = nil) {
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
            let top = insets.top + 10, bottom = max(insets.bottom, 8) + Self.rowBottom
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
    var pointsPerAlbum: Double { SleeveFlowMotion.pointsPerAlbum(side: Double(side)) }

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

    /// The places of a riffle with `count` sleeves, from the first one of its window, `first`, at the top. The finger
    /// picks from the top of the flow to the row of buttons under the column. A library whose sleeves don't fit
    /// `crateGap` points apart shows a window of as many as fit.
    func crate(count: Int, first: Double) -> SleeveFlowCrate {
        let top = max(insets.top, screen.top) + Self.margin
        let bottom = max(top + 1, size.height - max(insets.bottom, screen.bottom) - crateFoot - Self.margin)
        let length = bottom - top
        let gap = count > 1 ? max(length / CGFloat(count - 1), Self.crateGap) : length
        let window = count > 1 ? min(count, Int(length / gap + 0.001) + 1) : max(count, 0)
        let start = min(max(first, 0), Double(max(count - window, 0)))
        return SleeveFlowCrate(top: top, bottom: bottom, count: count, first: start, length: window, gap: gap)
    }

    @MainActor func crate(for flow: SleeveFlowModel) -> SleeveFlowCrate { crate(count: flow.crateCount, first: flow.crateFirst) }

    /// The layout for the flow's position. In a riffle the front sleeve stands at its place, kept inside `anchorSpan`,
    /// and each stack spreads to its end of the screen. Elsewhere the front sleeve keeps its place.
    @MainActor func placed(_ flow: SleeveFlowModel) -> SleeveFlowLayout {
        guard riffles else { return self }
        return placed(crate(for: flow), at: flow.pos + Double(flow.lead))
    }

    /// The layout of a riffle with its front sleeve at `place`, in the motion's places.
    func placed(_ crate: SleeveFlowCrate, at place: Double) -> SleeveFlowLayout {
        var layout = self
        let span = anchorSpan
        let y = min(max(crate.place(place), span.lowerBound), span.upperBound)
        layout.centre.y = y
        // The stacks reach the screen's ends, past the places that the finger picks from.
        layout.stepBefore = Self.crateStep(room: y, sleeves: place - crate.first, side: side)
        layout.step = Self.crateStep(room: size.height - y, sleeves: crate.last - place, side: side)
        layout.range = .infinity
        layout.crate = crate
        layout.crateFront = place
        return layout
    }

    /// The room under a riffle's places: the column's row of buttons, or the iPhone's mini player and search bar.
    private var crateFoot: CGFloat { column ? foot : rail ? 0 : SongsMiniPlayer.room }

    /// The space that spreads `sleeves` stacked sleeves over `room` points from the front sleeve's centre. A sleeve `a`
    /// places away, from the second on, stands 0.57 + (a − 1) × step sides away and 0.32 sides deeper, which the
    /// perspective of 2.8 sides draws 2.8 / 3.12 as far. A few sleeves in a tall flow spread no wider than the rail's.
    private static func crateStep(room: CGFloat, sleeves: Double, side: CGFloat) -> Double {
        guard sleeves > 1 else { return railStep }
        let step = (Double(room / side) * 3.12 / 2.8 - 0.57) / (sleeves - 1)
        return min(max(step, 0.002), railStep)
    }

    /// The places of a riffle where the sleeve `index` is drawn: every sleeve near the front, and past `crateNear` only
    /// as many as stay `crateStrip` points apart. In album indexes, as the stage counts them.
    func drawsInCrate(_ index: Int, pos: Double) -> Bool {
        guard let crate, crate.gap < Self.crateStrip else { return true }
        let stride = Int((Self.crateStrip / crate.gap).rounded(.up))
        return abs(Double(index) - pos) <= Self.crateNear || index % stride == 0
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
        // A riffle shows every sleeve of its window.
        if let crate { return (crateFront - crate.first, crate.last - crateFront) }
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
            return CGRect(x: (sleeve.midX - width / 2).rounded(), y: sleeve.maxY + 8, width: width, height: Self.rowCaption - 8)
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

/// The places of the sleeves in Riffle motion, along a column from the top of the flow to its foot, as records stand in a
/// crate: the finger picks the sleeve at its height. A library with more sleeves than fit `SleeveFlowLayout.crateGap`
/// points apart shows a window of them.
struct SleeveFlowCrate: Equatable {
    /// Where the finger picks along the flow: the first sleeve of the window at `top`, its last at `bottom`.
    let top: CGFloat
    let bottom: CGFloat
    /// The sleeves of the crate, in the motion's places: the Recordings box and the top shelf come first, and the
    /// hidden albums of the bottom shelf stay out.
    let count: Int
    /// The window: its first sleeve, and how many sleeves it holds.
    let first: Double
    let length: Int
    /// The points between the places of two sleeves.
    let gap: CGFloat

    var last: Double { first + Double(max(length - 1, 0)) }
    func place(_ index: Double) -> CGFloat { top + CGFloat(index - first) * gap }
    func index(atY y: CGFloat) -> Double { first + Double((min(max(y, top), bottom) - top) / max(gap, 0.001)) }
}

/// The rail's own flow, and the animation of the rail's own changes, which the sleeves follow when the riffle gets
/// taller or shorter.
struct SleeveFlowRail {
    let flow: SleeveFlowModel
    var resize: Animation?
}

/// The flow's layers, laid out for a height that SwiftUI moves through on every frame of an animated change. In the
/// iPad's rail the sleeves then move and spread with the riffle's frame while Recents opens or closes above it. Laid
/// out for the new height at once, they jumped there while the frame around them was still moving. The songs face
/// changes height at once, as it always has.
private struct SleeveFlowHeight<Content: View>: View, Animatable {
    var height: CGFloat
    let animated: Bool
    @ViewBuilder let content: (CGFloat) -> Content

    var animatableData: CGFloat {
        get { animated ? height : 0 }
        set { if animated { height = newValue } }
    }

    var body: some View { content(height) }
}

/// The rail's riffle fades into the glass at both ends, over the room that the front sleeve keeps from each end, where
/// the sleeves of the stacks reach.
private struct SleeveFlowEnds: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: SleeveFlowLayout.margin)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: SleeveFlowLayout.margin)
        }
    }
}

/// The page's colour behind the status bar and under the row of buttons, over the column's most blurred sleeves, so the
/// time and the buttons read over any cover.
private struct SleeveFlowShades: View {
    let layout: SleeveFlowLayout

    static let top = 0.5
    static let bottom = 0.45

    var body: some View {
        VStack(spacing: 0) {
            shade(Self.top, from: .top)
                .frame(height: layout.insets.top + 30)
            Spacer(minLength: 0)
            shade(Self.bottom, from: .bottom)
                .frame(height: layout.insets.bottom + layout.foot)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Eased, so the shade has no edge where it ends.
    private func shade(_ amount: Double, from edge: UnitPoint) -> some View {
        let stops = (0 ... 6).map { i in
            let t = Double(i) / 6
            return Gradient.Stop(color: Theme.background.opacity(amount * (1 - t * t * (3 - 2 * t))), location: t)
        }
        return LinearGradient(stops: stops, startPoint: edge, endPoint: edge == .top ? .bottom : .top)
    }
}

/// The flow of the songs face lays out under the status bar and the home indicator, which its stacks reach.
private struct FullScreenFlow: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on { content.ignoresSafeArea() } else { content }
    }
}

// MARK: Model

/// The flow's position, moved by the finger and by a display link while it coasts or springs, with a selection tick
/// for each sleeve that passes the front, and the side of the front sleeve that its title floats on. Kept by the songs
/// face, so the flow stays where it was while search results show or the page turns.
///
/// Positions and indexes count albums from the first one, also when the Recordings box stands before it: the box is at
/// -1, and the motion, which counts sleeves from the first one, is shifted by `lead`. The albums of the top shelf come
/// first, and the flow starts on the album after them, at `start`.
@MainActor @Observable
final class SleeveFlowModel {
    /// Where the flow stands, which the sleeves and the titles read on every frame.
    private(set) var pos: Double = 0
    /// The album in front, which VoiceOver reads when it changes, or -1 for the Recordings box.
    private(set) var front = 0
    /// Sleeves before the first album: 1 while the Recordings box stands there, 0 otherwise. Observed, so the flow
    /// draws the box as soon as it is there.
    private(set) var lead = 0
    /// The albums of the top shelf, which stand behind the soft stop with the Recordings box.
    private(set) var shelf = 0
    /// The hidden albums of the bottom shelf, which stand behind the soft stop after the last album.
    private(set) var tail = 0
    /// The part of the front sleeve that its title sits on, across from where the last drag was.
    private(set) var textSide: SleeveFlowTextSide = .left
    /// The flow stands as a column, and not as a row. The songs face's probe reports it for UI tests.
    var vertical = true
    /// In Riffle motion, the first sleeve of the window of a crate with more sleeves than fit, in the motion's places,
    /// and how many sleeves fit, which the flow sets from its layout (SleeveFlowCrate).
    private(set) var crateFirst: Double = 0
    @ObservationIgnored private(set) var crateLength = Int.max
    /// The riffle that the finger leads in Riffle motion: the crate's places when it began, the height where it began
    /// and the place that it picked there, from the window's first sleeve, and where the finger is now. The rest of the
    /// riffle runs through that place on its way to either end.
    @ObservationIgnored private var scrub: (crate: SleeveFlowCrate, y0: CGFloat, a0: Double, y: CGFloat)?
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
    /// Albums a second that the window of a crate moves on while the finger stays at its very end, and the share of the
    /// crate's length at each end where it starts to move.
    static let crateScroll: Double = 40
    static let crateEdge: CGFloat = 0.08

    /// The number of albums.
    var count: Int { motion.count - lead }
    /// The sleeves of a riffle's crate: every one but the hidden albums of the bottom shelf.
    var crateCount: Int { max(motion.count - tail, 0) }
    /// The first album after the top shelf, where the flow starts.
    var start: Int { shelf }

    func setCount(_ n: Int) {
        guard n + lead != motion.count else { return }
        motion.setCount(n + lead)
        sync(tick: false)
    }

    /// The Recordings box comes before the first album, or goes, or the top shelf holds another number of albums. The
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

    func touchDown(at time: TimeInterval, screenLength: Double, pointsPerAlbum: Double) {
        motion.screenLength = screenLength
        motion.pointsPerAlbum = pointsPerAlbum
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

    func release(at time: TimeInterval) {
        motion.release(at: time)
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

    // MARK: Riffle motion

    /// The layout's crate holds `length` sleeves at most. The window keeps the front sleeve in it.
    func setCrateLength(_ length: Int) {
        guard length != crateLength else { return }
        crateLength = length
        keepInCrate()
    }

    /// The finger begins a riffle at the height `y`, on the sleeve at `place` in the motion's places: the front sleeve,
    /// which then leads the riffle from where it stands, or a sleeve of the stacks, which riffles to the front.
    func beginRiffle(at y: CGFloat, place: Double, crate: SleeveFlowCrate) {
        scrub = (crate, y, place - crate.first, y)
        followFinger()
        run()
    }

    func moveRiffle(to y: CGFloat) {
        guard scrub != nil else { return }
        scrub?.y = y
        followFinger()
        run()
    }

    /// The finger lifts: the flow settles on the sleeve nearest to where it was headed, which stays at its place.
    func endRiffle() {
        guard scrub != nil else { return }
        scrub = nil
        motion.settleOnTarget()
        run()
    }

    /// The place at the finger's height: from the place that the riffle began on, the rest of the way to each end of the
    /// window over the rest of the crate's length on that side. A riffle begun on the stacks picks the sleeve at each
    /// height; one begun on the front sleeve starts from it without a jump and still reaches both ends.
    private func followFinger() {
        guard let s = scrub else { return }
        let c = s.crate, first = crateFirst, last = first + Double(max(c.length - 1, 0))
        let a0 = min(max(first + s.a0, first), last)
        let y = min(max(s.y, c.top), c.bottom)
        let place: Double
        if y >= s.y0 {
            let room = c.bottom - s.y0
            place = room < 1 ? a0 : a0 + Double((y - s.y0) / room) * (last - a0)
        } else {
            let room = s.y0 - c.top
            place = room < 1 ? a0 : a0 - Double((s.y0 - y) / room) * (a0 - first)
        }
        motion.follow(SleeveFlowMotion.shape(place))
    }

    /// While the finger stays near an end of a crate with more sleeves than fit, its window moves on, faster the nearer
    /// the finger is to the end. Returns whether it moved.
    private func scrollCrate(_ dt: Double) -> Bool {
        guard let s = scrub, crateCount > crateLength else { return false }
        let c = s.crate, zone = max((c.bottom - c.top) * Self.crateEdge, 1)
        let depth: CGFloat = s.y > c.bottom - zone ? (s.y - c.bottom + zone) / zone
            : s.y < c.top + zone ? -(c.top + zone - s.y) / zone : 0
        guard depth != 0 else { return false }
        let most = Double(crateCount - crateLength)
        let next = min(max(crateFirst + Double(min(max(depth, -1), 1)) * Self.crateScroll * dt, 0), most)
        guard next != crateFirst else { return false }
        crateFirst = next
        followFinger()
        return true
    }

    /// The window of a crate with more sleeves than fit moves to the front sleeve once it stands outside, as after
    /// VoiceOver's swipes or an album brought to the front, with the front sleeve in its middle.
    private func keepInCrate() {
        guard crateCount > crateLength else {
            if crateFirst != 0 { crateFirst = 0 }
            return
        }
        guard scrub == nil else { return }
        let pos = motion.pos, length = Double(crateLength)
        guard pos < crateFirst || pos > crateFirst + length - 1 else { return }
        crateFirst = min(max((pos - length / 2).rounded(), 0), Double(crateCount - crateLength))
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

    private func sync(tick: Bool = true) {
        pos = motion.pos - Double(lead)
        keepInCrate()
        let now = motion.front - lead
        guard now != front else { return }
        front = now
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
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    private func frame(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = min(0.05, max(0, now - lastFrame))
        lastFrame = now
        _ = scrollCrate(dt)
        let moving = motion.step(dt)
        let turning = flip.step(dt)
        sync()
        if flippedID != nil { syncFlip() }
        // The link keeps running while the finger is down, which keeps the screen at its highest rate.
        if !moving, !turning, scrub == nil, motion.mode != .drag, !flip.dragging { stop() }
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

// MARK: Flow

/// The albums of Smart and Random as vinyl sleeves that fill the songs face: a column of sleeves standing almost
/// edge-on, with the one in front facing the eye and its title and artist floating over it. A drag anywhere riffles
/// through them, slowly one sleeve at a time and fast to an end in one swipe. A tap on the front sleeve plays its
/// album, a tap on another sleeve brings it to the front, and a long press on the front sleeve opens its songs in a
/// sheet. In landscape the sleeves stand in a row, with the title under the front cover.
///
/// The top shelf stands one swipe back from the first album, behind a soft stop: the albums put on it, newest nearest,
/// and the Recordings box before them while there are recordings, which a tap opens. The flow still starts on the first
/// album, so the shelf is there to reach but never in the way. The hidden albums stand on the bottom shelf, one swipe
/// on from the last album, behind a soft stop as well.
struct SongsSleeveFlow: View {
    /// The albums of the top shelf, then the others, then the hidden albums.
    let albums: [Album]
    /// How many of the albums are on the top shelf.
    var shelf = 0
    /// How many of the albums are hidden, at the end.
    var hidden = 0
    let state: SongsState
    /// In the rail beside Now Playing on an iPad: a flow of its own, always a column, whose covers don't turn over
    /// and whose front sleeve rides under the finger.
    var rail: SleeveFlowRail?
    /// The blur where the stacks reach the screen's edges. Off where the flow stands inside a card, as on the tour,
    /// whose edges aren't the screen's. The rail never has it: the blur lays the page's colour under the sleeves, which
    /// showed as a dark band over the rail's glass, so the rail fades its stacks into the glass instead (PadRail).
    var edgeBlur = true
    /// In the column of an upright iPad window, which stands in a frame as tall as the screen: how far that frame
    /// reaches past the column on each side, and the room at its foot for the row of buttons (SleeveFlowLayout).
    var bleed: CGFloat = 0
    var foot: CGFloat = 0
    /// Riffle or Scroll whatever the setting says, as on the tour, whose card is no taller than a sleeve and a half.
    var motion: CabinetMotion?
    @Environment(AppModel.self) private var model
    @Environment(\.turnPage) private var turnPage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var size: CGSize = .zero
    @State private var insets = EdgeInsets()
    /// The window's safe area, for the blur behind the status bar and the home indicator. The faces lay out under both,
    /// so SwiftUI reports no safe area inside them.
    @State private var screenInsets = EdgeInsets()
    /// The Recordings box drawn into a picture, made after a change rather than while the body is evaluated.
    @State private var boxPicture: (key: String, image: UIImage)?
    @Environment(\.displayScale) private var displayScale

    /// The id that playing and opening an album pass for the flow, where a list would pass the row of a sleeve.
    static let rowID = "flow"
    /// With mocks, `--sleeve-flow-row` lays the flow out as a row on a portrait screen, as landscape does.
    private static let forcedRow = SongsTestProbe.enabled && ProcessInfo.processInfo.arguments.contains("--sleeve-flow-row")

    private var flow: SleeveFlowModel { rail?.flow ?? state.albumFlow }

    /// The Recordings box, on the songs face while there are recordings. The iPad's rail keeps to the albums.
    private var box: RecordingsBox? {
        guard rail == nil else { return nil }
        return RecordingsBox(model.studio?.recordings ?? [])
    }

    /// With mocks, `--sleeve-flow-at=12.4` holds the flow between two sleeves, as in the middle of a riffle,
    /// `--caption=right` puts the title on the right, as after a drag on the left half, and `--cover-flipped` turns the
    /// front cover over to its songs, or `--cover-flipped=0.4` holds it that share of the way over.
    private static func holdForScreenshots(_ flow: SleeveFlowModel, albums: [Album]) {
        guard SongsTestProbe.enabled else { return }
        let args = ProcessInfo.processInfo.arguments
        if let at = args.first(where: { $0.hasPrefix("--sleeve-flow-at=") }).flatMap({ Double($0.dropFirst(17)) }) { flow.stand(at: at) }
        if args.contains("--caption=right") { flow.noteDrag(averageX: 0, width: 100, reduceMotion: true) }
        guard albums.indices.contains(flow.front) else { return }
        if args.contains("--cover-flipped") {
            flow.holdFlip(id: albums[flow.front].id, at: 1)
        } else if let share = args.first(where: { $0.hasPrefix("--cover-flipped=") }).flatMap({ Double($0.dropFirst(16)) }) {
            flow.holdFlip(id: albums[flow.front].id, at: share)
        }
    }

    var body: some View {
        // A row whenever the room is wider than tall: an iPhone held sideways, and an iPad in landscape, whose size
        // class stays regular both ways.
        let wide = size != .zero && size.width > size.height
        let vertical = rail != nil || (!Self.forcedRow && verticalSizeClass != .compact && !wide)
        // In the two columns of an upright iPad window the flow stands in the left one, beside the album's details: its
        // front sleeve moves with the finger, and its stacks blur more the nearer they come to the ends of the screen.
        let column = rail == nil && vertical && state.padColumns
        let shown = size == .zero ? CGSize(width: 402, height: 874) : size
        let riffle = motion.map { $0 == .riffle } ?? model.settings.riffles
        // Only the iPhone's flow lays out under the status bar: the rail and the column measure their own safe area.
        let screen = rail == nil && !column ? screenInsets : EdgeInsets()
        let layout = SleeveFlowLayout(size: shown, vertical: vertical, insets: insets, rail: rail != nil, column: column,
                                      bleed: bleed, foot: foot, riffle: riffle, screen: screen)
        // How many sleeves the riffle's places hold, which the model keeps the front sleeve's window to.
        let crateLength = layout.riffles ? layout.crate(count: flow.crateCount, first: 0).length : Int.max
        let box = box
        let lead = box == nil ? 0 : 1
        let boxKey = box.map { RecordingsBoxPicture.key($0, side: layout.side, scale: displayScale) }
        // Only once the flow has room for the box before the first album, and its picture is drawn.
        let boxImage = flow.lead > 0 && boxPicture?.key == boxKey ? boxPicture?.image : nil
        let boxInFront = flow.lead > 0 && flow.front < 0
        let front = boxInFront ? nil : albums.indices.contains(flow.front) ? albums[flow.front] : albums.first
        let waitingID = front.flatMap { waiting($0) ? $0.id : nil }
        let flippedID = flow.flippedID
        let flipped = flippedID.flatMap { id in albums.firstIndex { $0.id == id } }
        ZStack(alignment: .topLeading) {
            SleeveFlowHeight(height: shown.height, animated: rail?.resize != nil) { height in
                // The sleeves keep their size through the change; only the spacing of the stacks follows the height.
                let layout = height == shown.height ? layout
                    : SleeveFlowLayout(size: CGSize(width: shown.width, height: height), vertical: vertical, insets: insets,
                                       rail: rail != nil, column: column, bleed: bleed, foot: foot, riffle: riffle,
                                       screen: screen, side: layout.side)
                let layers = ZStack(alignment: .topLeading) {
                    SleeveFlowStage(albums: albums, flow: flow, layout: layout, expandedID: state.expandedAlbumID,
                                    playingID: model.player.song.map(model.library.albumID(of:)), spinning: model.player.isPlaying, waitingID: waitingID,
                                    flippedID: flipped == nil ? nil : flippedID, boxImage: boxImage, focus: column)
                        .transaction { $0.animation = nil }
                    // In an overlay of a flexible view, so the layer effect never changes the size that the flow measures.
                    // The column's stage blurs its own ends.
                    if edgeBlur, rail == nil, !column {
                        Color.clear
                            .overlay(alignment: .topLeading) {
                                SleeveFlowEdges(albums: albums, flow: flow, layout: layout, screenInsets: screenInsets, boxImage: boxImage)
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    if column { SleeveFlowShades(layout: layout) }
                    // The search bar sits over the title while it is open, and the back of a turned cover has the title.
                    // The column shows it too, beside the album's details: the eye stays on the sleeves during a riffle.
                    SleeveFlowCaption(albums: albums, flow: flow, layout: layout, waitingID: waitingID)
                        .opacity((state.searching && rail == nil) || flippedID != nil ? 0 : 1)
                        .animation(.easeOut(duration: 0.2), value: state.searching || flippedID != nil)
                }
                if rail != nil {
                    // The rail's riffle stands on the rail's foot, which stays still while Recents opens or closes
                    // above it, so its top edge moves down or up with the riffle's height. Laid out from the frame's
                    // new top, the sleeves landed there in the first frame. Its fade and corners move with it.
                    GeometryReader { room in
                        layers
                            .frame(width: room.size.width, height: height, alignment: .topLeading)
                            .mask { SleeveFlowEnds() }
                            .clipShape(.rect(cornerRadius: 18, style: .continuous))
                            .offset(y: room.size.height - height)
                    }
                } else if column {
                    // The blur fades into the page over the gap before the album's details on the right.
                    layers
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .mask {
                            HStack(spacing: 0) {
                                Color.black
                                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: layout.bleed)
                            }
                        }
                } else {
                    layers.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .modifier(SleeveFlowVoiceOver(front: front, value: boxInFront ? box?.voiceValue ?? "" : front.map(value) ?? "", flow: flow, state: state,
                                          rowID: Self.rowID, box: boxInFront, openRecordings: openRecordings))
            .accessibilityIdentifier(rail == nil ? "sleeve-flow" : "rail-flow")
            // Outside the flow's one VoiceOver element, so the back's songs can be reached one by one.
            if let flipped {
                SleeveFlowBack(album: albums[flipped], index: flipped, flow: flow, layout: layout, state: state)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .gesture(SleeveFlowGesture(layout: layout, flow: flow, reduceMotion: reduceMotion,
                                   enabled: { rail != nil || (!state.controlsOpen && !state.searching) },
                                   zone: { zone(at: $0, layout: layout) },
                                   pick: { pick(at: $0, layout: layout) },
                                   frontID: { albums.indices.contains(flow.front) ? albums[flow.front].id : nil },
                                   tap: { tap(at: $0, layout: layout) },
                                   longPress: { longPress(at: $0, layout: layout) }))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { new in
            if abs(new.width - size.width) > 0.5 || abs(new.height - size.height) > 0.5 {
                // In the rail the sleeves spread with the riffle's frame, on the same spring as the rail's own change.
                // The first size comes at once.
                if let resize = rail?.resize, size != .zero {
                    withAnimation(resize) { size = new }
                } else {
                    size = new
                }
            }
            screenInsets = Self.windowInsets()
        }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { new in
            // The rail floats inside the safe area, with none of its own.
            guard rail == nil else { return }
            // The keyboard of the search bar raises the bottom inset, and the sleeves stay where they are under it.
            insets = EdgeInsets(top: new.top, leading: new.leading, bottom: new.bottom > 80 ? insets.bottom : new.bottom, trailing: new.trailing)
        }
        .modifier(FullScreenFlow(on: rail == nil))
        .onAppear {
            flow.setLead(lead, shelf: shelf, hidden: hidden, count: albums.count)
            if flow.draw != state.draws {
                flow.draw = state.draws
                flow.unflip()
                flow.jump(to: flow.start)
                if rail == nil { Self.holdForScreenshots(flow, albums: albums) }
            }
            unflipUnlessInFront()
        }
        .onChange(of: vertical, initial: true) { _, vertical in flow.vertical = vertical }
        .onChange(of: crateLength, initial: true) { _, length in flow.setCrateLength(length) }
        .onChange(of: albums.count) { _, count in flow.setCount(count) }
        // The first recording made or the last one deleted, or the studio's list read late at launch.
        .onChange(of: lead) { _, lead in flow.setLead(lead, shelf: shelf, hidden: hidden, count: albums.count) }
        // An album put on the top shelf or taken off, which the album's reveal then brings into view.
        .onChange(of: shelf) { _, shelf in flow.setLead(lead, shelf: shelf, hidden: hidden, count: albums.count) }
        // An album hidden or shown again, which moves to the bottom shelf or back among the albums.
        .onChange(of: hidden) { _, hidden in flow.setLead(lead, shelf: shelf, hidden: hidden, count: albums.count) }
        .onChange(of: boxKey, initial: true) { _, key in
            guard let key, let box else { return boxPicture = nil }
            guard boxPicture?.key != key, let image = RecordingsBoxPicture.image(box, side: layout.side, scale: displayScale) else { return }
            boxPicture = (key, image)
        }
        .onChange(of: state.draws) { _, draws in
            flow.draw = draws
            flow.unflip()
            flow.setCount(albums.count)
            flow.riffleToStart(reduceMotion: reduceMotion)
        }
        // Another album in front, or the turned one hidden or deleted: the new front shows its cover.
        .onChange(of: flow.front) { unflipUnlessInFront() }
        .onChange(of: flipped) { unflipUnlessInFront() }
        // The search bar's results take the place of the sleeves, so the cover turns back before they show.
        .onChange(of: state.searching) { _, searching in
            if searching { flow.unflip(animated: true) }
        }
        // An album that was just added comes to the front, a moment after the sleeves show in place of the results.
        .onChange(of: state.revealAlbumID, initial: true) { _, id in
            guard let id, rail == nil else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                guard state.revealAlbumID == id else { return }
                state.revealAlbumID = nil
                let albums = state.orderedAlbums()
                guard let index = albums.firstIndex(where: { $0.id == id }) else { return }
                flow.setCount(albums.count)
                if reduceMotion { flow.jump(to: index) } else { flow.goTo(index, omega: 7) }
            }
        }
    }

    /// Only the front cover shows its back.
    private func unflipUnlessInFront() {
        guard let id = flow.flippedID else { return }
        if !albums.indices.contains(flow.front) || albums[flow.front].id != id { flow.unflip() }
    }

    /// What a touch that starts at `point` can do: turn the front cover over while the flow stands on it, turn the
    /// turned cover back from its heading or from the empty part under a short list, scroll or play the list under that
    /// heading, or riffle from the stacks. A cover still on its way over can be caught anywhere, since its list doesn't
    /// take touches yet.
    private func zone(at point: CGPoint, layout: SleeveFlowLayout) -> SleeveFlowZone {
        let rect = layout.placed(flow).front
        // The rail's covers never turn over, so a touch anywhere riffles.
        guard rect.contains(point), rail == nil else { return .outside }
        if flow.flippedID != nil {
            let y = point.y - rect.minY
            // The list starts under the heading's line, 1 point tall, and its last song's row ends at `backSongsEnd`.
            let empty = y > flow.backHeading + 1 + flow.backSongsEnd
            return !flow.backReady || y < flow.backHeading || empty ? .backHeading : .back
        }
        // The Recordings box has no back, so a drag across it riffles.
        return flow.front >= 0 && abs(flow.pos - Double(flow.front)) < 0.3 ? .front : .outside
    }

    /// The safe area of the window that shows the app, or none before it has one.
    private static func windowInsets() -> EdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let i = scene?.keyWindow?.safeAreaInsets ?? scene?.windows.first?.safeAreaInsets else { return EdgeInsets() }
        return EdgeInsets(top: i.top, leading: i.left, bottom: i.bottom, trailing: i.right)
    }

    /// The artist, or for a folder of songs without tags (named after the folder, like its artist), its song count.
    static func subtitle(_ album: Album) -> String {
        guard album.untagged else { return album.artist }
        return album.songs.count == 1 ? "1 song" : "\(spacedCount(album.songs.count)) songs"
    }

    /// Every song of the album waits for a Mac that doesn't answer.
    private func waiting(_ album: Album) -> Bool {
        _ = state.version
        return !album.songs.contains(where: model.canPlay)
    }

    private func value(_ album: Album) -> String {
        let place = "\(spacedCount(flow.front + 1)) of \(spacedCount(albums.count))"
        return waiting(album) ? "\(album.title), \(Self.subtitle(album)), Not reachable, \(place)"
            : "\(album.title), \(Self.subtitle(album)), \(place)"
    }

    /// The sleeve under a point of the flow, the nearest to the eye where several overlap: an album's index, or -1 for
    /// the Recordings box.
    /// The place in the motion of the sleeve at `point`, where a riffle begins: the front sleeve's exact place, so the
    /// flow doesn't jump when the finger starts on it.
    private func pick(at point: CGPoint, layout: SleeveFlowLayout) -> Double? {
        guard let index = sleeve(at: point, layout: layout) else { return nil }
        return index == flow.front ? flow.pos + Double(flow.lead) : Double(index + flow.lead)
    }

    private func sleeve(at point: CGPoint, layout: SleeveFlowLayout) -> Int? {
        let count = albums.count
        guard count > 0 else { return nil }
        // The rail's front sleeve stands where the last drag left it.
        let layout = layout.placed(flow)
        let side = layout.side
        let origin = layout.front.origin
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        let geometry = layout.geometry
        let pos = flow.pos
        // Only the sleeves that the stage draws: a riffle draws those of its window.
        let shown = layout.shownStacks(geometry)
        let lo = max(-flow.lead, Int((pos - shown.before).rounded(.up)))
        let hi = min(count - 1, Int((pos + shown.after).rounded(.down)))
        guard lo <= hi else { return nil }
        let front = flow.front
        var best: (index: Int, z: Double)?
        for i in lo ... hi where layout.drawsInCrate(i + flow.lead, pos: pos + Double(flow.lead)) {
            let placement = geometry.place(Double(i) - pos)
            // The front sleeve's record is part of it, as in the grid. The box has no record.
            let reach = i == front && i >= 0 && layout.showsRecord ? side * (1 + SongsSleeveLayout.pulledPeek) : side
            guard SleeveFlowGeometry.contains(local, placement.transform, width: reach, height: side) else { continue }
            if best == nil || placement.zIndex > best!.z { best = (i, placement.zIndex) }
        }
        return best?.index
    }

    private func tap(at point: CGPoint, layout: SleeveFlowLayout) {
        // The back's list plays its own songs.
        if flow.flippedID != nil, layout.placed(flow).front.contains(point) { return }
        // With the search bar open, a tap on the sleeves only closes it.
        if state.searching, rail == nil {
            flow.settle()
            return state.closeSearch()
        }
        guard !flow.caught, let index = sleeve(at: point, layout: layout) else { return flow.settle() }
        if index != flow.front { return flow.goTo(index) }
        flow.settle()
        guard abs(flow.pos - Double(index)) < 0.12 else { return }
        if index < 0 { openRecordings() } else { state.playAlbum(albums[index], row: Self.rowID) }
    }

    /// The recording screen turned over to its list of recordings. The box never starts a recording.
    private func openRecordings() {
        Haptics.tap()
        model.openRecordingScreen(onList: true)
    }

    private func longPress(at point: CGPoint, layout: SleeveFlowLayout) {
        if flow.flippedID != nil, layout.placed(flow).front.contains(point) { return }
        flow.settle()
        // The Recordings box has no songs to open.
        guard !state.searching || rail != nil, let index = sleeve(at: point, layout: layout), index == flow.front, index >= 0 else { return }
        // The rail opens the album's songs on the songs face.
        if rail != nil {
            state.closeSearch()
            if state.expandedAlbumID != albums[index].id { state.toggleAlbum(albums[index].id, row: Self.rowID) }
            turnPage(.down)
            return
        }
        state.toggleAlbum(albums[index].id, row: Self.rowID)
    }
}

/// The sleeves near the front, drawn on every frame of a riffle with transforms, opacity and order only.
private struct SleeveFlowStage: View {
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
    /// The picture of the Recordings box, which stands before the first album while it is there.
    let boxImage: UIImage?
    /// In the column of an upright iPad window: the stacks blur more the nearer they come to the ends of the screen
    /// (SleeveFlowFocus).
    var focus = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = layout.placed(flow)
        Group {
            if focus {
                focused(layout)
            } else {
                sleeves(layout: layout, record: true)
                    .offset(x: layout.front.minX, y: layout.front.minY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The first place before the albums that the stage draws, where the Recordings box stands at -1, and the albums.
    private func shownRange(_ layout: SleeveFlowLayout) -> (first: Int, lo: Int, hi: Int) {
        let pos = flow.pos
        let shown = layout.shownStacks(layout.geometry)
        let first = Int((pos - shown.before).rounded(.up))
        return (first, max(0, first), min(albums.count - 1, Int((pos + shown.after).rounded(.down))))
    }

    /// The sharp sleeves near the front, under the levels of blur toward the ends of the screen. Each level draws the
    /// page's colour under its sleeves, since it hides the levels under it where it shows fully. It draws only the
    /// heights where it shows, above the front sleeve and below it, and only the sleeves that reach them.
    private func focused(_ layout: SleeveFlowLayout) -> some View {
        let focus = SleeveFlowFocus(layout: layout)
        let size = layout.size, side = layout.side
        let geometry = layout.geometry
        let (first, lo, hi) = shownRange(layout)
        let shows = (0 ... SleeveFlowFocus.radii.count).map(focus.shows)
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: side, y: 0), CGPoint(x: side, y: side), CGPoint(x: 0, y: side)]
        var parts = shows.map { Array(repeating: Set<Int>(), count: $0.count) }
        let lead = Double(flow.lead)
        let indices = ((boxImage != nil && first <= -1 ? [-1] : []) + (lo <= hi ? Array(lo ... hi) : []))
            .filter { layout.drawsInCrate($0 + flow.lead, pos: flow.pos + lead) }
        for index in indices {
            let m = geometry.place(Double(index) - flow.pos).transform
            let ys = corners.map { SleeveFlowGeometry.project($0, m).y + layout.front.minY }
            let reach = (ys.min() ?? 0) ... (ys.max() ?? 0)
            for (level, ranges) in shows.enumerated() {
                for (part, range) in ranges.enumerated() where range.overlaps(reach) { parts[level][part].insert(index) }
            }
        }
        let blurred = parts.indices.dropFirst().filter { parts[$0].contains { !$0.isEmpty } }
        return ZStack(alignment: .topLeading) {
            sleeves(layout: layout, only: parts[0][0])
                .offset(x: layout.front.minX, y: layout.front.minY)
            ForEach(blurred, id: \.self) { level in
                ZStack(alignment: .topLeading) {
                    ForEach(parts[level].indices, id: \.self) { part in
                        if !parts[level][part].isEmpty {
                            blurredPart(layout, level: level, heights: shows[level][part], only: parts[level][part])
                        }
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .mask { focus.mask(level) }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// The sleeves in `only` over the page's colour, blurred for `level`, between `heights` of the flow. They are drawn
    /// past those heights and past the sides of the flow by twice the blur, where the blur turns transparent toward the
    /// edges of what it draws, and the level's mask cuts them back.
    private func blurredPart(_ layout: SleeveFlowLayout, level: Int, heights: ClosedRange<CGFloat>, only: Set<Int>) -> some View {
        let radius = SleeveFlowFocus.radii[level - 1]
        let pad = (radius * 2).rounded(.up)
        let top = max(heights.lowerBound, 0).rounded(.down) - pad
        let bottom = min(heights.upperBound, layout.size.height).rounded(.up) + pad
        return ZStack(alignment: .topLeading) {
            Theme.background
            sleeves(layout: layout, only: only)
                .offset(x: pad + layout.front.minX, y: layout.front.minY - top)
        }
        .frame(width: layout.size.width + 2 * pad, height: max(bottom - top, 2 * pad), alignment: .topLeading)
        .saturation(1 + SleeveFlowFocus.saturation * Double(level) / Double(SleeveFlowFocus.radii.count))
        .blur(radius: radius)
        .offset(x: -pad, y: top)
    }

    /// The sleeves, laid out on the front sleeve's square: all of them, or `only` those, by their place, where the
    /// Recordings box is -1. The record beside the front sleeve shows with `record`.
    private func sleeves(layout: SleeveFlowLayout, only: Set<Int>? = nil, record: Bool = false) -> some View {
        let pos = flow.pos
        let count = albums.count
        let side = layout.side
        let geometry = layout.geometry
        let (first, lo, hi) = shownRange(layout)
        let lead = Double(flow.lead)
        let drawn: [(album: Album, d: Double)] = lo <= hi
            ? (lo ... hi).compactMap { i in
                only?.contains(i) ?? layout.drawsInCrate(i + flow.lead, pos: pos + lead) ? (albums[i], Double(i) - pos) : nil
            }
            : []
        let box = boxImage.flatMap { image in first <= -1 && only?.contains(-1) ?? true ? image : nil }
        // Read only while a cover turns, so a riffle doesn't redraw for it.
        let turn = flippedID == nil ? 0 : flow.turn
        let radians = turn * .pi / 180
        let stacks = layout.revealedStacks
        return ZStack {
            // The box at -1, as a sleeve of its own without a record, a sheen or wear.
            if let box {
                let placement = geometry.place(-1 - pos)
                SleeveFlowBoxFace(image: box, side: side, radius: layout.radius)
                    .equatable()
                    .overlay { RoundedRectangle(cornerRadius: layout.radius, style: .continuous).fill(.black.opacity(placement.shade)) }
                    .projectionEffect(ProjectionTransform(placement.transform))
                    .opacity(placement.opacity)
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
                            SleeveSheen(song: album.coverSong, shape: sheen, side: side, radius: layout.radius, offset: d,
                                        vertical: layout.vertical)
                                .opacity(album.id == waitingID ? SongsRow.waitingOpacity : 1)
                        }
                    }
                    .overlay { RoundedRectangle(cornerRadius: layout.radius, style: .continuous).fill(.black.opacity(placement.shade + shade)) }
                    .projectionEffect(ProjectionTransform(turned && !reduceMotion
                            ? CATransform3DConcat(geometry.turn(turn), placement.transform) : placement.transform))
                    .opacity(placement.opacity * face * stack)
                    .zIndex(placement.zIndex)
            }
            // None while the Recordings box is in front, which holds no record. With the front sleeve, never blurred.
            if record, layout.showsRecord, lo <= hi, pos.rounded() >= 0 {
                let front = min(max(Int(pos.rounded()), 0), count - 1)
                let placement = geometry.place(Double(front) - pos)
                let album = albums[front]
                let record = side * 0.92
                let peek = album.id == expandedID || album.id == playingID ? SongsSleeveLayout.pulledPeek : SongsSleeveLayout.restingPeek
                // One record for whichever sleeve is in front, behind it, so the records don't pile up in the stacks.
                SongsRecord(song: album.coverSong, size: record, spinning: spinning && album.id == playingID, shadow: false)
                    .background { SleeveFlowShadow(width: record, height: record, circle: true, blur: side * 0.025, y: side * 0.02) }
                    .offset(x: side * (1 + peek) - record)
                    .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.2), value: peek)
                    .frame(width: side, height: side, alignment: .leading)
                    .opacity(album.id == waitingID ? SongsRow.waitingOpacity : 1)
                    .projectionEffect(ProjectionTransform(placement.transform))
                    .zIndex(placement.zIndex - 0.5)
            }
        }
        .frame(width: side, height: side)
    }
}

/// The blur of the stacks in the column of an upright iPad window. The sleeves stay sharp for a third of the way from
/// the front sleeve to each end of the screen, and the blur then grows with the square of the distance, to its largest
/// at the end. SwiftUI's blur has one radius for a whole view, so the stage draws the stacks again in levels, each one
/// blurred twice as much as the one under it and fading in over it along the flow.
struct SleeveFlowFocus {
    /// The blur of each level, in points. The last one covers the very ends of the screen.
    static let radii: [CGFloat] = [1.5, 3, 6, 12, 24]
    /// How much more colourful the last level shows, 0.3 for 30%, so the blurred covers don't turn grey.
    static let saturation = 0.3
    /// The share of the way to each end of the screen that stays sharp.
    static let sharp: CGFloat = 1.0 / 3

    /// The edges of the front sleeve along the flow, and the height of the flow.
    let top: CGFloat
    let bottom: CGFloat
    let height: CGFloat

    init(layout: SleeveFlowLayout) {
        top = layout.front.minY
        bottom = layout.front.maxY
        height = layout.size.height
    }

    /// Where `level` hides the levels under it, as a share of the blurred part of the way, from 0 where the sharp
    /// sleeves end to 1 at the end of the screen. Nothing hides the last level.
    static func full(_ level: Int) -> CGFloat? {
        guard level > 0 else { return 0 }
        guard level <= radii.count else { return nil }
        return (radii[level - 1] / radii[radii.count - 1]).squareRoot()
    }

    /// The height at the share `t` of the blurred part of the way, above the front sleeve and below it.
    func above(_ t: CGFloat) -> CGFloat { top * (1 - Self.sharp) * (1 - t) }
    func below(_ t: CGFloat) -> CGFloat { bottom + (height - bottom) * (Self.sharp + (1 - Self.sharp) * t) }

    /// The heights where `level` shows: from where the level over it hides it to where it starts to fade in, above
    /// and below the front sleeve, widened by the reach of its blur. The sharp sleeves show in the middle.
    func shows(_ level: Int) -> [ClosedRange<CGFloat>] {
        guard level > 0, let inner = Self.full(level - 1) else {
            let t = Self.full(1) ?? 1
            return [above(t) ... below(t)]
        }
        let reach = 2 * Self.radii[level - 1]
        let outer = Self.full(level + 1)
        let high = outer.map(above) ?? -.infinity, low = outer.map(below) ?? .infinity
        return [(high - reach) ... (above(inner) + reach), (below(inner) - reach) ... (low + reach)]
    }

    /// Where `level` covers the levels under it: wholly past the height where it is full, fading out toward the front
    /// sleeve over the way from the level under it, on an eased curve.
    func mask(_ level: Int) -> LinearGradient {
        let inner = Self.full(level - 1) ?? 0, outer = Self.full(level) ?? 1
        let h = max(height, 1), steps = 4
        var stops: [Gradient.Stop] = [.init(color: .black, location: 0)]
        for i in 0 ... steps {
            let s = CGFloat(i) / CGFloat(steps)
            stops.append(.init(color: .black.opacity(1 - Self.ease(s)), location: above(outer + (inner - outer) * s) / h))
        }
        for i in 0 ... steps {
            let s = CGFloat(i) / CGFloat(steps)
            stops.append(.init(color: .black.opacity(Self.ease(s)), location: below(inner + (outer - inner) * s) / h))
        }
        stops.append(.init(color: .black, location: 1))
        var last: CGFloat = 0
        for i in stops.indices {
            last = min(max(stops[i].location, last), 1)
            stops[i].location = last
        }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }

    private static func ease(_ s: CGFloat) -> Double { Double(s * s * (3 - 2 * s)) }
}

/// A blur where the stacks reach the edges of the screen: behind the status bar and under the record and the glass
/// button in portrait, and at both sides in a row. The sleeves that reach those edges are drawn a second time, over
/// the page's colour, through a shader (SleeveFlowEdges.metal) that blurs them more toward the edge and adds grain and
/// a faint tint. A material washed the covers out with its own tint and showed steps in its fade, and SwiftUI has no
/// progressive blur outside a scroll view. The copy leaves out the sleeves near the front, which never reach the
/// edges, and the stage keeps them, so a flipped sleeve or a scroll view on it never ends up inside the shader.
private struct SleeveFlowEdges: View {
    let albums: [Album]
    let flow: SleeveFlowModel
    let layout: SleeveFlowLayout
    let screenInsets: EdgeInsets
    /// The picture of the Recordings box before the first album, which reaches the edge too once the flow is far from it.
    let boxImage: UIImage?
    @Environment(\.displayScale) private var scale

    /// At the screen's edge: the blur's radius, how much larger and more colourful the sleeves show, how much of the
    /// page's colour covers them, and how strong the grain is. The tint is stronger behind the status bar, which has
    /// nothing else to keep it readable over the covers.
    static let radius: CGFloat = 26
    static let zoom = 0.35
    static let saturation = 0.35
    static let tint = (start: 0.12, end: 0.03)
    static let grain = 0.09

    /// The depth of the top, bottom, leading and trailing bands, in points.
    private var bands: (top: CGFloat, bottom: CGFloat, leading: CGFloat, trailing: CGFloat) {
        let insets = screenInsets
        let band = SleeveFlowLayout.edgeBand
        return layout.vertical ? (insets.top + band, insets.bottom + SongsMiniPlayer.room + band, 0, 0)
            : (0, 0, max(insets.leading, 16) + 28, max(insets.trailing, 16) + 28)
    }

    var body: some View {
        let pos = flow.pos
        let count = albums.count
        // Where the front sleeve moves with the finger, the stacks move with it.
        let layout = layout.placed(flow)
        let side = layout.side
        let geometry = layout.geometry
        // Two sleeves past the stage's last ones, which reach past the screen's edge, so covers rather than the page
        // fill the edge where the stage fades its last sleeves out.
        let shown = layout.shownStacks(geometry)
        let first = Int((pos - shown.before - 2).rounded(.up))
        let lo = max(0, first)
        let hi = min(count - 1, Int((pos + shown.after + 2).rounded(.down)))
        let bands = bands
        let edging: [(album: Album, placement: SleeveFlowGeometry.Placement, d: Double)] = lo <= hi
            ? (lo ... hi).compactMap { i in
                guard layout.drawsInCrate(i + flow.lead, pos: pos + Double(flow.lead)) else { return nil }
                let placement = geometry.place(Double(i) - pos)
                return reaches(placement.transform, bands, layout) ? (albums[i], placement, Double(i) - pos) : nil
            }
            : []
        let boxPlacement: SleeveFlowGeometry.Placement? = boxImage != nil && first <= -1
            ? Optional(geometry.place(-1 - pos)).flatMap { reaches($0.transform, bands, layout) ? $0 : nil }
            : nil
        ZStack(alignment: .topLeading) {
            // The page under the copy, so the shader blurs the gaps between the stacks into the page's colour.
            Theme.background
            ZStack {
                if let boxImage, let placement = boxPlacement {
                    SleeveFlowBoxFace(image: boxImage, side: side, radius: layout.radius, shadow: false)
                        .overlay { RoundedRectangle(cornerRadius: layout.radius, style: .continuous).fill(.black.opacity(placement.shade)) }
                        .projectionEffect(ProjectionTransform(placement.transform))
                        .zIndex(placement.zIndex)
                }
                ForEach(edging, id: \.album.id) { album, placement, d in
                    let wear = SleeveWear.of(album: album.id)
                    SongsCover(song: album.coverSong, size: side, radius: layout.radius, wear: wear, sharp: abs(d) < 0.5)
                        .overlay {
                            if let sheen = wear.sheen {
                                SleeveSheen(song: album.coverSong, shape: sheen, side: side, radius: layout.radius, offset: d,
                                            vertical: layout.vertical)
                            }
                        }
                        .overlay { RoundedRectangle(cornerRadius: layout.radius, style: .continuous).fill(.black.opacity(placement.shade)) }
                        .projectionEffect(ProjectionTransform(placement.transform))
                        .zIndex(placement.zIndex)
                }
            }
            .frame(width: side, height: side)
            .offset(x: layout.front.minX, y: layout.front.minY)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .layerEffect(ShaderLibrary.sleeveEdges(.float2(layout.size),
                                               .float4(Float(bands.top), Float(bands.bottom), Float(bands.leading), Float(bands.trailing)),
                                               .float(Self.radius), .float(Self.zoom), .float(Self.saturation),
                                               .float(scale), .color(Theme.background),
                                               .float2(Float(Self.tint.start), Float(Self.tint.end)), .float(Self.grain)),
                     // Every sample is held inside the view, which needs no room around it. Room around it also left
                     // the top rows of the layer empty.
                     maxSampleOffset: .zero)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Whether a sleeve placed by `m` reaches into one of the bands.
    private func reaches(_ m: CATransform3D, _ bands: (top: CGFloat, bottom: CGFloat, leading: CGFloat, trailing: CGFloat),
                         _ layout: SleeveFlowLayout) -> Bool {
        let side = layout.side, origin = layout.front.origin, size = layout.size
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: side, y: 0), CGPoint(x: side, y: side), CGPoint(x: 0, y: side)]
        for corner in corners {
            let p = SleeveFlowGeometry.project(corner, m)
            let x = p.x + origin.x, y = p.y + origin.y
            if y < bands.top || y > size.height - bands.bottom || x < bands.leading || x > size.width - bands.trailing { return true }
        }
        return false
    }
}

/// The title and artist of the album in front, floating over its sleeve at a depth of their own: while the flow
/// moves they slide further than the sleeves, the old title fading out as the next one fades in, and they settle
/// with the flow. A change of side slides them across. With Reduce Motion they only fade.
private struct SleeveFlowCaption: View {
    let albums: [Album]
    let flow: SleeveFlowModel
    let layout: SleeveFlowLayout
    let waitingID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let textSide: SleeveFlowTextSide = layout.vertical ? flow.textSide : .below
        let slide = textSide == .below || reduceMotion ? 0 : layout.side * 0.22
        ZStack(alignment: .topLeading) {
            titles(textSide)
                .id(textSide)
                .transition(.opacity.combined(with: .offset(x: textSide == .left ? slide : -slide)))
        }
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
        SleeveFlowTitle(title: album.title, subtitle: SongsSleeveFlow.subtitle(album), textSide: textSide,
                        width: rect.width, height: rect.height, waiting: album.id == waitingID)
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
        VStack(alignment: alignment, spacing: below ? 1 : 3) {
            // The album's name is set in the plain system face, at its heaviest weight and semi-condensed, like the type on a sleeve.
            let name = Text(title)
                .font(.system(size: below ? 26 : 34, weight: .black).width(Self.semiCondensed))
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
                    .font(artist.font(below ? 17 : 20))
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
        .opacity(waiting ? SongsRow.waitingOpacity : 1)
    }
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
        guard SongsTestProbe.enabled,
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

/// The flow as one VoiceOver element: swipes up and down step through the albums, and its actions are the ones that
/// a tap, a long press and the grid's sleeves give. A swipe back from the first album reaches the Recordings box, whose
/// action opens Recordings.
private struct SleeveFlowVoiceOver: ViewModifier {
    let front: Album?
    let value: String
    let flow: SleeveFlowModel
    let state: SongsState
    let rowID: String
    /// The Recordings box is in front.
    let box: Bool
    let openRecordings: () -> Void

    func body(content: Content) -> some View {
        let songs: LocalizedStringKey = front?.id == state.expandedAlbumID ? "Close songs" : "Songs"
        let turn: LocalizedStringKey = flow.flippedID == nil ? "Tracks" : "Cover"
        // One chain of modifiers for the albums and the box, with the actions picked inside it. Two chains would make
        // SwiftUI build the whole flow again whenever the box comes to the front, and its covers load again.
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Albums")
            .accessibilityValue(value)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: flow.jump(to: flow.front + 1)
                case .decrement: flow.jump(to: flow.front - 1)
                @unknown default: break
                }
            }
            .accessibilityAction { if box { openRecordings() } else { play() } }
            .accessibilityActions {
                if box {
                    Button("Recordings") { openRecordings() }
                } else {
                    Button("Play") { play() }
                    Button("Shuffle") { if let front { state.shuffleAlbum(front) } }
                    Button(songs) { if let front { state.toggleAlbum(front.id, row: rowID) } }
                    // The swipe across the front cover, which turns it over to its songs, and back to the cover. Its
                    // songs come after the flow while they show.
                    Button(turn) {
                        if flow.flippedID == nil { flow.showBack(true, id: front?.id) } else { flow.showBack(false, id: nil) }
                    }
                    Button("Queue") { if let front { state.queueAlbum(front) } }
                    // The same as the grid's sleeves. The album's sheet has them in its More menu too.
                    Button(front.map(state.library.isHidden) == true ? "Unhide album" : "Hide album") {
                        if let front { state.toggleHidden(front) }
                    }
                    Button("Delete album") { deleteAlbum() }
                }
            }
    }

    private func play() {
        if let front { state.playAlbum(front, row: rowID) }
    }

    private func deleteAlbum() {
        guard let front else { return }
        state.askDelete(front.songs, name: front.title, from: .album(front.id))
    }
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
        a.album.id == b.album.id && a.album.coverSong?.id == b.album.coverSong?.id && a.side == b.side && a.radius == b.radius
            && a.wear == b.wear && a.open == b.open && a.waiting == b.waiting
    }

    var body: some View {
        ZStack {
            SleeveFlowShadow(width: side, height: side, corner: radius, blur: side * 0.035, y: side * 0.025)
            SongsSleeve(song: album.coverSong, side: side, open: open, shadow: false, radius: radius, wear: wear)
                .overlay {
                    // Faded toward the page like a dimmed sleeve of the grid, without showing the sleeves behind it.
                    if waiting { Theme.background.opacity(1 - SongsRow.waitingOpacity) }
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

    @MainActor private static func image(width: CGFloat, height: CGFloat, corner: CGFloat, circle: Bool, blur: CGFloat, y: CGFloat,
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

// MARK: Gesture

/// UIKit's pan over the whole flow, which riffles for a drag along it and turns the front cover over for a drag across
/// it. It waits for the swipes from the edges of the screen, which turn the page to the record, and stays off while the
/// glass controls or the search bar are open.
///
/// Where the finger touches down decides the rest: a drag along the flow riffles unless it starts on the back of a
/// turned cover, whose list scrolls instead. A drag across starts a turn on the front cover, or on the heading of the
/// back, and does nothing elsewhere, so the songs on the back keep their swipe buttons.
private struct SleeveFlowGesture: UIGestureRecognizerRepresentable {
    let layout: SleeveFlowLayout
    let flow: SleeveFlowModel
    let reduceMotion: Bool
    let enabled: () -> Bool
    /// What a touch that starts at a point of the flow can do.
    let zone: (CGPoint) -> SleeveFlowZone
    /// The place in the motion of the sleeve at a point, where a riffle begins.
    let pick: (CGPoint) -> Double?
    /// The album in front, which a turn starts on.
    let frontID: () -> String?
    /// A point of the flow, in its own coordinates.
    let tap: (CGPoint) -> Void
    let longPress: (CGPoint) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator(converter: converter) }

    func makeUIGestureRecognizer(context: Context) -> SleeveFlowRecognizer {
        let recognizer = SleeveFlowRecognizer()
        recognizer.delegate = context.coordinator
        recognizer.maximumNumberOfTouches = 1
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: SleeveFlowRecognizer, context: Context) {
        let coordinator = context.coordinator
        coordinator.vertical = layout.vertical
        coordinator.enabled = enabled
        coordinator.reduceMotion = reduceMotion
        coordinator.zone = zone
        recognizer.onDown = { [flow, layout, zone] time, point in
            // A touch on the back of a turned cover belongs to its list, and the flow stays as it is.
            switch zone(coordinator.converter.convert(globalPoint: point)) {
            case .back, .backHeading: return
            case .front, .outside: flow.touchDown(at: time, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
            }
        }
        recognizer.onTap = { [tap] point in tap(coordinator.converter.convert(globalPoint: point)) }
        recognizer.onLongPress = { [longPress] point in longPress(coordinator.converter.convert(globalPoint: point)) }
        recognizer.onFinish = { [flow] in flow.settle() }
    }

    func handleUIGestureRecognizerAction(_ recognizer: SleeveFlowRecognizer, context: Context) {
        let coordinator = context.coordinator
        let vertical = coordinator.vertical
        let translation = recognizer.translation(in: recognizer.view)
        if coordinator.turning { return turn(recognizer, coordinator, translation: translation) }
        let along = vertical ? translation.y : translation.x
        switch recognizer.state {
        case .began:
            // The pan starts once the finger has moved a little, which isn't applied, so the flow doesn't jump.
            coordinator.along = along
            if layout.riffles {
                // The finger thumbs through the sleeves as through records in a crate, from the sleeve it touched: the
                // later albums stand below, and the sleeve at each height comes to the front under the finger.
                let crate = layout.crate(for: flow)
                let start = coordinator.converter.convert(globalPoint: recognizer.startPoint)
                flow.beginRiffle(at: start.y, place: pick(start) ?? crate.index(atY: start.y), crate: crate)
                flow.moveRiffle(to: fingerY(recognizer, coordinator))
            } else {
                let moved = recognizer.moved
                flow.start(after: Double(vertical ? moved.y : moved.x), at: recognizer.touchTime)
            }
        case .changed:
            let delta = along - coordinator.along
            coordinator.along = along
            if layout.riffles {
                flow.moveRiffle(to: fingerY(recognizer, coordinator))
            } else {
                // A finger that moves up or left brings the next albums to the front.
                flow.drag(-Double(delta), at: recognizer.touchTime)
            }
            noteSide(recognizer, coordinator)
        case .ended:
            // In a riffle the sleeve under the finger stays in front when it lifts, as a record does when the hand stops
            // in a crate, rather than the flow coasting on past it.
            if layout.riffles { flow.endRiffle() } else { flow.release(at: recognizer.touchTime) }
            noteSide(recognizer, coordinator)
        case .cancelled, .failed:
            flow.endRiffle()
            flow.settle()
        default:
            break
        }
    }

    /// A drag across the cover turns it: across the column's cover from left to right, or up the row's cover, as the
    /// riffle there takes the drags from side to side. The share of the cover's side that the finger moved sets the turn.
    private func turn(_ recognizer: SleeveFlowRecognizer, _ coordinator: Coordinator, translation: CGPoint) {
        let across = coordinator.vertical ? translation.x : -translation.y
        switch recognizer.state {
        case .began:
            // As with the riffle, the first few points aren't applied, so the cover doesn't jump.
            coordinator.across = across
            guard let id = flow.flippedID ?? frontID() else { return }
            flow.settle()
            flow.beginFlip(id: id, at: recognizer.touchTime)
        case .changed:
            flow.dragFlip(Double((across - coordinator.across) / max(layout.side, 1)), at: recognizer.touchTime)
        case .ended:
            flow.releaseFlip(at: recognizer.touchTime)
        case .cancelled, .failed:
            flow.releaseFlip()
        default:
            break
        }
    }

    /// The title goes to the part of the sleeve away from where the finger has mostly been during this drag.
    private func noteSide(_ recognizer: SleeveFlowRecognizer, _ coordinator: Coordinator) {
        guard coordinator.vertical, let x = recognizer.averageX else { return }
        if layout.rail || layout.column {
            // Taken across the rail or the column, since it stands at one side of the screen, where every finger would
            // be on the same half of it. The title keeps clear of the finger.
            let local = coordinator.converter.convert(globalPoint: CGPoint(x: x, y: 0)).x
            return flow.noteDrag(averageX: Double(local), width: Double(layout.size.width), reduceMotion: coordinator.reduceMotion)
        }
        guard let width = recognizer.view?.window?.bounds.width else { return }
        flow.noteDrag(averageX: Double(x), width: Double(width), reduceMotion: coordinator.reduceMotion)
    }

    /// Where the finger is along the flow, in its own coordinates.
    private func fingerY(_ recognizer: SleeveFlowRecognizer, _ coordinator: Coordinator) -> CGFloat {
        coordinator.converter.convert(globalPoint: recognizer.location(in: nil)).y
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let converter: CoordinateSpaceConverter
        var vertical = true
        var reduceMotion = false
        var enabled: () -> Bool = { true }
        var zone: (CGPoint) -> SleeveFlowZone = { _ in .outside }
        var along: CGFloat = 0
        var across: CGFloat = 0
        /// This drag turns the cover rather than riffling.
        var turning = false

        init(converter: CoordinateSpaceConverter) {
            self.converter = converter
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? SleeveFlowRecognizer else { return true }
            turning = false
            guard enabled() else { return false }
            let t = pan.moved
            let along = vertical ? abs(t.y) > abs(t.x) : abs(t.x) > abs(t.y)
            switch zone(converter.convert(globalPoint: pan.startPoint)) {
            case .back:
                return false
            case .backHeading:
                turning = !along
                return turning
            case .front:
                turning = !along
                return true
            case .outside:
                return along
            }
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            other is UIScreenEdgePanGestureRecognizer
        }
    }
}

/// A pan that also says when a finger touches down, taps, long presses and lets go, with the time of each touch, so
/// the flow can stop under the finger and measure its speed, and where the touches of a drag lie on average.
final class SleeveFlowRecognizer: UIPanGestureRecognizer {
    /// The time of the touch and where it touched down in the window.
    var onDown: ((TimeInterval, CGPoint) -> Void)?
    /// A point in the window.
    var onTap: ((CGPoint) -> Void)?
    var onLongPress: ((CGPoint) -> Void)?
    /// After every touch, whatever it turned out to be.
    var onFinish: (() -> Void)?
    /// The time of the last touch event, in the same clock as `CACurrentMediaTime()`.
    private(set) var touchTime: TimeInterval = 0

    static let longPressDuration: TimeInterval = 0.45
    static let slop: CGFloat = 10

    /// How far the finger is from where it touched down, in the window. UIKit leaves the first few points out of a
    /// pan's translation, so the translation can still be zero when the pan asks whether to begin.
    private(set) var moved: CGPoint = .zero
    /// The average horizontal place of the touch events since the finger touched down, in the window.
    var averageX: CGFloat? { touches > 0 ? sumX / CGFloat(touches) : nil }

    /// Where the finger touched down, in the window.
    var startPoint: CGPoint { start }

    private var start: CGPoint = .zero
    private var travelled: CGFloat = 0
    private var pressed = false
    private var pressTimer: Timer?
    private var sumX: CGFloat = 0
    private var touches = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let touch = touches.first, (event.allTouches?.count ?? 1) == 1 else { return }
        start = touch.location(in: nil)
        moved = .zero
        travelled = 0
        pressed = false
        sumX = start.x
        self.touches = 1
        touchTime = touch.timestamp
        onDown?(touch.timestamp, start)
        pressTimer?.invalidate()
        pressTimer = Timer.scheduledTimer(withTimeInterval: Self.longPressDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.pressedLong() }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first {
            touchTime = touch.timestamp
            let p = touch.location(in: nil)
            moved = CGPoint(x: p.x - start.x, y: p.y - start.y)
            travelled = max(travelled, hypot(moved.x, moved.y))
            sumX += p.x
            self.touches += 1
            if travelled > Self.slop { cancelPress() }
        }
        super.touchesMoved(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        cancelPress()
        if let touch = touches.first {
            touchTime = touch.timestamp
            if state == .possible, !pressed, travelled <= Self.slop { onTap?(touch.location(in: nil)) }
        }
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        cancelPress()
        super.touchesCancelled(touches, with: event)
    }

    override func reset() {
        super.reset()
        cancelPress()
        onFinish?()
    }

    private func pressedLong() {
        pressTimer = nil
        guard state == .possible, travelled <= Self.slop, numberOfTouches > 0 else { return }
        pressed = true
        onLongPress?(location(in: nil))
        // The finger stays down after a long press, and moving it then does nothing until it lifts.
        state = .failed
    }

    private func cancelPress() {
        pressTimer?.invalidate()
        pressTimer = nil
    }
}
