import SwiftUI

// The looks of the player's controls, apart from what a finger or the Siri Remote does with them. The iPhone and the
// iPad wrap them in their buttons and gestures, and the Apple TV in its focusable buttons, drawn larger (TVControls).
// A change of look here shows on every platform.

/// A section's name in the open dock, like "Tempo".
struct SectionLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Theme.font(13, .semibold))
            .foregroundStyle(Theme.muted.opacity(0.8))
    }
}

/// The capsule of Lock key, Lock tempo and Lock instruments, red while the next songs get the change. `waiting` shows a
/// spinner while a new song waits for its key to be found. The `small` one sits at the end of a heading in the dock,
/// beside the smaller pills there.
struct LockLabel: View {
    let title: String
    let isOn: Bool
    var waiting = false
    var small = false

    var body: some View {
        HStack(spacing: 4) {
            // The open lock is the wider glyph, and holds the place of the closed lock and the spinner, so the toggle
            // keeps its width and the key row stays still when it turns on.
            Image(systemName: "lock.open")
                .font(.system(size: small ? 8.5 : 10, weight: .bold))
                .hidden()
                .overlay {
                    if waiting {
                        ProgressView()
                        #if !os(tvOS)
                            .controlSize(.mini)
                        #endif
                            .tint(Theme.redText)
                    } else {
                        Image(systemName: isOn ? "lock.fill" : "lock.open")
                            .font(.system(size: small ? 8.5 : 10, weight: .bold))
                    }
                }
            Text(title)
                .font(Theme.font(small ? 11 : 13, .bold))
        }
        .foregroundStyle(isOn ? Theme.redText : Theme.muted)
        .fixedSize()
        .padding(.horizontal, small ? 7 : 9)
        .frame(height: small ? 20 : 24)
        .background(isOn ? Theme.redTint : Theme.fill, in: .capsule)
    }
}

/// The small round glyph that resets a value, shown beside it once it changed.
struct ResetGlyph: View {
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: "arrow.counterclockwise")
            .font(.system(size: size * 0.43, weight: .bold))
            .foregroundStyle(Theme.ink)
            .frame(width: size, height: size)
            .background(Theme.fill, in: .circle)
    }
}

/// The shift in semitones beside a key, in honey.
struct ShiftChip: View {
    let semitones: Int
    var large = false

    var body: some View {
        Text(FifthsRing.label(ofShift: semitones))
            .font(Theme.font(large ? 15 : 11, .bold))
            .foregroundStyle(Color(Theme.honeyInk))
            .padding(.horizontal, large ? 7 : 5)
            .frame(height: large ? 24 : 17)
            .background(Color(Theme.honey), in: .rect(cornerRadius: large ? 11 : 8))
            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - (large ? 5 : 4) }
    }
}

/// The key pill: the song's key, and once it changed, the key that plays after an arrow with the shift in a chip, all
/// in honey.
struct KeyPillFace: View {
    let key: MusicKey
    let semitones: Int
    var relative = false
    /// Larger, between the Key down and Key up buttons under the lyrics.
    var large = false

    var body: some View {
        let changed = semitones != 0 || relative
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            KeyNameText(key: key, size: large ? 18 : 13, weight: .bold)
            if changed {
                Text("→")
                KeyNameText(key: KeySpelling.heard(key, shift: semitones, relative: relative), size: large ? 18 : 13, weight: .bold)
                if semitones != 0 {
                    ShiftChip(semitones: semitones, large: large)
                }
            }
        }
        .font(Theme.font(large ? 18 : 13, .bold))
        .foregroundStyle(changed ? Theme.honeyText : Theme.ink)
        // Between Key down and Key up the row is narrow; the pill keeps its width and never truncates.
        .fixedSize()
        .padding(.horizontal, large ? 18 : 9)
        .frame(height: large ? 44 : 24)
        .background(changed ? Theme.honeyTint : Theme.fill, in: .capsule)
    }
}

/// A large round button's glyph, of the key row under the title: easy to hit without looking while singing.
struct SingGlyph: View {
    static let size: CGFloat = 58
    let systemImage: String
    var enabled = true

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(Theme.ink.opacity(enabled ? 1 : 0.3))
            .frame(width: Self.size, height: Self.size)
            .background(Theme.fill, in: .circle)
    }
}

/// The key that plays, in a circle as large as the buttons beside it. Once the key changed, the circle turns honey and
/// the shift sits raised at the top right of the key's name ("D♭" with a small "+1"), which stays in the middle of the
/// circle by itself. A song without a key shows its shift in semitones, as the ring's slices do. While Lock key is on,
/// a lock sits on the circle's edge.
struct KeyCircleFace: View {
    /// The key that is heard, nil for a song whose key isn't known.
    let heard: MusicKey?
    let semitones: Int
    let changed: Bool
    /// Lock key is on.
    var locked = false
    /// A new song waits for its key to be found before it moves to the locked key, and the lock shows a spinner.
    var waiting = false

    var body: some View {
        let sizes = Self.sizes(heard: heard, semitones: semitones)
        Group {
            if let heard {
                RaisedShiftLayout {
                    KeyNameText(key: heard, size: sizes.name, weight: .bold)
                        .contentTransition(.interpolate)
                    if semitones != 0 {
                        Text(FifthsRing.label(ofShift: semitones))
                            .font(Theme.font(sizes.shift, .heavy))
                            .monospacedDigit()
                            .fixedSize()
                            .contentTransition(.numericText(value: Double(semitones)))
                            .transition(.scale(scale: 0.5, anchor: .bottomLeading).combined(with: .opacity))
                    }
                }
            } else {
                Text(FifthsRing.label(ofShift: semitones))
                    .font(Theme.font(18, .bold))
                    .contentTransition(.numericText(value: Double(semitones)))
            }
        }
        .foregroundStyle(changed ? Theme.honeyText : Theme.ink)
        .frame(width: SingGlyph.size, height: SingGlyph.size)
        .background(changed ? Theme.honeyTint : Theme.fill, in: .circle)
        .overlay(alignment: .topTrailing) {
            if locked {
                LockBadge(waiting: waiting)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: semitones)
        .animation(.snappy(duration: 0.25), value: changed)
        .animation(.snappy(duration: 0.25), value: locked)
    }

    /// The sizes of the name and of the shift beside it, smaller for a long name with a long shift ("C♯m" and "−12"),
    /// so the shift stays inside the circle while the name keeps its middle.
    static func sizes(heard: MusicKey?, semitones: Int) -> (name: CGFloat, shift: CGFloat) {
        guard let heard, semitones != 0 else { return (18, 11) }
        let length = KeySpelling.tonic(heard).count + (heard.minor ? 1 : 0) + FifthsRing.label(ofShift: semitones).count
        return length <= 4 ? (18, 11) : length == 5 ? (16, 10) : (14, 9)
    }
}

/// The lock on Key, Tempo or Instruments while its lock is on, in Lock key's red, at the top right of the control.
/// `waiting` shows a spinner in it while a new song waits for its key to be found.
struct LockBadge: View {
    var waiting = false

    var body: some View {
        ZStack {
            if waiting {
                ProgressView()
                #if !os(tvOS)
                    .controlSize(.mini)
                #endif
                    .tint(Theme.redText)
                    .scaleEffect(0.7)
            } else {
                Image(systemName: "lock.fill")
                    .font(.system(size: 8, weight: .bold))
            }
        }
        .foregroundStyle(Theme.redText)
        .frame(width: 18, height: 18)
        .background(Theme.redTint, in: .circle)
        .background(Theme.background, in: .circle)
        .offset(x: 2, y: -2)
        .accessibilityHidden(true)
    }
}

/// The key's name in the middle of the circle, with the shift raised at its top right like an exponent. The shift
/// hangs off the name rather than sitting beside it in a row, so the name stays centred; only a long name with a long
/// shift ("C♯m" and "−12") moves left, as far as the shift needs to stay inside the circle.
private struct RaisedShiftLayout: Layout {
    /// The room kept between the shift and the circle's edge.
    var inset: CGFloat = 3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: subviews.first?.sizeThatFits(.unspecified) ?? .zero)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let name = subviews.first else { return }
        let nameSize = name.sizeThatFits(.unspecified)
        var nameFrame = CGRect(x: bounds.midX - nameSize.width / 2, y: bounds.midY - nameSize.height / 2,
                               width: nameSize.width, height: nameSize.height)
        if subviews.count > 1 {
            let shift = subviews[1], shiftSize = shift.sizeThatFits(.unspecified)
            let over = max(0, nameFrame.maxX + 1 + shiftSize.width - (bounds.maxX - inset))
            nameFrame.origin.x -= min(over, nameFrame.minX - bounds.minX - inset)
            // The tops of the two lines of text line up, which puts the digits' tops a little over the letters' tops.
            shift.place(at: CGPoint(x: nameFrame.maxX + 1, y: nameFrame.minY), anchor: .topLeading, proposal: .unspecified)
        }
        name.place(at: nameFrame.origin, anchor: .topLeading, proposal: .unspecified)
    }
}

extension View {
    /// A short shake sideways each time `trigger` changes: the control can't go further.
    func shake(_ trigger: Int) -> some View {
        keyframeAnimator(initialValue: 0.0, trigger: trigger) { view, x in view.offset(x: x) } keyframes: { _ in
            KeyframeTrack { SpringKeyframe(5, duration: 0.06); SpringKeyframe(-4, duration: 0.08); SpringKeyframe(0, duration: 0.1) }
        }
    }
}

// MARK: Tempo

enum TempoText {
    /// A speed as a multiple of the song's tempo: 0.9x, 1x, 1.25x.
    static func times(_ speed: Double) -> String {
        var text = String(format: "%.2f", speed)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "x"
    }

    /// Violet below the song's tempo and red above it.
    static func tone(_ speed: Double) -> Color? {
        speed < 0.999 ? Theme.slowerText : speed > 1.001 ? Theme.fasterText : nil
    }

    static func tint(_ speed: Double) -> Color {
        speed < 0.999 ? Theme.slowerTint : speed > 1.001 ? Theme.fasterTint : Theme.fill
    }
}

/// The capsule of the Tempo section: steps of 1% and 5% on each side of the BPM, which share its width by weight. The TV
/// draws it `scale` times larger around its larger buttons.
struct TempoRow<Content: View>: View {
    var scale: CGFloat = 1
    @ViewBuilder let content: Content

    var body: some View {
        WeightedRow(weights: [1, 1, 1.7, 1, 1], spacing: 3 * scale) {
            content
        }
        .padding(4 * scale)
        .frame(height: 52 * scale)
        .background(Theme.fill, in: .rect(cornerRadius: 18 * scale, style: .continuous))
    }
}

/// A step of the Tempo section: −5, −1, +1 or +5, violet for slower and red for faster.
struct TempoStepFace: View {
    let percent: Int

    var body: some View {
        Text(percent < 0 ? "−\(-percent)" : "+\(percent)")
            .font(Theme.font(15, .heavy))
            .monospacedDigit()
            .foregroundStyle(percent < 0 ? Theme.slowerText : Theme.fasterText)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(percent < 0 ? Theme.slowerTint : Theme.fasterTint, in: .rect(cornerRadius: 14, style: .continuous))
    }
}

/// The BPM at the speed that plays, or the speed itself for a song without a BPM, coloured once it changed. `lit`
/// while a finger slides on it.
struct TempoValueFace: View {
    let speed: Double
    let bpm: Double?
    var lit = false

    var body: some View {
        let tone = TempoText.tone(speed)
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let bpm {
                Text("\(Int((bpm * speed).rounded()))")
                    .font(Theme.font(24, .heavy))
                    .foregroundStyle(tone ?? Theme.ink)
                    .contentTransition(.numericText())
                Text("BPM")
                    .font(Theme.font(12, .bold))
                    .foregroundStyle(Theme.muted.opacity(0.8))
            } else {
                Text(TempoText.times(speed))
                    .font(Theme.font(24, .heavy))
                    .foregroundStyle(tone ?? Theme.ink)
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(lit ? Theme.fill : .clear, in: .rect(cornerRadius: 14, style: .continuous))
    }
}

/// A row whose children share its width by weight, like CSS flex grow.
struct WeightedRow: Layout {
    let weights: [CGFloat]
    var spacing: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 44))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let total = weights.prefix(subviews.count).reduce(0, +)
        let room = bounds.width - spacing * CGFloat(max(0, subviews.count - 1))
        var x = bounds.minX
        for (i, subview) in subviews.enumerated() {
            let width = room * (i < weights.count ? weights[i] : 1) / max(1, total)
            subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

// MARK: Instruments

/// An instrument as the HUD's circle: a lit orb with the instrument's symbol, a volume ring like the HUD's halo from 0 to
/// 150% with a mark at 100%, and the name under it, or the volume once it changed. One that is off is an unlit disc
/// with red stripes. `glow` draws the light under the orb, from its colour and its volume.
struct StemCircleFace<Glow: View>: View {
    @Environment(\.colorScheme) private var scheme
    let stem: Stem
    let volume: Float
    /// The instrument changed, and still plays as it was until its stem is separated, so a muted one keeps the look of
    /// one that plays until it stops for real.
    var waiting = false
    /// A finger slides on it, or the Siri Remote changes its volume.
    var adjusting = false
    var pressed = false
    @ViewBuilder let glow: (_ color: Color, _ volume: Float) -> Glow

    var body: some View {
        let waits = abs(volume - 1) > 0.001 && waiting
        let muted = volume < 0.01 && !waits
        let dark = scheme == .dark
        let arc = Color(stem.ring(volume: Double(volume), dark: dark))
        VStack(spacing: 3) {
            ZStack {
                // The glow sits under the volume ring, so the ring stays crisp, and moves with the orb.
                if !muted {
                    glow(tone(dark: dark), waits && volume < 0.01 ? 1 : volume)
                        .frame(width: 35, height: 35)
                        .scaleEffect(adjusting ? 1.06 : 1)
                        .offset(y: adjusting ? -2 : 0)
                }
                Circle()
                    .trim(from: 0, to: 0.75)
                    .stroke(Theme.ink.opacity(0.1), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(135))
                Circle()
                    .trim(from: 0, to: 0.75 * CGFloat(min(1.5, volume) / 1.5))
                    .stroke(muted ? Theme.failed.opacity(0.4) : arc, style: StrokeStyle(lineWidth: adjusting ? 4.5 : 3, lineCap: .round))
                    .rotationEffect(.degrees(135))
                    .animation(.snappy(duration: 0.15), value: volume)
                HundredTick()
                    .stroke(Theme.ink.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                disc(volume: waits && volume < 0.01 ? 1 : volume, muted: muted, dark: dark)
                    .scaleEffect(adjusting ? 1.06 : 1)
                    .offset(y: adjusting ? -2 : 0)
            }
            .animation(.easeOut(duration: 0.15), value: muted)
            .padding(3)
            .frame(width: 48, height: 48)
            Text(name(muted: muted))
                .font(Theme.font(11, adjusting ? .heavy : .semibold))
                .monospacedDigit()
                .foregroundStyle(adjusting ? Theme.honeyText : muted ? Theme.muted.opacity(0.55) : Theme.ink)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(width: 48)
        .animation(.snappy(duration: 0.15), value: adjusting)
    }

    private func name(muted: Bool) -> String {
        if !muted, adjusting || abs(volume - 1) > 0.001 { return "\(Int((volume * 100).rounded()))%" }
        return stem.short
    }

    /// The orb's tone of the instrument, lit from inside while it plays.
    private func tone(dark: Bool) -> Color {
        let tone = dark ? stem.tone.dark : stem.tone.light
        return Color(Theme.oklch(tone.l, tone.c, tone.h))
    }

    /// An instrument that plays is a lit orb, dimmer the more it is turned down and brighter above 100%. One that is
    /// off is an unlit disc with red stripes.
    private func disc(volume: Float, muted: Bool, dark: Bool) -> some View {
        let glyph = Color(dark ? Theme.oklch(0.97, 0.015, stem.hue) : Theme.oklch(0.36, 0.07, stem.hue))
        return ZStack {
            if muted {
                Circle().fill(Theme.fill)
                Canvas { context, size in
                    var stripes = Path()
                    var x: CGFloat = -size.height
                    while x < size.width {
                        stripes.move(to: CGPoint(x: x, y: size.height))
                        stripes.addLine(to: CGPoint(x: x + size.height, y: 0))
                        x += 5.5
                    }
                    context.stroke(stripes, with: .color(Theme.failed.opacity(0.3)), lineWidth: 1.5)
                }
                .clipShape(.circle)
                Circle().strokeBorder(Theme.failed.opacity(0.28), lineWidth: 2)
            } else {
                Orb(color: tone(dark: dark), light: Double(volume), pressed: pressed)
                    .animation(.snappy(duration: 0.15), value: volume)
            }
            Image(systemName: stem.symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(muted ? Theme.muted.opacity(0.5) : glyph)
        }
        .frame(width: 35, height: 35)
    }
}

/// The glow of an instrument's orb, as bright as its volume. While the song plays, it breathes with the instrument's
/// live `level`, from 0 to 1, read on every frame.
struct StemGlow: View {
    let color: Color
    let volume: Float
    let live: Bool
    let level: () -> Float

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !live)) { _ in
            let level = live ? Double(level()) : 0.7
            // The palette doubles the glow of the other orbs.
            OrbGlow(color: color, light: Double(volume) * (0.5 + 0.7 * level), radius: 9, strength: 2)
        }
        .allowsHitTesting(false)
    }
}

/// The mark at 100% on the volume ring.
struct HundredTick: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = rect.width / 2
        let angle = (135 + 270 / 1.5) * Double.pi / 180
        var path = Path()
        path.move(to: CGPoint(x: center.x + cos(angle) * (radius - 2.5), y: center.y + sin(angle) * (radius - 2.5)))
        path.addLine(to: CGPoint(x: center.x + cos(angle) * (radius + 2.5), y: center.y + sin(angle) * (radius + 2.5)))
        return path
    }
}

// MARK: Transport

/// The glyph of a 48-point round button of the transport. `lit` turns it honey, as Loop and Vocals turn while they are
/// on.
struct RoundGlyph: View {
    let systemImage: String
    var size: CGFloat = 24
    var lit = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.86, weight: .medium))
            .foregroundStyle(lit ? Color(Theme.honeyInk) : Theme.ink)
            .frame(width: 48, height: 48)
            .background(Circle().fill(lit ? Color(Theme.honey) : .clear))
    }
}

/// Loop's circle: honey while the loop plays, a pulsing ring once its start is set, and the repeat glyph with a 1 while
/// the song repeats.
struct LoopFace: View {
    let on: Bool
    let started: Bool
    var repeatSong = false
    @State private var pulse = false

    var body: some View {
        Image(systemName: repeatSong ? "repeat.1" : "repeat")
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(on ? Color(Theme.honeyInk) : started || repeatSong ? Theme.honeyText : Theme.ink)
            .frame(width: 48, height: 48)
            .background {
                Circle().fill(on ? Color(Theme.honey) : repeatSong ? Theme.honeyTint : .clear)
                if started {
                    Circle().strokeBorder(Color(Theme.honey), lineWidth: 2)
                        .opacity(pulse ? 0.35 : 1)
                        .animation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true), value: pulse)
                        .onAppear { pulse = true }
                        .onDisappear { pulse = false }
                }
            }
    }
}

/// Vocals' circle: the microphone, struck through while the vocals are off, honey once the singing has stopped for
/// real, and red after the instruments failed to separate. A ring fills around it while they are separated.
struct VocalsFace: View {
    let off: Bool
    /// The singing has stopped.
    let lit: Bool
    var failed = false
    /// How far the separation of the instruments got, while it runs.
    var progress: Double?
    var size: CGFloat = 48
    var background: Color = .clear

    var body: some View {
        let pending = off && !lit && !failed
        Image(systemName: "music.mic")
            .font(.system(size: 20 * size / 48, weight: .semibold))
            .foregroundStyle(failed ? Theme.redText : lit ? Color(Theme.honeyInk) : Theme.ink)
            .overlay {
                if off && !failed {
                    Rectangle().fill(lit ? Color(Theme.honeyInk) : Theme.honeyText)
                        .frame(width: 2.2, height: 28 * size / 48).rotationEffect(.degrees(-45))
                }
            }
            .frame(width: size, height: size)
            .background(Circle().fill(failed ? Theme.redTint : lit ? Color(Theme.honey) : background))
            .overlay {
                if let progress, pending || !off {
                    // A faint full ring under the part that is done, as CarPlay's Vocals button draws it. The part that
                    // is done pulses slowly, so a separation that moves it slowly never looks stalled.
                    Circle()
                        .stroke(Theme.ink.opacity(0.14), lineWidth: 3)
                        .padding(1.5)
                    Circle()
                        .trim(from: 0, to: max(0.03, progress))
                        .stroke(Theme.honeyText, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(1.5)
                        .phaseAnimator([false, true]) { arc, bright in
                            arc.opacity(bright ? 1 : 0.45)
                        } animation: { _ in .easeInOut(duration: 1.4) }
                        .animation(.linear(duration: 0.15), value: progress)
                }
            }
    }
}
