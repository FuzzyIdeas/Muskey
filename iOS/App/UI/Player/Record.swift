import SwiftUI
import UIKit

/// The record inside the ring, with the cover as its label. It turns like a turntable while the song plays and keeps
/// its angle through a pause. Paused, the cover is dimmed and a little blurred under a white play glyph, and a finger
/// on the record dims and blurs it more.
///
/// A tap plays or pauses as soon as the finger lifts. A second tap soon after it acts as soon as it presses, by where
/// it lands: on the left half it plays the previous song, on the right half the next one, each with its glyph, and on
/// the label in the middle it starts the song over calmly. A long press shuffles the list that the song plays among and
/// plays another song, like shaking an iPod: the record wobbles under a Shuffling glyph and flies off to the first song
/// of the new order.
///
/// A slide down brings the lyrics down onto the disc and a slide up turns the disc over to the songs of the album. On
/// the way down, the record follows the finger with some resistance and the lyrics peek in from above, firmer past
/// the point where they open when the finger lifts (`LyricsPull`). The record and the title follow a finger that slides either of them sideways, smearing and fading as they near the edge
/// of the face, while the ring shrinks (`SkipDrag`). Released towards the left, they play the next song, and released
/// towards the right, the previous one. They then fly off that way, and the next song's record and title come in from
/// the other side and settle (`SkipFlight`). A skip with a double tap flies the same way.
struct RecordView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The songs face covers the player: the record stops turning until it shows again.
    @Environment(\.pageCovered) private var covered
    /// In a wide window the tracks show beside the record, which keeps turning.
    @Environment(\.padPlayer) private var pad
    let ui: PlayerUI
    let size: CGFloat
    /// The previous or next glyph that a double tap shows on its side of the record.
    @State private var skip: SkipFlash?
    /// Counts the long presses that shuffled, so each one wobbles the record and shows the Shuffling glyph again.
    @State private var shuffles = 0

    /// The longest smear on each side of the record, in points.
    private var smear: CGFloat { size * 0.4 }

    var body: some View {
        let player = model.player
        let place = model.settings.songTitle
        let onCover = place == .cover
        let label: CGFloat = size * (place == .grooves ? 0.44 : 0.54)
        let middle: CGFloat = onCover ? 0.5 : label / size
        let flight = ui.flight
        let drag = ui.drag
        let reach = ui.reach
        // Turned over to the tracks, or under the songs face, the record isn't seen, so it stops redrawing until it shows
        // again. Its angle comes from the time, so it shows where it would have turned to.
        let turning: Bool = player.isPlaying && !reduceMotion
        let animating: Bool = turning || ui.spin.backspinning(at: .now) || flight != nil || drag.back != nil
        let moving: Bool = model.discFace != .tracks && !covered && animating
        let record = TimelineView(.animation(paused: !moving)) { context in
            disc(at: context.date, place: place, label: label, flight: flight, drag: drag, reach: reach)
        }
        .frame(width: size, height: size)
        // Outside the timeline, so that a finger that slides the record down only moves what is drawn already.
        .modifier(RecordPull(ui: ui, size: size, still: reduceMotion))
        // A long press that shuffles shakes the record a little, as a hand shakes an iPod.
        .keyframeAnimator(initialValue: 0.0, trigger: shuffles) { content, angle in
            content.rotationEffect(.degrees(reduceMotion ? 0 : angle))
        } keyframes: { _ in
            CubicKeyframe(-7, duration: 0.07)
            CubicKeyframe(6, duration: 0.09)
            CubicKeyframe(-4, duration: 0.09)
            CubicKeyframe(2, duration: 0.08)
            CubicKeyframe(0, duration: 0.1)
        }
        .overlay {
            if shuffles > 0 {
                ShuffleGlyph(ui: ui, size: size)
                    .id(shuffles)
            }
        }
        .overlay {
            if let skip {
                SkipGlyph(ui: ui, forward: skip.forward, size: size)
                    .id(skip.id)
                    .offset(x: skip.forward ? size * 0.3 : -size * 0.3)
            }
        }
        .overlay { touches(middle: middle) }
        .animation(.easeOut(duration: 0.2), value: player.isPlaying)
        accessible(record, player: player)
    }

    /// The record as one button for VoiceOver, with its other gestures as actions.
    private func accessible(_ record: some View, player: Player) -> some View {
        let label: LocalizedStringKey = player.isPlaying ? "Pause" : "Play"
        let value: LocalizedStringKey = player.startingOver ? "Starting over" : (player.repeatSong ? "Repeat song" : "")
        return record
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(label)
            .accessibilityValue(value)
            .accessibilityIdentifier("record")
            .accessibilityAction { player.togglePlay() }
            .accessibilityAction(named: "From the start") { player.fromTheStart() }
            .accessibilityAction(named: "Shuffle") { shuffle() }
            .accessibilityAction(named: "Lyrics") { slide(down: true) }
            .accessibilityAction(named: "Tracks") { ui.showTracks(true, of: model) }
            .accessibilityAction(named: "Next song") { Task { await player.next() } }
            .accessibilityAction(named: "Previous song") { Task { await player.previous() } }
    }

    /// The record at one moment of its timeline: the disc or the cover, the label, the titles, the glyph and the badge of
    /// Repeat song, moved by a skip that flies or a finger that slides it. A function of its own, since inside `body` it
    /// took the compiler many seconds to check.
    @ViewBuilder
    private func disc(at date: Date, place: SongTitlePlace, label: CGFloat, flight: SkipFlight?, drag: SkipDrag,
                      reach: CGFloat) -> some View {
        let player = model.player
        let onCover = place == .cover
        // The badge of Repeat song sits at the bottom of the label, or low on the cover.
        let badgeY: CGFloat = (onCover ? size * 0.3 : label / 2) - size * 0.07
        let angle = ui.spin.angle(at: date)
        let rewinding = ui.spin.backspinning(at: date)
        let pose = flight?.pose(of: .record, at: date, distance: size * SkipFlight.recordDistance, smear: smear) ?? .rest
        // While it leaves, the record keeps the cover and the title of the song that it showed, which already
        // changed.
        let leaving = pose.leaving ? flight : nil
        let cover = leaving.map(\.cover) ?? ui.cover
        let title = leaving?.title ?? player.song?.title ?? "Nothing playing"
        let artist = leaving.map(\.artist) ?? player.song?.artist
        ZStack {
            if onCover, let cover {
                CoverDisc(image: cover, size: size)
                    .rotationEffect(.degrees(angle))
            } else {
                Vinyl(size: size)
            }
            if !onCover {
                RecordLabel(image: cover, size: label, state: labelState(rewinding: rewinding))
                    .rotationEffect(.degrees(angle))
                Circle()
                    .fill(Color(white: 0.95).shadow(.inner(color: .black.opacity(0.5), radius: 1, y: 1)))
                    .frame(width: 9, height: 9)
                    .opacity(rewinding ? 0 : 1)
            }
            Sheen()
            if onCover {
                CoverTitle(title: title, artist: artist, size: size)
                    .opacity(rewinding || ui.hot ? 0 : 1)
            }
            if place == .grooves {
                GrooveTitle(title: title, artist: artist, size: size)
            }
            glyph(label: label, onCover: onCover, rewinding: rewinding)
            if player.repeatSong {
                Image(systemName: "repeat.1")
                    .font(.system(size: size * 0.05, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: size * 0.105, height: size * 0.105)
                    .background(.black.opacity(0.5), in: .circle)
                    .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
                    .offset(y: badgeY)
                    .transition(.scale.combined(with: .opacity))
                    .accessibilityHidden(true)
            }
        }
        .frame(width: size, height: size)
        // Only what SwiftUI draws moves and flies: the touches below stay in place, and a layer effect can't draw
        // a UIKit view anyway.
        .modifier(FlightEffect(pose: pose, reach: smear))
        .modifier(FlightEffect(pose: slid(drag, at: date, reach: reach), reach: smear))
    }

    /// A long press, like shaking an iPod: the list that the song plays among is shuffled from the song that plays, and
    /// once the Shuffling glyph showed, the first song of the new order plays. The song that played stays before it,
    /// so Previous goes back to it, and the list stays hidden: a slide up shows it. Repeat song stays on the long press
    /// of Loop in the dock. A song with no list to shuffle gets a light warning and nothing else.
    private func shuffle() {
        let player = model.player
        guard player.song != nil else { return }
        guard player.reshuffle() else { return Haptics.warning() }
        Haptics.flip()
        shuffles += 1
        let shuffle = shuffles
        Task { @MainActor in
            // Long enough to read the glyph and feel the wobble before the record flies off.
            try? await Task.sleep(for: .milliseconds(450))
            guard shuffles == shuffle, player.hasNext else { return }
            Haptics.tick()
            ui.skip(forward: true, of: model)
        }
    }

    /// The record's touches, with what each of them does.
    private func touches(middle: CGFloat) -> RecordTouch {
        let player = model.player
        return RecordTouch(
            middle: middle,
            tap: {
                guard player.song != nil else { return }
                player.togglePlay()
                Haptics.tap()
            },
            doubleTap: { zone in doubleTapped(zone) },
            longPress: { shuffle() },
            slide: { down in slide(down: down) },
            pull: { dy in
                // Only where the slide down does something; on the disc, the lyrics peek in on the way.
                guard let target = ui.slideDown(of: model, pad: pad) else { return }
                ui.pullChanged(dy, peeks: target == .disc)
            },
            unslid: { ui.pullBack() },
            drag: { ui.dragChanged($0, of: model) },
            release: { _, speed in ui.dragEnded(of: model, speed: speed) },
            hot: { down in
                withAnimation(.easeOut(duration: 0.2)) { ui.hot = down }
            }
        )
    }

    /// A second tap in the same zone of the record.
    private func doubleTapped(_ zone: RecordTouch.Zone) {
        let player = model.player
        guard player.song != nil else { return }
        // A tap on the groove waits for a second tap before it plays or pauses, so a double tap there never plays or
        // pauses. A tap on the cover plays or pauses at once, which its second tap takes back.
        switch zone {
        case .middle:
            // No haptic and no countdown: the song only fades out and starts again.
            player.togglePlay()
            player.fromTheStart()
        case .top, .bottom:
            player.fromTheStart()
        case .left:
            // Previous on the first song does nothing.
            guard player.hasPrevious else { return }
            Haptics.tick()
            skip = SkipFlash(forward: false, id: (skip?.id ?? 0) + 1)
            ui.skip(forward: false, of: model)
        case .right:
            // Next on the last song does nothing.
            guard player.hasNext else { return }
            Haptics.tick()
            skip = SkipFlash(forward: true, id: (skip?.id ?? 0) + 1)
            ui.skip(forward: true, of: model)
        }
    }

    /// A slide down brings the lyrics, and a slide up turns the record over to the tracks. Upright, where the rail shows
    /// the lyrics already, a slide down does nothing more (`PlayerUI.slideDown`).
    private func slide(down: Bool) {
        guard down else {
            // A slide that went down first and then up past the start lets the record spring back as it turns over.
            ui.pullBack()
            return ui.showTracks(true, of: model)
        }
        ui.slidDown(of: model, pad: pad)
    }

    /// Where the shared slide puts the record, which the title shares (`SkipDrag`).
    private func slid(_ drag: SkipDrag, at date: Date, reach: CGFloat) -> FlightPose {
        guard drag.active else { return .rest }
        let x = drag.x(at: date)
        return SkipDrag.pose(x: x, fade: SkipDrag.fade(x: x, reach: reach), smear: smear)
    }

    private func labelState(rewinding: Bool) -> RecordLabel.State {
        if rewinding || ui.hot { return .hot }
        // From the start holds the song paused at its start for a second; the record keeps its playing look.
        return model.player.isPlaying || model.player.startingOver ? .playing : .paused
    }

    /// The white play or pause glyph: it shows while paused and under a finger. On cover, the title sits where the
    /// glyph would, so the glyph shows only under a finger.
    @ViewBuilder
    private func glyph(label: CGFloat, onCover: Bool, rewinding: Bool) -> some View {
        let playing = model.player.isPlaying || model.player.startingOver
        let shown = !rewinding && (ui.hot || (!playing && !onCover)) && model.player.song != nil
        Image(systemName: playing ? "pause.fill" : "play.fill")
            .font(.system(size: size * 0.54 * 0.36, weight: .bold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 4, y: 1)
            .offset(x: playing ? 0 : size * 0.54 * 0.36 * 0.07)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(false)
    }
}

/// Draws the record where a finger that slides it down has taken it (`LyricsPull`): lower and a little smaller where
/// the lyrics peek in, as it sinks back when they come. Past the threshold it dims, so that the lyrics peeking in over
/// it stand out, and dark lines stay readable over the dark vinyl. Only this modifier reads the slide, so the record
/// itself isn't drawn again as the finger moves. With Reduce Motion the record stays still, and the lyrics only fade
/// in.
private struct RecordPull: ViewModifier {
    let ui: PlayerUI
    let size: CGFloat
    let still: Bool

    func body(content: Content) -> some View {
        let pull = ui.pull
        let depth = still ? 0 : pull.depth
        content
            // The dimming at the threshold has an animation of its own, which the finger's next moves don't cut short.
            // It is a fade, so it stays with Reduce Motion too.
            .opacity(pull.armed && pull.peeks ? 0.6 : 1)
            .animation(still ? .easeOut(duration: 0.2) : .spring(duration: 0.25, bounce: 0.15), value: pull.armed)
            .scaleEffect(1 - 0.12 * depth)
            .offset(y: still ? 0 : pull.offset(limit: size * 0.4))
            // The DiscFlip around the disc drops the animations of changes made outside it, so the spring back is
            // started here, by the release that starts it.
            .animation(LyricsPull.back, value: pull.releases)
    }
}

/// The black vinyl with its grooves, drawn once: the grooves are circles, so they look the same at any angle.
private struct Vinyl: View {
    let size: CGFloat

    var body: some View {
        Canvas { context, box in
            let center = CGPoint(x: box.width / 2, y: box.height / 2)
            let radius = box.width / 2
            context.fill(Path(ellipseIn: CGRect(origin: .zero, size: box)), with: .color(Theme.vinyl))
            var grooves = Path()
            var r: CGFloat = 2
            while r < radius - 0.4 {
                grooves.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                r += 2.4
            }
            context.stroke(grooves, with: .color(Theme.groove), lineWidth: 0.8)
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .overlay(Circle().strokeBorder(.white.opacity(0.04), lineWidth: 2))
        .shadow(color: Theme.shadow, radius: 14, y: 10)
    }
}

/// On cover: the cover over the whole disc, dimmed under fine grooves, which turns with the record.
private struct CoverDisc: View {
    let image: UIImage
    let size: CGFloat

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .overlay {
                Canvas { context, box in
                    let center = CGPoint(x: box.width / 2, y: box.height / 2)
                    var grooves = Path()
                    var r: CGFloat = 0.6
                    while r < box.width / 2 {
                        grooves.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                        r += 2.6
                    }
                    context.stroke(grooves, with: .color(.black.opacity(0.2)), lineWidth: 1.2)
                }
            }
            .overlay(Color(red: 12 / 255, green: 9 / 255, blue: 9 / 255).opacity(0.58))
            .clipShape(.circle)
            .shadow(color: Theme.shadow, radius: 14, y: 10)
    }
}

/// The cover as the record's label, dimmed while paused and more under a finger or while the song rewinds.
private struct RecordLabel: View {
    enum State { case playing, paused, hot }
    let image: UIImage?
    let size: CGFloat
    let state: State

    var body: some View {
        let dim: Double = switch state {
        case .playing: 1
        case .paused: 0.7
        case .hot: 0.5
        }
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Theme.groove
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.3, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.3))
            }
        }
        .frame(width: size, height: size)
        .colorMultiply(Color(white: dim))
        .blur(radius: state == .hot ? 3 : state == .paused ? 0.6 : 0)
        .scaleEffect(state == .hot ? 1.08 : state == .paused ? 1.04 : 1)
        .frame(width: size, height: size)
        .clipShape(.circle)
        .background(Circle().fill(.black.opacity(0.35)).padding(-3))
        .animation(.easeOut(duration: 0.2), value: state)
    }
}

/// A light that stays still over the turning record.
private struct Sheen: View {
    var body: some View {
        Circle()
            .fill(AngularGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .clear, location: 0.06),
                .init(color: .white.opacity(0.13), location: 0.12),
                .init(color: .clear, location: 0.2),
                .init(color: .clear, location: 0.5),
                .init(color: .white.opacity(0.1), location: 0.62),
                .init(color: .clear, location: 0.7),
                .init(color: .clear, location: 1),
            ], center: .center, startAngle: .degrees(-50), endAngle: .degrees(310)))
            .allowsHitTesting(false)
    }
}

/// On cover: the title and the artist over the dimmed cover.
private struct CoverTitle: View {
    let title: String
    let artist: String?
    let size: CGFloat

    var body: some View {
        VStack(spacing: 3) {
            Text(title)
                .font(Theme.font(min(22, size * 0.08), .heavy))
                .lineLimit(3)
                .multilineTextAlignment(.center)
            if let artist, !artist.isEmpty {
                Marquee {
                    Text(artist)
                        .font(Theme.font(min(16, size * 0.06), .semibold))
                }
                .opacity(0.8)
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.45), radius: 8, y: 1)
        .padding(.horizontal, size * 0.14)
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }
}

/// Grooves: the title along the top of the grooves and the artist along the bottom, as the web remote's text paths.
private struct GrooveTitle: View {
    let title: String
    let artist: String?
    let size: CGFloat

    var body: some View {
        let fontSize = size * 0.074
        ZStack {
            ArcText(text: title, radius: size * 0.355, size: fontSize, weight: .bold,
                    tracking: fontSize * 0.07, top: true, color: .white.opacity(0.92))
            if let artist, !artist.isEmpty {
                ArcText(text: artist, radius: size * 0.355, size: fontSize, weight: .semibold,
                        tracking: fontSize * 0.07, top: false, color: .white.opacity(0.62))
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }
}

/// Text laid along an arc of a circle, upright at the top or the bottom, cut with an ellipsis where the arc ends.
struct ArcText: View {
    let text: String
    let radius: CGFloat
    let size: CGFloat
    let weight: UIFont.Weight
    let tracking: CGFloat
    let top: Bool
    let color: Color

    private var font: UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
    }

    /// The characters that fit on most of the half circle, with their widths.
    private var glyphs: [(character: String, width: CGFloat)] {
        let font = font
        let measure = { (s: String) in (s as NSString).size(withAttributes: [.font: font]).width + tracking }
        let room = .pi * radius * 0.86
        var result: [(String, CGFloat)] = []
        var used: CGFloat = 0
        let characters = text.map(String.init)
        for (i, character) in characters.enumerated() {
            let width = measure(character)
            let ellipsis = i < characters.count - 1 ? measure("…") : 0
            if used + width + ellipsis > room {
                result.append(("…", measure("…")))
                break
            }
            result.append((character, width))
            used += width
        }
        return result
    }

    var body: some View {
        let glyphs = glyphs
        let total = glyphs.reduce(0) { $0 + $1.width }
        let font = Font(font as CTFont)
        ZStack {
            ForEach(glyphs.indices, id: \.self) { i in
                let along = glyphs[..<i].reduce(0) { $0 + $1.width } + glyphs[i].width / 2 - total / 2
                let phi = top ? -.pi / 2 + along / radius : .pi / 2 - along / radius
                Text(glyphs[i].character)
                    .font(font)
                    .foregroundStyle(color)
                    .fixedSize()
                    .rotationEffect(.radians(top ? phi + .pi / 2 : phi - .pi / 2))
                    .offset(x: cos(phi) * radius, y: sin(phi) * radius)
            }
        }
        // A new title replaces the old one as a whole, rather than moving each letter to its new place.
        .id(text)
        .transition(.opacity)
        .accessibilityHidden(true)
    }
}

/// The record's touches, in UIKit so that a slide and a long press stay apart the way the system's own controls keep
/// them. The cover plays and pauses at once. The groove is for double taps: its sides skip, its top and bottom start
/// the song over, and a single tap on it plays or pauses once no second tap came.
private struct RecordTouch: UIViewRepresentable {
    enum Zone { case left, middle, right, top, bottom }
    /// The radius of the middle zone (the cover), as a part of the record's radius.
    var middle: CGFloat
    var tap: () -> Void
    /// A second tap in the same zone, at its press. Quick taps after it on the same side skip again.
    var doubleTap: (Zone) -> Void
    var longPress: () -> Void
    /// A slide up or down that counted when the finger lifted, with true for down.
    var slide: (Bool) -> Void
    /// A slide up or down while it lasts, as far as the finger went, with down positive.
    var pull: (CGFloat) -> Void
    /// A slide up or down that ended too short and too slow to count, or that the system cancelled.
    var unslid: () -> Void
    /// A slide sideways, as far as the finger went.
    var drag: (CGFloat) -> Void
    /// The end of a slide sideways: how far the finger went and how fast it moved when it lifted.
    var release: (CGFloat, CGFloat) -> Void
    var hot: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> CircleTouchView {
        let view = CircleTouchView()
        view.backgroundColor = .clear
        let coordinator = context.coordinator
        view.onHot = { coordinator.parent.hot($0) }
        view.onPress = { [unowned view] point in coordinator.pressed(at: point, in: view) }
        // No double tap recognizer: waiting for it to fail held every play and pause back by a third of a second.
        // The second tap is caught at its press instead (`pressed(at:in:)`).
        let single = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        let press = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.longPressed(_:)))
        press.minimumPressDuration = 0.5
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        for recognizer in [single, press, pan] { view.addGestureRecognizer(recognizer) }
        return view
    }

    func updateUIView(_ view: CircleTouchView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject {
        var parent: RecordTouch
        init(_ parent: RecordTouch) { self.parent = parent }

        /// How long after a tap a press still counts as its second tap.
        static let window: CFTimeInterval = 0.35
        /// The last tap and its zone, which a press soon after completes into a double tap. `skipped` is set once a
        /// double tap acted, so that more quick taps on the same side skip again.
        private var last: (time: CFTimeInterval, zone: Zone, skipped: Bool)?
        /// A tap on the groove, which plays or pauses once the window for a second tap has passed.
        private var waitingTap: DispatchWorkItem?

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view as? CircleTouchView, !view.tookPress else { return }
            let zone = zone(of: recognizer.location(in: view), in: view)
            last = (CACurrentMediaTime(), zone, false)
            guard zone != .middle else { return parent.tap() }
            waitingTap?.perform()
            let tap = DispatchWorkItem { [weak self] in
                self?.waitingTap = nil
                self?.parent.tap()
            }
            waitingTap = tap
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.window, execute: tap)
        }

        /// A finger pressed: the second tap of a pair acts at once, in the zone where it lands. True when it acted,
        /// so the rest of that touch does nothing.
        func pressed(at point: CGPoint, in view: UIView) -> Bool {
            let now = CACurrentMediaTime()
            guard let last, now - last.time < Self.window else {
                self.last = nil
                return false
            }
            var zone = zone(of: point, in: view)
            // The top and the bottom of the groove do the same, so a pair split between them still counts.
            if zone == .top || zone == .bottom, last.zone == .top || last.zone == .bottom { zone = last.zone }
            // The cover and the top and bottom start the song over once; only the sides skip again on more taps.
            guard zone == last.zone, !(last.skipped && zone != .left && zone != .right) else {
                self.last = nil
                return false
            }
            waitingTap?.cancel()
            waitingTap = nil
            parent.doubleTap(zone)
            self.last = (now, zone, true)
            return true
        }

        @objc func longPressed(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began, (recognizer.view as? CircleTouchView)?.tookPress != true else { return }
            last = nil
            parent.longPress()
        }

        /// Whether the slide that is under way went sideways when it started. A sideways one moves the record only
        /// sideways, and any other one only up and down, so a skip never wobbles towards the lyrics.
        private var sideways = false
        /// The slide that is under way began in the band along a side of the screen, where it turns the page.
        private var fromEdge = false

        @objc func panned(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view as? CircleTouchView, !view.tookPress else { return }
            if recognizer.state == .began {
                fromEdge = MainActor.assumeIsolated { EdgeSwipe.began(inBand: recognizer) }
                if fromEdge { parent.hot(false) }
            }
            guard !fromEdge else { return }
            let moved = recognizer.translation(in: view), speed = recognizer.velocity(in: view)
            switch recognizer.state {
            case .began:
                last = nil
                // The translation can still be zero when the slide begins, and the finger's speed already says which
                // way it goes.
                let way = moved == .zero ? speed : moved
                sideways = abs(way.x) > abs(way.y)
                // The record that moves under the finger shows its cover, without the dimmed look of a press.
                parent.hot(false)
                if sideways { parent.drag(moved.x) } else { parent.pull(moved.y) }
            case .changed:
                if sideways { parent.drag(moved.x) } else { parent.pull(moved.y) }
            case .ended:
                if sideways {
                    parent.release(moved.x, speed.x)
                } else if let down = LyricsPull.lifted(moved: moved.y, speed: speed.y) {
                    parent.slide(down)
                } else {
                    parent.unslid()
                }
            case .cancelled, .failed:
                if sideways { parent.release(0, 0) } else { parent.unslid() }
            default:
                break
            }
        }

        private func zone(of point: CGPoint, in view: UIView) -> Zone {
            let dx = point.x - view.bounds.midX, dy = point.y - view.bounds.midY
            let radius = min(view.bounds.width, view.bounds.height) / 2
            if hypot(dx, dy) <= radius * parent.middle { return .middle }
            if abs(dy) > abs(dx) { return dy < 0 ? .top : .bottom }
            return dx < 0 ? .left : .right
        }
    }
}

/// Which way a double tap skipped, and a count that makes each new one show its glyph again.
private struct SkipFlash: Equatable {
    let forward: Bool
    let id: Int
}

/// The previous or next glyph, shown at full strength the moment the second tap presses, then fading out.
private struct SkipGlyph: View {
    let ui: PlayerUI
    let forward: Bool
    let size: CGFloat
    @State private var gone = false

    var body: some View {
        Image(systemName: forward ? "forward.fill" : "backward.fill")
            .font(.system(size: size * 0.09, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size * 0.22, height: size * 0.22)
            .background(.black.opacity(0.42), in: .circle)
            .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
            .scaleEffect(gone ? 1.12 : 1)
            .opacity(gone ? 0 : 1)
            // A fade started with `withAnimation` in onAppear hid the glyph before it was ever drawn, since it changed
            // in the same update that inserted it. The fade is an animation on the glyph instead, started by a task.
            .animation(.easeOut(duration: 0.4), value: gone)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                // Opening the next song keeps the main thread busy for a few frames, and a fade that ran through them
                // would jump to its end. So the glyph waits until the next song's record is drawn coming in, for a
                // second at most.
                for _ in 0 ..< 40 {
                    guard let flight = ui.flight, flight.clock.elapsed < flight.leaving + 0.05 else { break }
                    try? await Task.sleep(for: .milliseconds(25))
                }
                gone = true
            }
    }
}

/// The Shuffling glyph in the middle of the record, from the long press until the next song's record came in, then
/// fading out.
private struct ShuffleGlyph: View {
    let ui: PlayerUI
    let size: CGFloat
    @State private var gone = false

    var body: some View {
        HStack(spacing: size * 0.02) {
            Image(systemName: "shuffle")
                .font(.system(size: max(13, size * 0.05), weight: .bold))
            Text("Shuffling")
                .font(Theme.font(max(14, size * 0.052), .bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, size * 0.05)
        .frame(height: size * 0.13)
        .background(.black.opacity(0.48), in: .capsule)
        .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
        .scaleEffect(gone ? 1.08 : 1)
        .opacity(gone ? 0 : 1)
        // The same fade as the skip glyph, for the same reason: started by a task, after the glyph was drawn.
        .animation(.easeOut(duration: 0.4), value: gone)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            try? await Task.sleep(for: .milliseconds(550))
            for _ in 0 ..< 40 {
                guard let flight = ui.flight, flight.clock.elapsed < flight.leaving + 0.05 else { break }
                try? await Task.sleep(for: .milliseconds(25))
            }
            gone = true
        }
    }
}

/// Takes only the touches inside its circle, so the corners of its square fall through to the ring.
final class CircleTouchView: UIView {
    var onHot: ((Bool) -> Void)?
    /// Told about every press; true when the press was the second tap of a pair and acted already.
    var onPress: ((CGPoint) -> Bool)?
    /// The touch that is down acted at its press, so its lift, hold or slide does nothing more.
    private(set) var tookPress = false

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let radius = min(bounds.width, bounds.height) / 2
        return hypot(point.x - bounds.midX, point.y - bounds.midY) <= radius
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        tookPress = touches.first.map { onPress?($0.location(in: self)) ?? false } ?? false
        // A second tap that skipped doesn't dim the record under the play or pause glyph.
        if !tookPress { onHot?(true) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        onHot?(false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        onHot?(false)
    }
}
