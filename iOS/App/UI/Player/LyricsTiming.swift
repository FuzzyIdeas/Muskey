import SwiftUI

/// The timing of the lyrics, first in the row under them: a clock pill, with the shift once the lines were moved. A tap
/// opens Earlier and Later in place of the row, which move the lines a quarter of a second for each press and keep
/// moving them while held.
struct LyricsTimingGroup: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    /// The clock stays beside a shift.
    let clock: Bool
    @Binding var open: Bool

    private var shift: Double { model.lyricsShiftKept ?? 0 }

    var body: some View {
        Group {
            if open { stepper } else { pill }
        }
        .font(Theme.font(12, .bold))
        .fixedSize()
        .transition(.opacity)
    }

    private var pill: some View {
        Button { show(true) } label: {
            HStack(spacing: 4) {
                if clock || shift == 0 { Image(systemName: "clock").font(.system(size: 10.5, weight: .heavy)) }
                if shift != 0 { Text(LyricsShift.label(shift)).monospacedDigit() }
            }
            .foregroundStyle(shift == 0 ? Theme.muted : Theme.ink.opacity(0.85))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.22), lineWidth: 1))
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Timing")
        .accessibilityValue(LyricsShift.label(shift))
        .accessibilityIdentifier("lyricsTiming")
    }

    private var stepper: some View {
        HStack(spacing: 6) {
            step("Earlier", by: -LyricsShift.step)
            ZStack {
                // The room of the widest value, so the buttons stay under the finger.
                Text("+00.25 s").hidden()
                Text(LyricsShift.label(shift))
                    .contentTransition(.numericText(value: shift))
                    .accessibilityIdentifier("lyricsTimingValue")
            }
            .monospacedDigit()
            .foregroundStyle(shift == 0 ? Theme.muted : Theme.ink)
            step("Later", by: LyricsShift.step)
            symbol("arrow.counterclockwise", label: "Reset timing", id: "lyricsTimingReset") {
                Haptics.tap()
                model.setLyricsShift(0)
            }
            .disabled(shift == 0)
            .opacity(shift == 0 ? 0.35 : 1)
            symbol("checkmark", label: "Close timing", id: "lyricsTimingClose") { show(false) }
        }
        .animation(.snappy(duration: 0.2), value: shift)
    }

    private func step(_ title: LocalizedStringKey, by seconds: Double) -> some View {
        Button {
            guard !ui.lyricsJustDragged else { return }
            Haptics.tick()
            model.setLyricsShift(shift + seconds)
        } label: {
            Text(title)
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(Theme.ink.opacity(0.12)).background(.ultraThinMaterial, in: .capsule))
                .frame(height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .accessibilityIdentifier(seconds < 0 ? "lyricsEarlier" : "lyricsLater")
    }

    private func symbol(_ name: String, label: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button {
            guard !ui.lyricsJustDragged else { return }
            action()
        } label: {
            Image(systemName: name)
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(Theme.ink)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Theme.ink.opacity(0.08)))
                .frame(height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func show(_ shown: Bool) {
        guard !ui.lyricsJustDragged else { return }
        Haptics.tap()
        withAnimation(.smooth(duration: 0.25)) { open = shown }
    }
}
