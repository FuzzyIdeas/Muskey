import SwiftUI

/// Done: a card over the dock with the rest of the screen blurred. The name that Save gives the file, the recording's
/// waveform with two trim handles, the trim's ends with Auto trim between them, the key, tempo and length, then
/// Discard, Keep recording and Save in one row.
struct RecordingDoneSheet: View {
    let state: RecordingScreenState
    @State private var name = ""
    @FocusState private var editing: Bool

    var body: some View {
        let studio = state.studio
        GeometryReader { space in
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()
                    .onTapGesture { editing = false }
                    .accessibilityHidden(true)
                VStack(spacing: 12) {
                    nameField
                    TrimWave(studio: studio)
                        .frame(height: 64)
                    trimPills(studio)
                    infoPills(studio)
                    HStack(spacing: 8) {
                        SheetButton(title: "Discard", icon: "trash", tint: Theme.redTint, ink: Theme.redText, identifier: "rec-done-discard") {
                            state.discard()
                        }
                        SheetButton(title: "Keep recording", icon: "record.circle", tint: Theme.fill, ink: Theme.ink, identifier: "rec-keep") {
                            editing = false
                            withAnimation(.snappy(duration: 0.3)) { state.showDone = false }
                        }
                        saveButton(studio)
                    }
                }
                .padding(16)
                .background(Theme.card, in: .rect(cornerRadius: 28, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Theme.cardLine, lineWidth: 1) }
                .shadow(color: Theme.shadow, radius: 18, y: 6)
                .padding(.horizontal, 10)
                .padding(.bottom, editing ? 8 : 12 + space.safeAreaInsets.bottom * 0.6)
            }
            .ignoresSafeArea(edges: editing ? [] : .bottom)
        }
        .onAppear { name = studio.name }
        .accessibilityAction(.escape) { withAnimation(.snappy(duration: 0.3)) { state.showDone = false } }
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Name")
                .font(Theme.font(12, .bold))
                .foregroundStyle(Theme.muted.opacity(0.8))
                .accessibilityHidden(true)
            TextField(state.studio.name, text: $name)
                .font(Theme.font(16, .bold))
                .foregroundStyle(Theme.ink)
                .submitLabel(.done)
                .focused($editing)
                .accessibilityLabel("Name")
                .accessibilityIdentifier("rec-name")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.fill, in: .rect(cornerRadius: 14, style: .continuous))
        .contentShape(.rect(cornerRadius: 14))
        .onTapGesture { editing = true }
    }

    /// The trim's start and end, with Auto trim between them.
    private func trimPills(_ studio: RecordingStudio) -> some View {
        let trim = studio.trim ?? 0 ... studio.duration
        return HStack(spacing: 6) {
            Pill(text: RecordingText.tenths(trim.lowerBound))
                .accessibilityIdentifier("rec-trim-from")
            Spacer(minLength: 0)
            Button {
                Haptics.tick()
                withAnimation(.snappy(duration: 0.25)) { studio.trim = studio.autoTrim() }
            } label: {
                Text("Auto trim")
                    .font(Theme.font(13, .heavy))
                    .foregroundStyle(Theme.honeyText)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Theme.honeyTint, in: .capsule)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("rec-autotrim")
            Spacer(minLength: 0)
            Pill(text: RecordingText.tenths(trim.upperBound))
                .accessibilityIdentifier("rec-trim-to")
        }
    }

    /// The key, the tempo and the length that Save keeps: the kept parts, or the whole trim when no lane keeps a part.
    private func infoPills(_ studio: RecordingStudio) -> some View {
        let trim = studio.trim ?? 0 ... studio.duration
        let kept = studio.kept
        let length = kept.isEmpty ? trim.upperBound - trim.lowerBound : kept.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
        return HStack(spacing: 6) {
            if let key = RecordingText.key(studio.key) {
                Pill(text: key, tint: Theme.honeyTint)
            }
            if let bpm = RecordingText.bpm(studio.bpm) {
                Pill(text: bpm)
            }
            Pill(text: timeText(length))
                .accessibilityIdentifier("rec-done-length")
        }
        .frame(maxWidth: .infinity)
    }

    /// Save in honey, or red with Retry after a save that failed, with an ✕ in its corner to put it back.
    @ViewBuilder
    private func saveButton(_ studio: RecordingStudio) -> some View {
        let failed: Bool = if case .saveFailed = studio.failure { true } else { false }
        SheetButton(title: failed ? "Retry" : "Save", icon: failed ? "arrow.clockwise" : "square.and.arrow.down",
                    tint: failed ? Theme.redTint : Color(Theme.honey), ink: failed ? Theme.redText : Color(Theme.honeyInk),
                    identifier: "rec-save", busy: state.saving) {
            editing = false
            Task { @MainActor in await state.save(name: name) }
        }
        .overlay(alignment: .topTrailing) {
            if failed {
                Button {
                    studio.dismissFailure()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(Theme.redText)
                        .frame(width: 20, height: 20)
                        .background(Theme.card, in: .circle)
                        .overlay { Circle().strokeBorder(Theme.redTint, lineWidth: 1) }
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .offset(x: 14, y: -14)
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("rec-save-dismiss")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: failed)
    }
}

/// One of the Done sheet's three buttons, which share a row: an icon over its name, so each one is found at a glance.
private struct SheetButton: View {
    let title: String
    let icon: String
    let tint: Color
    let ink: Color
    let identifier: String
    var busy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .frame(height: 22)
                // 12 points keeps Keep recording whole inside a third of the row on a 393 point wide iPhone, with the
                // padding clear of the rounded corners.
                Text(title)
                    .font(Theme.font(12, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 8)
            .foregroundStyle(ink)
            .opacity(busy ? 0.5 : 1)
            .frame(maxWidth: .infinity)
            .frame(height: 60)
            .background(tint, in: .rect(cornerRadius: 18, style: .continuous))
            .contentShape(.rect(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(busy)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(identifier)
    }
}

/// The whole recording's waveform with the trim's two handles, in the colours of the kinds heard: the parts outside
/// the trim are faded, the parts that Save leaves out are dimmed, and a handle slides its end, keeping half a second
/// between the two. A tap on a part plays it with the playhead over it, and a second tap on the part stops it.
struct TrimWave: View {
    let studio: RecordingStudio
    @State private var moving: (end: StudioWaveModel.LoopEnd, from: TimeInterval)?
    /// The part that a tap started, while it plays.
    @State private var playing: ClosedRange<TimeInterval>?
    /// Where the recording stopped, before the first part played. Keep recording records on from there, not from where
    /// a part stopped.
    @State private var resumeAt: TimeInterval?

    static let handle: CGFloat = 14

    var body: some View {
        GeometryReader { box in
            let duration = max(0.001, studio.duration)
            let width = box.size.width - Self.handle * 2
            let trim = studio.trim ?? 0 ... duration
            let x = { (t: TimeInterval) in Self.handle + CGFloat(t / duration) * width }
            let kept = studio.kept
            // The mix: each column in the kind of the loudest lane there, and the parts kept by any lane behind them.
            let analyses = studio.lanes.compactMap { studio.analysis(of: $0.id) }
            let kinds = analyses.isEmpty ? nil : KindRow(analyses, regions: kept)
            let plays = playing != nil && studio.state == .playing
            ZStack(alignment: .topLeading) {
                if plays, let playing {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Theme.honeyTint)
                        .frame(width: max(4, x(playing.upperBound) - x(playing.lowerBound)), height: box.size.height)
                        .offset(x: x(playing.lowerBound))
                        .allowsHitTesting(false)
                }
                TimelineView(.animation(paused: !plays)) { context in
                    StudioWaveCanvas(studio: studio, rows: [nil], kinds: [kinds], span: duration, position: plays ? studio.position : 0,
                                     gap: 0, date: context.date, trim: trim, kept: kept, edges: false, showsPlayhead: plays)
                }
                .frame(width: width, height: box.size.height)
                .offset(x: Self.handle)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    let t = Double(tap.location.x / max(1, width)) * duration
                    toggle(Self.part(at: t, kept: kept, trim: trim))
                })
                .accessibilityElement()
                .accessibilityLabel("Recording")
                .accessibilityValue(plays ? "Playing" : "")
                .accessibilityIdentifier("rec-done-wave")
                .accessibilityAction(named: plays ? "Stop" : "Play") {
                    toggle(Self.part(at: kept.first?.lowerBound ?? trim.lowerBound, kept: kept, trim: trim))
                }
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color(Theme.honey), lineWidth: 2)
                    .frame(width: max(4, x(trim.upperBound) - x(trim.lowerBound)) + Self.handle * 2, height: box.size.height)
                    .offset(x: x(trim.lowerBound) - Self.handle)
                    .allowsHitTesting(false)
                handle(.start, at: x(trim.lowerBound) - Self.handle, height: box.size.height, trim: trim, width: width, duration: duration)
                handle(.end, at: x(trim.upperBound), height: box.size.height, trim: trim, width: width, duration: duration)
            }
        }
        // A part that a tap started stops when the trim changes under it, and when the panel closes (Keep recording).
        .onChange(of: studio.trim) { stopPart() }
        .onDisappear {
            stopPart()
            if let resumeAt { studio.seek(to: resumeAt) }
        }
    }

    private func stopPart() {
        guard playing != nil else { return }
        if studio.state == .playing { studio.pause() }
        playing = nil
    }

    private func handle(_ end: StudioWaveModel.LoopEnd, at x: CGFloat, height: CGFloat, trim: ClosedRange<TimeInterval>,
                        width: CGFloat, duration: TimeInterval) -> some View {
        let time = end == .start ? trim.lowerBound : trim.upperBound
        return UnevenRoundedRectangle(topLeadingRadius: end == .start ? 8 : 0, bottomLeadingRadius: end == .start ? 8 : 0,
                                      bottomTrailingRadius: end == .end ? 8 : 0, topTrailingRadius: end == .end ? 8 : 0,
                                      style: .continuous)
            .fill(Color(Theme.honey))
            .overlay {
                Capsule().fill(Color(Theme.honeyInk).opacity(0.55)).frame(width: 3, height: 18)
            }
            .frame(width: Self.handle, height: height)
            .contentShape(Rectangle().inset(by: -12))
            .offset(x: x)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if moving?.end != end { moving = (end, time) }
                        guard let moving else { return }
                        let t = moving.from + Double(value.translation.width / max(1, width)) * duration
                        move(end, to: t, trim: studio.trim ?? 0 ... duration, duration: duration)
                    }
                    .onEnded { _ in
                        moving = nil
                        Haptics.tick()
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(end == .start ? "Trim start" : "Trim end")
            .accessibilityValue(RecordingText.tenths(time))
            .accessibilityIdentifier(end == .start ? "rec-trim-start" : "rec-trim-end")
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 0.5 : -0.5
                move(end, to: time + step, trim: trim, duration: duration)
            }
    }

    /// Plays a part, or stops it when it's the part that plays.
    private func toggle(_ part: ClosedRange<TimeInterval>) {
        Haptics.tap()
        if studio.state == .playing, playing == part {
            studio.pause()
            playing = nil
            return
        }
        if resumeAt == nil { resumeAt = studio.position }
        studio.play(only: [part], from: nil)
        playing = part
    }

    /// The part under a time: a part that Save keeps, or the run between two of them, inside the trim. The whole trim
    /// when nothing is kept.
    static func part(at time: TimeInterval, kept: [ClosedRange<TimeInterval>], trim: ClosedRange<TimeInterval>) -> ClosedRange<TimeInterval> {
        let inside = kept.compactMap { part -> ClosedRange<TimeInterval>? in
            let low = max(part.lowerBound, trim.lowerBound), high = min(part.upperBound, trim.upperBound)
            return high > low ? low ... high : nil
        }
        let t = min(trim.upperBound, max(trim.lowerBound, time))
        if let hit = inside.first(where: { $0.contains(t) }) { return hit }
        let before = inside.last { $0.upperBound <= t }?.upperBound ?? trim.lowerBound
        let after = inside.first { $0.lowerBound >= t }?.lowerBound ?? trim.upperBound
        return before ... max(after, before + 0.01)
    }

    private func move(_ end: StudioWaveModel.LoopEnd, to time: TimeInterval, trim: ClosedRange<TimeInterval>, duration: TimeInterval) {
        let next: ClosedRange<TimeInterval> = switch end {
        case .start: max(0, min(time, trim.upperBound - 0.5)) ... trim.upperBound
        case .end: trim.lowerBound ... min(duration, max(time, trim.lowerBound + 0.5))
        }
        studio.trim = next.lowerBound <= 0.001 && next.upperBound >= duration - 0.001 ? nil : next
    }
}
