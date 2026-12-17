import SwiftUI

/// Tempo: one capsule with steps of 1% and 5% on each side of the BPM. A slide up or down on the BPM changes the speed
/// smoothly, 1% every 6 points, and a slide right or left does the same, with up and right for faster. A double tap
/// sets it back to 1x. A long press opens the tempo's menu (`TempoMenuItems`), with half time and double time for a
/// tempo that was read at the wrong octave. The speed shows in a pill at the top right, with the reset before it.
struct TempoSection: View {
    @Environment(AppModel.self) private var model
    /// A slide on the readout, from the moment it started.
    @State private var slide: Slide?
    /// A finger slides on the readout. The tempo's menu cancels the touch without an end, which would leave the slide lit
    /// and its start speed in place until this goes back to false.
    @GestureState private var sliding = false

    private struct Slide {
        /// The speed when the slide started.
        var speed: Double
        /// The finger went up or down first, so the slide counts only up and down from then on.
        var vertical: Bool
        /// Where along its axis the slide counts from, in points of the drag, with up and right positive.
        var anchor: CGFloat
    }

    /// How far a finger goes before a slide starts: as far as a long press may move before it gives up, so a touch that
    /// opens the tempo's menu never changes the speed, and a slide never opens the menu.
    private static let slop: CGFloat = 10

    var body: some View {
        let player = model.player
        let speed = player.speed
        let bpm = player.bpm
        let tone: Color? = speed < 0.999 ? Theme.slowerText : speed > 1.001 ? Theme.fasterText : nil
        VStack(spacing: 8) {
            HStack {
                SectionLabel(text: "Tempo")
                Spacer()
                HStack(spacing: 8) {
                    if abs(speed - 1) > 0.001 {
                        ResetButton(label: "Reset tempo") {
                            player.resetSpeed()
                            Haptics.tick()
                        }
                        .accessibilityIdentifier("resetTempo")
                        .transition(.scale.combined(with: .opacity))
                    }
                    if bpm != nil {
                        Text(Self.times(speed))
                            .font(Theme.font(13, .bold))
                            .monospacedDigit()
                            .foregroundStyle(tone ?? Theme.ink)
                            // Whole beside the lock, which would otherwise squeeze 0.9x into an ellipsis.
                            .fixedSize()
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(speed < 0.999 ? Theme.slowerTint : speed > 1.001 ? Theme.fasterTint : Theme.fill, in: .capsule)
                            .accessibilityIdentifier("speedPill")
                    }
                    // At the end of the row, after the pill, so the lock doesn't move when the pill shows. It shows
                    // only for a changed tempo, or while it is on, so it can be turned off at the song's tempo.
                    if abs(speed - 1) > 0.001 || player.keepTempo {
                        LockToggle(title: "Lock tempo", isOn: player.keepTempo, small: true) {
                            player.toggleKeepTempo()
                            Haptics.tick()
                        }
                        .accessibilityIdentifier("keepTempo")
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.snappy(duration: 0.2), value: abs(speed - 1) > 0.001)
                .animation(.snappy(duration: 0.2), value: player.keepTempo)
            }
            .frame(minHeight: 30)
            .padding(.horizontal, 2)

            WeightedRow(weights: [1, 1, 1.7, 1, 1], spacing: 3) {
                step(-5, label: "5% slower")
                step(-1, label: "1% slower")
                value(speed: speed, bpm: bpm, tone: tone)
                step(1, label: "1% faster")
                step(5, label: "5% faster")
            }
            .padding(4)
            .frame(height: 52)
            .background(Theme.fill, in: .rect(cornerRadius: 18, style: .continuous))
        }
    }

    /// A speed as a multiple of the song's tempo: 0.9x, 1x, 1.25x.
    static func times(_ speed: Double) -> String {
        var text = String(format: "%.2f", speed)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "x"
    }

    private func step(_ percent: Int, label: String) -> some View {
        let player = model.player
        let disabled = percent < 0 ? player.speed <= 0.5 + 0.001 : player.speed >= 1.5 - 0.001
        return Button {
            player.setSpeed(player.speed + Double(percent) / 100)
            Haptics.tick()
        } label: {
            Text(percent < 0 ? "−\(-percent)" : "+\(percent)")
                .font(Theme.font(15, .heavy))
                .monospacedDigit()
                .foregroundStyle(percent < 0 ? Theme.slowerText : Theme.fasterText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(percent < 0 ? Theme.slowerTint : Theme.fasterTint, in: .rect(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(label)
        .accessibilityIdentifier("tempo\(percent > 0 ? "+" : "")\(percent)")
    }

    private func value(speed: Double, bpm: Double?, tone: Color?) -> some View {
        let player = model.player
        return HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let bpm {
                Text("\(Int((bpm * speed).rounded()))")
                    .font(Theme.font(24, .heavy))
                    .foregroundStyle(tone ?? Theme.ink)
                    .contentTransition(.numericText())
                Text("BPM")
                    .font(Theme.font(12, .bold))
                    .foregroundStyle(Theme.muted.opacity(0.8))
            } else {
                Text(Self.times(speed))
                    .font(Theme.font(24, .heavy))
                    .foregroundStyle(tone ?? Theme.ink)
            }
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(slide != nil ? Theme.fill : .clear, in: .rect(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            player.resetSpeed()
            Haptics.tick()
        }
        .gesture(
            DragGesture(minimumDistance: Self.slop)
                .updating($sliding) { _, sliding, _ in sliding = true }
                .onChanged { drag in
                    let up = -drag.translation.height, right = drag.translation.width
                    if slide == nil {
                        // The way the finger went first decides the axis for the rest of the slide. It counts from the
                        // slop on, so the speed doesn't jump when the slide starts.
                        let vertical = abs(up) > abs(right)
                        let along = vertical ? up : right
                        slide = Slide(speed: player.speed, vertical: vertical, anchor: max(-Self.slop, min(Self.slop, along)))
                    }
                    guard let current = slide else { return }
                    let moved = (current.vertical ? up : right) - current.anchor
                    let next = (max(0.5, min(1.5, current.speed + moved / 600)) * 100).rounded() / 100
                    if abs(next - player.speed) > 0.001 {
                        player.setSpeed(next)
                        Haptics.tick()
                    }
                }
                .onEnded { _ in slide = nil }
        )
        .onChange(of: sliding) { _, sliding in if !sliding { slide = nil } }
        // A long press opens the tempo's menu, only for a song with a BPM.
        .contentShape(.contextMenuPreview, .rect(cornerRadius: 14, style: .continuous))
        .contextMenu {
            if bpm != nil { TempoMenuItems() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tempo")
        .accessibilityValue(bpm.map { "\(Int(($0 * speed).rounded())) BPM, \(Self.times(speed))" } ?? Self.times(speed))
        .accessibilityIdentifier("tempo")
        .accessibilityAction(named: "Half time") { player.scaleBPM(up: false) }
        .accessibilityAction(named: "Double time") { player.scaleBPM(up: true) }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.setSpeed(player.speed + 0.01)
            case .decrement: player.setSpeed(player.speed - 0.01)
            @unknown default: break
            }
        }
    }
}

/// The tempo's menu, which a long press on the BPM opens: half time and double time, for a tempo that was read at the
/// wrong octave. Each row shows the BPM that it sets, at the speed that plays, and the tempo that plays stays. A row
/// that would leave 20 to 500 BPM is dimmed.
struct TempoMenuItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let player = model.player
        row("Half time", up: false, systemImage: "arrow.down", player: player)
        row("Double time", up: true, systemImage: "arrow.up", player: player)
    }

    private func row(_ title: LocalizedStringKey, up: Bool, systemImage: String, player: Player) -> some View {
        let scaled = player.scaledBPM(up: up)
        return Button {
            withAnimation(.snappy(duration: 0.25)) { player.scaleBPM(up: up) }
            Haptics.tick()
        } label: {
            Text(title)
            if let scaled { Text("\(Int((scaled * player.speed).rounded())) BPM") }
            Image(systemName: systemImage)
        }
        .disabled(scaled == nil)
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
