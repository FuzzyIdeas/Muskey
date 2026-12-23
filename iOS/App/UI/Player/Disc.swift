import SwiftUI

/// The disc: the circle of fifths with the record inside it, or the lyrics over the whole circle with the ring hidden,
/// over the glow of the cover's colours. One unit is a unit of the web remote's 306-wide drawing of the ring.
struct Disc: View {
    /// The record's size against the disc's.
    static let record: CGFloat = 0.68

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let ui: PlayerUI
    let size: CGFloat
    /// The room of the lyrics where they are taller than the disc (`tallLyrics`). They come down onto the disc over it.
    var tall: CGSize?
    /// In a wide window the lyrics can show beside the disc (PadSideStage, PadRail), and the record stays on it.
    @Environment(\.padPlayer) private var pad

    var body: some View {
        let lyrics = PadPlayer.lyricsOnDisc(model.discFace, pad: pad)
        let pull = ui.pull
        let peeking = pull.held && pull.peeks
        // While a finger slides the record down, the ring starts to step aside as it does for the lyrics.
        let ringAside = lyrics ? 1 : pull.ringFade
        let room = (lyrics ? tall : nil) ?? CGSize(width: size, height: size)
        ZStack {
            Glow(colors: ui.glow, size: size)
            ZStack {
                // The lyrics lie on a plane above the record: they come down onto the disc from above, larger and out
                // of focus, while the record sinks back a little, and they go back up the same way.
                // The record stays on the front while the disc is turned over to the tracks (DiscTracks).
                if !lyrics {
                    // After a slide down, the record carries on down the way the finger took it while it sinks back.
                    RecordView(ui: ui, size: size * Self.record)
                        .transition(.modifier(active: LowerPlane(depth: 1, drop: peeking && !reduceMotion ? size * 0.12 : 0),
                                              identity: LowerPlane(depth: 0)))
                }
                // While singing, the shift matters more than the key, so the ring steps aside and the lyrics take its
                // whole circle; Key down and Key up sit under the disc instead.
                //
                // While a finger slides the record down, these same lyrics peek in from above. They are one view from
                // the first point of the slide until they settle on the disc, so when the finger lifts past the
                // threshold they come on down from where they were, rather than starting again from the top.
                if lyrics || peeking {
                    LyricsDisc(ui: ui, room: tall ?? CGSize(width: size, height: size), tall: tall != nil)
                        .modifier(PeekFocus(stage: lyrics ? .open : pull.armed ? .firm : .faint, size: size, still: reduceMotion))
                        // The DiscFlip around the disc drops the animations of every change that comes from outside,
                        // so the step at the threshold and the spring back are animated here, each by the change
                        // that starts it.
                        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.25, bounce: 0.15), value: pull.armed)
                        .modifier(PeekPlane(lift: lyrics ? 0 : pull.lift, opacity: lyrics ? 1 : pull.toThreshold, size: size,
                                            still: reduceMotion))
                        .animation(LyricsPull.back, value: pull.releases)
                        .allowsHitTesting(lyrics)
                        .accessibilityHidden(!lyrics)
                        .transition(.modifier(active: HigherPlane(lift: 1, size: size), identity: HigherPlane(lift: 0, size: size)))
                }
            }
            .frame(width: room.width, height: room.height)
            // A record that a finger slides sideways or down, or that flies off after a skip, passes over the ring
            // rather than under its keys.
            .zIndex(ui.flight == nil && !ui.recordRaised ? 0 : 1)
            KeyRing(ui: ui, size: size)
                .scaleEffect(1 + 0.08 * (reduceMotion && !lyrics ? 0 : ringAside))
                .opacity(1 - ringAside)
                .animation(LyricsPull.back, value: pull.releases)
                .allowsHitTesting(!lyrics)
                .accessibilityHidden(lyrics)
        }
        .frame(width: room.width, height: room.height)
        // Slow enough to see the lyrics come down and settle.
        .animation(.spring(duration: 0.45, bounce: 0), value: model.discFace)
        // The pinch is caught on the whole disc, so fingers anywhere on it count.
        .simultaneousGesture(
            MagnifyGesture(minimumScaleDelta: 0.04)
                .onChanged { ui.pinchChanged($0.magnification) }
                .onEnded { ui.pinchEnded($0.magnification, velocity: $0.velocity) },
            isEnabled: lyrics
        )
        .modifier(DiscTracks(ui: ui, size: size))
        .scratchHole(round: model.discFace == .record)
    }
}

/// The lyrics come down onto the disc from above, larger and out of focus, as if from a higher plane, and go back up
/// and away when the record returns.
private struct HigherPlane: ViewModifier {
    /// 0 on the disc, 1 up and away.
    let lift: CGFloat
    let size: CGFloat

    /// How much larger the lyrics are, and how far above the disc they are, against its size, up and away.
    static let grow: CGFloat = 0.45
    static let rise: CGFloat = 0.4

    func body(content: Content) -> some View {
        content
            .scaleEffect(1 + Self.grow * lift)
            .blur(radius: 16 * lift)
            .offset(y: -size * Self.rise * lift)
            .opacity(1 - lift)
    }
}

/// The lyrics peeking in while a finger slides the record down: as high and as large as `HigherPlane` draws them at
/// the same lift, and fading in from nothing at the start of the slide. Their focus is `PeekFocus`, which changes at
/// the threshold rather than with the finger. With Reduce Motion they only fade in, where they will show.
private struct PeekPlane: ViewModifier {
    let lift: CGFloat
    let opacity: Double
    let size: CGFloat
    let still: Bool

    func body(content: Content) -> some View {
        content
            .scaleEffect(still ? 1 : 1 + HigherPlane.grow * lift)
            .offset(y: still ? 0 : -size * HigherPlane.rise * lift)
            .opacity(opacity)
    }
}

/// How sharp the lyrics that peek in are: faint and blurred until the finger passes the threshold, then firmer and a
/// little lower, which says that they open when the finger lifts. On the disc they are as sharp as ever.
private struct PeekFocus: ViewModifier {
    enum Stage { case faint, firm, open }
    let stage: Stage
    let size: CGFloat
    let still: Bool

    func body(content: Content) -> some View {
        let (blur, opacity, drop): (CGFloat, Double, CGFloat) = switch stage {
        case .faint: (2.5, 0.6, 0)
        case .firm: (0, 1, 0.05)
        case .open: (0, 1, 0)
        }
        content
            .blur(radius: still ? 0 : blur)
            .opacity(opacity)
            .offset(y: still ? 0 : size * drop)
    }
}

/// The record sinks back a little and fades while the lyrics come down over it, and comes forward again after them.
private struct LowerPlane: ViewModifier {
    /// 0 in place, 1 sunk back.
    let depth: CGFloat
    /// How far down the record goes as it sinks back, after a finger slid it down.
    var drop: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .scaleEffect(1 - 0.12 * depth)
            .blur(radius: 4 * depth)
            .opacity(1 - depth)
            .offset(y: drop * depth)
    }
}

/// A finger that slides the record down. The record follows it with more resistance the further it goes, and never
/// further than a limit, sinking back a little as it does when the lyrics come. On the disc the lyrics peek in from
/// above, where they come from, and the ring starts to step aside. Past `threshold` the lyrics that peek in firm up,
/// and they open when the finger lifts. Back above it, they turn faint again, and a finger that lifts there lets
/// everything spring back.
///
/// The finger's distance is all that is kept: the record, the ring and the lyrics work out their places from it with
/// transforms, so nothing is drawn again as the finger moves.
struct LyricsPull {
    /// How far the finger slid down, in points.
    var y: CGFloat = 0
    /// Past the threshold: the lyrics open when the finger lifts.
    var armed = false
    /// The lyrics peek in on the disc. Beside the record, where they show already, only the record moves.
    var peeks = false
    /// A slide down is under way, or springs back, or the lyrics it opened are still settling.
    var held = false
    /// How many slides sprang back, which starts the spring in the views and nothing else.
    var releases = 0

    /// How far a finger has to slide up or down for the slide to count when it lifts, in points, and how fast a
    /// shorter flick has to be, in points per second.
    static let threshold: CGFloat = 40
    static let flick: CGFloat = 400
    /// The spring back: quick, with a little give at the end.
    static let back = Animation.spring(duration: 0.4, bounce: 0.15)

    /// What a slide up or down on the record does when the finger lifts, from how far it went (down is positive) and
    /// how fast it went at the end: true opens the lyrics, false turns the record over to the tracks, and nil lets the
    /// record go back. A flick counts only when it goes the way the finger took the record, so a finger that brings
    /// the record back up quickly lets the lyrics go back too, rather than opening them.
    static func lifted(moved: CGFloat, speed: CGFloat) -> Bool? {
        let down = moved > 0
        let flicked = abs(speed) > flick && (speed > 0) == down
        return abs(moved) > threshold || flicked ? down : nil
    }

    /// How far towards the threshold the finger is, from 0 to 1.
    var toThreshold: CGFloat { min(1, y / Self.threshold) }
    /// How far past the threshold the finger is, from 0 towards 1, which it never reaches.
    var past: CGFloat {
        let over = max(0, y - Self.threshold)
        return over / (over + 120)
    }

    /// How far down the record is drawn: like a scroll view pulled past its end, at most `limit`.
    func offset(limit: CGFloat) -> CGFloat {
        guard limit > 0 else { return 0 }
        return limit * (1 - 1 / (1 + 0.55 * y / limit))
    }

    /// How far the record has sunk back, as `LowerPlane` draws it.
    var depth: CGFloat { peeks ? 0.3 * toThreshold + 0.2 * past : 0 }
    /// Where the lyrics that peek in are, as `HigherPlane` lifts them: 1 up and away, 0 on the disc.
    var lift: CGFloat { 1 - 0.5 * toThreshold - 0.2 * past }
    /// How far the ring has stepped aside, from 0 in place to 1 gone, as it is for the lyrics.
    var ringFade: CGFloat { peeks ? 0.35 * toThreshold + 0.25 * past : 0 }
}

/// The glow behind the disc, in the cover's colours: its most colourful tone in the middle and its average further
/// out, blurred.
private struct Glow: View {
    let colors: (vivid: Color, average: Color)?
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            if let colors {
                Circle()
                    .fill(RadialGradient(stops: [
                        .init(color: colors.average.opacity(dark ? 0.42 : 0.55), location: 0),
                        .init(color: colors.vivid.opacity(dark ? 0.44 : 0.36), location: dark ? 0.5 : 0.52),
                        .init(color: .clear, location: 1),
                    ], center: .center, startRadius: 0, endRadius: size * 0.75))
                    .blur(radius: 14)
                    .transition(.opacity)
            }
        }
        .frame(width: size * 1.5, height: size * 1.5)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
