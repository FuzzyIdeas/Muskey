import SwiftUI

/// The circle of fifths, as the web remote's `.wheel` and the HUD's ring draw it: the song's key at the top with a
/// dot and a fifth up for each slice clockwise. The selected key is honey, keys a fourth or a fifth from it are red,
/// keys a whole step from it are sage, and the relative of the selected key is outlined. A song without a key shows
/// the shifts in semitones. The suggested key of Voice range detection gets a honey dot outside its slice.
///
/// Two gestures start on the ring, as on the web remote: a tap picks the key under it, and a flick up or down on any
/// key turns every key over to its relative, which the next tap then picks from. A touch that moves sideways does
/// nothing.
struct KeyRing: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let ui: PlayerUI
    let size: CGFloat
    @State private var drag: RingDrag?
    /// A finger is on the ring. The key's menu cancels the touch without an end, which leaves the pressed slice lit
    /// until this goes back to false.
    @GestureState private var touching = false

    private var unit: CGFloat { size / 306 }

    var body: some View {
        let player = model.player
        let flight = ui.flight
        let slide = ui.drag
        let reach = ui.reach
        // The ring opens for the record wherever the record is: slid by a finger, flying off after a skip, or coming in
        // with the next song (`RingPose`). The timeline only runs during a skip and while a slide springs back.
        TimelineView(.animation(paused: flight == nil && slide.back == nil)) { context in
            let distance = size * Disc.record * SkipFlight.recordDistance
            let flown = flight?.pose(of: .record, at: context.date, distance: distance, smear: 1) ?? .rest
            let slid = slide.active ? slide.x(at: context.date) : 0
            let x = flown.x + slid
            // The ends of the open ring smear as much as the record does, as a part of its longest smear (FlightEffect).
            let dragged = slide.active ? SkipDrag.pose(x: slid, fade: SkipDrag.fade(x: slid, reach: reach), smear: 1).smear : 0
            let motion = Double(max(flown.smear, dragged))
            // The ring is gone before a record that flies off is, also on a face wider than the record's flight.
            let pose = ui.ringHold
                ?? RingPose.around(x: x, unit: unit, reach: min(reach, distance), leaving: flown.leaving, motion: motion)
            let arc = RingArc(pose, still: reduceMotion)
            // While the record that leaves is still on its way out, the ring keeps the keys of its song, which already
            // changed.
            let old = flown.leaving ? flight : nil
            let key = old.map(\.key) ?? player.originalKey
            ZStack {
                ForEach(0 ..< FifthsRing.slots, id: \.self) { step in
                    RingSlot(step: step, key: key, shift: old?.shift ?? player.semitones, relative: ui.relative,
                             relatives: ui.ringRelatives, pressed: drag?.pressed == step, unit: unit, size: size,
                             reduceMotion: reduceMotion, arc: arc)
                }
                if let suggested = model.suggestedShift {
                    let slot = FifthsRing.slot(ofShift: suggested)
                    let angle = arc.turn(of: slot)
                    Circle()
                        .fill(Color(Theme.honey))
                        .frame(width: 7 * unit, height: 7 * unit)
                        .padding(1.5)
                        .background(Theme.background, in: .circle)
                        .position(x: size / 2 + sin(angle) * 158 * unit, y: size / 2 - cos(angle) * 158 * unit)
                        .opacity(arc.nameOpacity(of: slot))
                        .accessibilityHidden(true)
                }
            }
            .frame(width: size, height: size)
            .modifier(RingEndsEffect(arc: arc, size: size, unit: unit))
            .opacity(arc.opacity)
        }
        .frame(width: size, height: size)
        .task { await RingEndsShader.compile() }
        .contentShape(Annulus(inner: 111 * unit, outer: 155 * unit), eoFill: true)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).updating($touching) { _, touching, _ in touching = true }
            .onChanged(changed).onEnded(ended))
        .onChange(of: touching) { _, touching in if !touching { drag = nil } }
        // A long press opens the key's menu instead of picking the key under the finger.
        .contentShape(.contextMenuPreview, Annulus(inner: 111 * unit, outer: 155 * unit), eoFill: true)
        .contextMenu { KeyMenuItems(ui: ui) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Key")
        .accessibilityValue(accessibilityValue)
        .accessibilityIdentifier("ring")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.setSemitones(player.semitones + 1)
            case .decrement: player.setSemitones(player.semitones - 1)
            @unknown default: break
            }
        }
        .keyMenuActions(ui: ui)
    }

    private var accessibilityValue: String {
        let player = model.player
        let shift = FifthsRing.label(ofShift: player.semitones)
        guard let key = player.originalKey else { return "\(shift) semitones" }
        return "\(KeySpelling.spoken(KeySpelling.heard(key, shift: player.semitones, relative: ui.relative))), \(shift)"
    }

    // MARK: Gestures

    private struct RingDrag {
        enum Mode { case pending, flick, idle }
        var start: CGPoint
        var pressed: Int?
        var mode = Mode.pending
        var began = Date()
    }

    /// A touch held this long opens the key's menu, so its end never picks a key.
    private static let hold: TimeInterval = 0.45

    /// The angle of a point clockwise from the top, from −π to π.
    private func angle(of point: CGPoint) -> Double {
        atan2(point.x - size / 2, size / 2 - point.y)
    }

    private func slot(at point: CGPoint) -> Int {
        var turn = angle(of: point)
        if turn < 0 { turn += 2 * .pi }
        return Int((turn / (.pi / 6)).rounded()) % FifthsRing.slots
    }

    private func changed(_ value: DragGesture.Value) {
        // A finger of a pinch on the lyrics never picks a key.
        if ui.pinching {
            drag?.mode = .idle
            drag?.pressed = nil
            return
        }
        if drag == nil { drag = RingDrag(start: value.startLocation, pressed: slot(at: value.startLocation)) }
        guard var current = drag, current.mode == .pending else { return }
        let dx = value.translation.width, dy = value.translation.height
        // The web remote's flick: 18 points up or down, mostly vertical.
        if abs(dy) >= 18, abs(dy) >= abs(dx) * 1.4 {
            // The ring gets the touches from a few points around it too, where a slide up or down changes the volume.
            let around = hypot(current.start.x - size / 2, current.start.y - size / 2) > size / 2
            current.mode = around ? .idle : .flick
            current.pressed = nil
            if !around { flick() }
        } else if hypot(dx, dy) >= 12, abs(dx) > abs(dy) {
            current.mode = .idle
            current.pressed = nil
        }
        drag = current
    }

    private func ended(_ value: DragGesture.Value) {
        defer { drag = nil }
        guard let current = drag, current.mode == .pending, !ui.pinching, Date().timeIntervalSince(current.began) < Self.hold else { return }
        select(slot(at: current.start))
    }

    /// A tap picks the key, in the mode that the ring shows. The selected slice keeps its exact shift, so a shift of
    /// +7 tapped again stays +7 rather than folding to −5.
    private func select(_ step: Int) {
        let player = model.player
        let offset = FifthsRing.shift(ofSlot: step)
        let inColumn = offset == FifthsRing.normalized(player.semitones)
        ui.relative = player.originalKey != nil && ui.ringRelatives
        player.setSemitones(inColumn ? player.semitones : offset)
        Haptics.tick()
    }

    /// Every key turns over to its relative, one after another clockwise from the top. A song without a key has no
    /// other mode, and a flick does nothing.
    private func flick() {
        guard model.player.originalKey != nil else { return }
        ui.ringRelatives.toggle()
        Haptics.tick()
    }
}

/// The key's menu, which a long press on the ring opens (a long press on the key under the title turns Lock key on): the
/// twelve keys, the key that Voice range detection suggests, an octave up or down, the relative of the key that plays
/// (which the flick on the ring also picks), Lock key and the song's key.
struct KeyMenuItems: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI

    var body: some View {
        let player = model.player
        let key = player.originalKey
        if let key {
            keys(key, player: player)
            if let suggested = model.suggestedShift {
                // The key that Voice range detection suggests, which the ring marks with a dot.
                Button {
                    ui.relative = false
                    ui.ringRelatives = false
                    player.setSemitones(suggested)
                    Haptics.tick()
                } label: {
                    Text("Suggested key")
                    Text(KeySpelling.spoken(key.transposed(suggested)))
                    Image(systemName: "music.mic")
                }
                .disabled(player.semitones == suggested && !ui.relative)
            }
            Divider()
        }
        Button("Octave up", systemImage: "arrow.up") {
            player.shiftOctave(1)
            Haptics.tick()
        }
        .disabled(!player.canShiftOctave(1))
        Button("Octave down", systemImage: "arrow.down") {
            player.shiftOctave(-1)
            Haptics.tick()
        }
        .disabled(!player.canShiftOctave(-1))
        if let key {
            let heard = KeySpelling.heard(key, shift: player.semitones, relative: ui.relative)
            Button {
                ui.toggleRelative()
                Haptics.tick()
            } label: {
                Text("Relative key")
                Text(KeySpelling.spoken(heard.relative))
                Image(systemName: "arrow.left.arrow.right")
            }
        }
        Divider()
        // The next songs are moved to the key that plays, as a long press on the key under the title does.
        Toggle("Lock key", systemImage: "lock", isOn: Binding(get: { player.keepKey }, set: { _ in
            player.toggleKeepKey()
            Haptics.tick()
        }))
        .disabled(!player.canKeepKey)
        Button {
            ui.resetKey(player)
            Haptics.tick()
        } label: {
            Text("Reset key")
            if let key { Text(KeySpelling.spoken(key)) }
            Image(systemName: "arrow.counterclockwise")
        }
        .disabled(player.semitones == 0 && !ui.relative)
    }

    /// The twelve keys in the mode that the key is named in, from C up, with the key that plays checked. A pick keeps
    /// the exact shift of the key that plays, so +12 picked again stays +12.
    private func keys(_ key: MusicKey, player: Player) -> some View {
        let current = FifthsRing.normalized(player.semitones)
        let heard = KeySpelling.heard(key, shift: player.semitones, relative: ui.relative)
        let rows = (-6 ... 5).map { shift in (shift: shift, key: KeySpelling.heard(key, shift: shift, relative: ui.relative)) }
            .sorted { $0.key.tonic < $1.key.tonic }
        return Menu {
            ForEach(rows, id: \.shift) { row in
                Toggle(isOn: Binding(get: { row.shift == current }, set: { _ in
                    player.setSemitones(row.shift == current ? player.semitones : row.shift)
                    ui.ringRelatives = ui.relative
                    Haptics.tick()
                })) {
                    Text(KeySpelling.spoken(row.key))
                    Text(FifthsRing.label(ofShift: row.shift))
                }
            }
        } label: {
            Text("Key")
            Text(KeySpelling.spoken(heard))
            Image(systemName: "pianokeys")
        }
    }
}

extension View {
    /// The key's menu as VoiceOver actions, which have no long press.
    func keyMenuActions(ui: PlayerUI) -> some View { modifier(KeyMenuActions(ui: ui)) }
}

private struct KeyMenuActions: ViewModifier {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI

    func body(content: Content) -> some View {
        let player = model.player
        content
            .accessibilityAction(named: "Octave up") { player.shiftOctave(1) }
            .accessibilityAction(named: "Octave down") { player.shiftOctave(-1) }
            .accessibilityAction(named: "Relative key") { if player.originalKey != nil { ui.toggleRelative() } }
    }
}

extension PlayerUI {
    /// The key that plays named in the other mode, and the ring with it. The notes stay the same.
    func toggleRelative() {
        relative.toggle()
        ringRelatives = relative
    }

    func resetKey(_ player: Player) {
        relative = false
        ringRelatives = false
        player.resetKey()
    }
}

/// How a slice is marked, relative to the key that plays.
private enum SliceLook: Equatable { case selected, partner, fourthOrFifth, wholeStep, plain }

/// One key's slice of the ring and its name, which turns over like a card on a flick while the slice stays still.
private struct RingSlot: View {
    let step: Int
    let key: MusicKey?
    let shift: Int
    let relative: Bool
    let relatives: Bool
    let pressed: Bool
    let unit: CGFloat
    let size: CGFloat
    let reduceMotion: Bool
    /// How far the ring opened for the record.
    let arc: RingArc

    private var offset: Int { FifthsRing.shift(ofSlot: step) }

    private func look(second: Bool) -> SliceLook {
        let inColumn = offset == FifthsRing.normalized(shift)
        if key != nil ? inColumn && relative == second : inColumn { return .selected }
        if inColumn { return .partner }
        switch FifthsRing.tint(ofShift: offset, selected: shift) {
        case .fourthOrFifth: return .fourthOrFifth
        case .wholeStep: return .wholeStep
        default: return .plain
        }
    }

    var body: some View {
        let shown = look(second: relatives)
        // The slice squeezes into what is left of the ring and thins towards a point with it, and the name shrinks
        // with the slice and fades well before the ring is a point. Near an end of what is left, the slice narrows
        // to nothing with the band.
        let angle = arc.turn(of: step)
        let band = RingArc.band * arc.thickness
        let middle = RingArc.middle * unit
        let slice = SliceShape(pieces: arc.pieces(of: step), inner: middle - band * unit, outer: middle + band * unit,
                               taper: arc.taper)
        ZStack {
            slice.fill(fill(shown))
            if pressed { slice.fill(Color.black.opacity(0.07)) }
            // Round joins: where the band narrows to a point, the outline turns back on itself, and a mitred corner there
            // drew a straight spike out of the ring inside the effect that eats its ends.
            slice.stroke(shown == .partner ? Color(Theme.honey).opacity(0.75) : Theme.ink.opacity(0.1),
                         style: StrokeStyle(lineWidth: shown == .partner ? 1.5 : 0.75, lineJoin: .round))
            face(second: false)
                .modifier(CardFlip(angle: relatives ? 180 : 0, axis: (x: cos(angle), y: sin(angle), z: 0),
                                   lift: CGSize(width: sin(angle) * 7 * unit, height: -cos(angle) * 7 * unit),
                                   back: face(second: true)))
                .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.42, bounce: 0.28).delay(Double(step) * 0.022),
                           value: relatives)
                .scaleEffect(arc.nameScale)
                .opacity(arc.nameOpacity(of: step))
                .position(x: size / 2 + sin(angle) * middle, y: size / 2 - cos(angle) * middle)
        }
        .frame(width: size, height: size)
        .animation(.snappy(duration: 0.18), value: shown)
    }

    private func fill(_ look: SliceLook) -> Color {
        switch look {
        case .selected: Color(Theme.honey)
        case .fourthOrFifth: Theme.redTint
        case .wholeStep: Theme.sageTint
        case .partner, .plain: Theme.ink.opacity(0.06)
        }
    }

    private func face(second: Bool) -> some View {
        let look = look(second: second)
        let original = key != nil && offset == 0 && !second
        let color: Color = switch look {
        case .selected: Color(Theme.honeyInk)
        case .fourthOrFifth: Theme.redText
        case .wholeStep: Theme.sageText
        case .partner: Theme.honeyText
        case .plain: original ? Theme.ink : Theme.muted
        }
        let weight: Font.Weight = look == .selected ? .heavy : .semibold
        // The song's own key has a dot under its name, which lifts the name a little.
        return VStack(spacing: 1.5 * unit) {
            if let key {
                let moved = key.transposed(offset)
                KeyNameText(key: second ? moved.relative : moved, size: 14 * unit, weight: weight, accidental: 0.55)
            } else {
                Text(FifthsRing.label(ofShift: offset))
                    .font(Theme.font(14 * unit, weight))
                    .monospacedDigit()
            }
            if original {
                Circle()
                    .fill(color)
                    .frame(width: 4 * unit, height: 4 * unit)
            }
        }
        .foregroundStyle(color)
        .offset(y: original ? 2.5 * unit : 0)
        .frame(width: 60 * unit, height: 30 * unit)
    }
}

/// Turns a key's name over on the line that touches the ring at its place, with the side nearest to the eye swinging
/// outwards as if pushed from the middle of the disc, and lifting out a little on the way.
private struct CardFlip<Back: View>: ViewModifier, Animatable {
    var angle: Double
    let axis: (x: CGFloat, y: CGFloat, z: CGFloat)
    let lift: CGSize
    let back: Back

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        let showsBack = angle > 90
        let push = sin(angle * .pi / 180)
        ZStack {
            content.opacity(showsBack ? 0 : 1)
            back
                .rotation3DEffect(.degrees(180), axis: axis)
                .opacity(showsBack ? 1 : 0)
        }
        .rotation3DEffect(.degrees(angle), axis: axis, perspective: 0.7)
        .offset(x: lift.width * push, y: lift.height * push)
    }
}

/// What is left of the ring after it opened for the record (`RingPose`). The gap is centred on the record's side, and
/// the twelve slices squeeze into the rest, each keeping its share of it, so the keys turn towards the far side as the
/// gap grows and turn back into place as it closes. The slice that the record breaks through splits in two, one half
/// at each end.
///
/// The two ends look eaten away while the ring is open: the band narrows to nothing over a short stretch at each end
/// (`taper`), and RingEnds.metal fades the ends out and smears them along the circle (`RingEndsEffect`). All of it
/// grows with how far the ring opened, starts only once the keys' names have faded from the thinning band, and is gone
/// at rest, where the ring is drawn as it always was. The smear grows with how fast the record moves too, and Reduce
/// Motion leaves it out.
struct RingArc {
    /// The slot in the middle of what is left: on the far side from the record.
    let centre: Int
    /// The part of the ring that is left: 1 whole, 0 a point.
    let left: Double
    /// How thick the band is, as a part of its whole width (`RingPose.band`).
    let band: Double
    /// How much the ends look eaten away, from 0 at rest to 1 once the band is a line and the gap opened a little.
    let eaten: Double
    /// The longest smear at an end, how far into the arc the smear reaches, how far into the arc the fade reaches, and
    /// how far past the end into the gap, all as angles.
    let smear: Double
    let smearWindow: Double
    let fade: Double
    let fadePast: Double
    /// Where the band narrows to nothing at the ends.
    let taper: RingTaper

    /// `still` leaves the smear out, for Reduce Motion.
    init(_ pose: RingPose, still: Bool = false) {
        centre = pose.side < 0 ? 3 : 9
        left = 1 - pose.open
        band = pose.band
        // The names are gone once the band is down to 0.3 of its width (`nameOpacity`), and it is a line soon after.
        let thinned = min(1, max(0, (0.3 - pose.band) / (0.3 - RingPose.line)))
        let opened = min(1, max(0, pose.open / Self.eatenBy))
        eaten = thinned * opened * opened * (3 - 2 * opened)
        let half = Double.pi * left
        let taperAngle = min(eaten * Self.taperLength / Double(Self.middle), 0.45 * half)
        let smearLength = Self.slowSmear + Self.fastSmear * min(1, max(0, pose.motion))
        smear = still ? 0 : min(eaten * smearLength / Double(Self.middle), half)
        smearWindow = min(Self.windowShare * smear, 0.6 * half)
        fade = min(Self.fadeShare * taperAngle, 0.5 * half)
        fadePast = Self.pastShare * smear
        taper = RingTaper(from: Double(centre) * Self.slot - half, to: Double(centre) * Self.slot + half, length: taperAngle)
    }

    /// The radius in the middle of the band and half its width, in units of the ring.
    static let middle: CGFloat = 132
    static let band: CGFloat = 19

    /// How far the ring opens until its ends look fully eaten away (`RingPose.open`).
    static let eatenBy = 0.15
    /// How long the stretch is over which the band narrows to nothing at each end, in units of the ring along the
    /// middle of the band.
    static let taperLength = 30.0
    /// The longest smear on each side of a pixel at an end, in units of the ring: `slowSmear` while the record stands
    /// still, and `fastSmear` more at the fastest of a fly-off.
    static let slowSmear = 10.0
    static let fastSmear = 26.0
    /// How far into the arc the smear reaches, and how far past the end, against the longest smear.
    static let windowShare = 2.0
    static let pastShare = 0.6
    /// How far into the arc the ends fade, against the stretch over which the band narrows.
    static let fadeShare = 0.8

    private static let slot = Double.pi / 6

    /// How many slots `step` is from the middle of what is left, from -6, the slice that the record breaks through, to 5.
    private func place(of step: Int) -> Int { (step - centre + 18) % 12 - 6 }

    private func angle(_ places: Double) -> Double { (Double(centre) + places * left) * Self.slot }

    /// Where the middle of a slot is drawn, clockwise from the top.
    func turn(of step: Int) -> Double { angle(Double(place(of: step))) }

    /// The middle of what is left, clockwise from the top, and half the angle that it spans.
    var middleTurn: Double { Double(centre) * Self.slot }
    var halfSpan: Double { Double.pi * left }

    /// The arcs that a slot's slice covers, as angles clockwise from the top: two halves for the slice that the record
    /// breaks through once the ring opened.
    func pieces(of step: Int) -> [(from: Double, to: Double)] {
        let at = Double(place(of: step))
        guard at == -6, left < 1 else { return [(angle(at - 0.5), angle(at + 0.5))] }
        return [(angle(-6), angle(-5.5)), (angle(5.5), angle(6))]
    }

    /// The band is a line while the ring is open, and the line thins further as what is left gets short, so it ends
    /// as a point.
    var thickness: CGFloat { CGFloat(min(band, left / 0.3)) }

    /// The names shrink with the band and with their slices.
    var nameScale: CGFloat { CGFloat(min(0.6 + 0.4 * band, pow(left, 0.7))) }

    /// The names fade while the band thins, since a line has no room for them, and the name of the slice that the
    /// record breaks through fades as soon as it splits.
    func nameOpacity(of step: Int) -> Double {
        let thin = min(1, max(0, (band - 0.3) / 0.5))
        if place(of: step) == -6 { return min(thin, max(0, 1 - (1 - left) * 8)) }
        return min(thin, max(0, (left - 0.2) / 0.25))
    }

    /// The point that is left fades out.
    var opacity: Double { min(1, left / 0.06) }
}

/// The band narrowing to nothing at the two ends of what is left of the ring, `from` and `to`, over `length` at each,
/// all as angles clockwise from the top. A length of 0 leaves the band as thick as it is everywhere.
struct RingTaper {
    var from = 0.0
    var to = 0.0
    var length = 0.0

    /// Whether the stretch from `from` to `to` comes within `length` of an end.
    func touches(from start: Double, to end: Double) -> Bool {
        length > 0 && (start < from + length || end > to - length)
    }

    /// How thick the band is at `turn`, as a part of its thickness away from the ends: 0 at an end, rising steeply at
    /// first and flattening out, so each end comes to a point.
    func scale(at turn: Double) -> CGFloat {
        guard length > 0 else { return 1 }
        let x = min(1, max(0, min(turn - from, to - turn) / length))
        return CGFloat(x * (2 - x))
    }
}

/// A key's slice of the ring: arcs of the ring between two radii, as angles clockwise from the top. The band narrows
/// to nothing towards the ends of what is left of the ring (`taper`).
struct SliceShape: Shape {
    let pieces: [(from: Double, to: Double)]
    let inner: CGFloat
    let outer: CGFloat
    var taper = RingTaper()

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        func point(_ radius: CGFloat, _ turn: Double) -> CGPoint {
            CGPoint(x: center.x + sin(turn) * radius, y: center.y - cos(turn) * radius)
        }
        let middle = (inner + outer) / 2, half = (outer - inner) / 2
        func radius(outside: Bool, at turn: Double) -> CGFloat {
            guard taper.length > 0 else { return outside ? outer : inner }
            let width = half * taper.scale(at: turn)
            return outside ? middle + width : middle - width
        }
        var path = Path()
        for piece in pieces where piece.to > piece.from {
            let span = piece.to - piece.from
            var steps = max(2, Int(16 * span / (Double.pi / 6)))
            // Near an end, enough points for the band to narrow smoothly instead of in straight steps.
            if taper.touches(from: piece.from, to: piece.to) { steps = max(steps, Int(min(48, 10 * span / taper.length + 2))) }
            for i in 0 ... steps {
                let turn = piece.from + span * Double(i) / Double(steps)
                let at = point(radius(outside: true, at: turn), turn)
                i == 0 ? path.move(to: at) : path.addLine(to: at)
            }
            for i in 0 ... steps {
                let turn = piece.to - span * Double(i) / Double(steps)
                // At a point of the band the inner edge starts and ends where the outer edge is, and the same point
                // twice would leave an outline segment with no direction.
                if (i == 0 || i == steps), taper.length > 0, taper.scale(at: turn) == 0 { continue }
                path.addLine(to: point(radius(outside: false, at: turn), turn))
            }
            path.closeSubpath()
        }
        return path
    }
}

/// Eats the ends of what is left of the ring away while it is open (`RingArc`), with RingEnds.metal. The ring is padded
/// first, so that the suggested key's dot outside the band isn't cut off while the effect draws the ring. At rest, the
/// effect is off and the ring is drawn as it is.
struct RingEndsEffect: ViewModifier {
    let arc: RingArc
    let size: CGFloat
    let unit: CGFloat

    /// The room around the ring, past the suggested key's dot, in units of the ring.
    private static let room: CGFloat = 14

    func body(content: Content) -> some View {
        let pad = Self.room * unit
        let centre = size / 2 + pad
        // Every sample lies on the circle through its pixel, at most the longest smear away along it.
        let reach = ceil(CGFloat(RingArc.slowSmear + RingArc.fastSmear) * unit * (RingArc.middle + RingArc.band) / RingArc.middle)
        let radii = (middle: RingArc.middle * unit, band: RingArc.band * arc.thickness * unit + 2)
        content
            .padding(pad)
            .layerEffect(
                ShaderLibrary.ringEnds(
                    .float2(centre, centre), .float2(radii.middle, radii.band), .float2(arc.middleTurn, arc.halfSpan),
                    .float4(arc.smear, arc.smearWindow, arc.fade, arc.fadePast)
                ),
                maxSampleOffset: CGSize(width: reach, height: reach),
                isEnabled: arc.eaten > 0.002
            )
            .padding(-pad)
    }
}

/// The first skip after an install would stall while the shader of the ring's ends is compiled, so it is compiled as
/// soon as the ring shows, as the lyrics' zoom blur is (`LyricsZoomShader`).
@MainActor enum RingEndsShader {
    private static var compiled = false

    static func compile() async {
        guard !compiled else { return }
        compiled = true
        try? await ShaderLibrary.ringEnds(.float2(0, 0), .float2(0, 0), .float2(0, 0), .float4(0, 0, 0, 0)).compile(as: .layerEffect)
    }
}

/// The band between two circles, which catches the touches of the ring and lets the record's through.
struct Annulus: Shape {
    let inner: CGFloat
    let outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.addEllipse(in: CGRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2))
        path.addEllipse(in: CGRect(x: center.x - inner, y: center.y - inner, width: inner * 2, height: inner * 2))
        return path
    }
}
