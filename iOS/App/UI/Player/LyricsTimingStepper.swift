import SwiftUI

/// The timing of the lyrics, in the middle of the top row while they show: − and + move the lines a quarter of a second
/// for each press and keep moving them while held, and a tap on the value between them puts the lines back.
struct LyricsTimingStepper: View {
    @Environment(AppModel.self) private var model
    /// After each press, for a row that hides the control once the presses rest.
    var pressed: () -> Void = {}
    @State private var holding: Task<Void, Never>?

    private var shift: Double { model.lyricsTiming?.shift ?? 0 }

    var body: some View {
        HStack(spacing: 0) {
            step("minus", label: "Earlier", by: -LyricsShift.step)
                .accessibilityIdentifier("lyricsEarlier")
            Button {
                guard shift != 0 else { return }
                Haptics.tap()
                model.setLyricsShift(0)
                pressed()
            } label: {
                VStack(spacing: 0) {
                    Text("Lyrics timing")
                        .font(Theme.font(9.5, .semibold))
                        .foregroundStyle(Theme.muted)
                    HStack(spacing: 3) {
                        Text(LyricsShift.label(shift))
                            .monospacedDigit()
                            .contentTransition(.numericText(value: shift))
                        if shift != 0 { Image(systemName: "arrow.counterclockwise").font(.system(size: 8.5, weight: .heavy)).foregroundStyle(Theme.muted) }
                    }
                    .font(Theme.font(13, .bold))
                    .foregroundStyle(Theme.ink)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(minWidth: 52, idealWidth: 66, maxWidth: 66, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(shift == 0 ? "Lyrics timing" : "Reset lyrics timing")
            .accessibilityValue(LyricsShift.label(shift))
            .accessibilityIdentifier("lyricsTiming")
            step("plus", label: "Later", by: LyricsShift.step)
                .accessibilityIdentifier("lyricsLater")
        }
        .faceGlass(.regular, in: .capsule)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .animation(.snappy(duration: 0.2), value: shift)
        .onDisappear { holding?.cancel() }
    }

    private func step(_ symbol: String, label: LocalizedStringKey, by seconds: Double) -> some View {
        PressButton(style: BareStyle(), touched: { down in
            holding?.cancel()
            guard down else { return }
            holding = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                while !Task.isCancelled {
                    move(seconds)
                    try? await Task.sleep(for: .milliseconds(120))
                }
            }
        }, action: { move(seconds) }) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.ink)
                .frame(minWidth: 34, idealWidth: 44, maxWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    private func move(_ seconds: Double) {
        Haptics.tick()
        model.setLyricsShift(shift + seconds)
        pressed()
    }
}

/// The middle of the top row: the title when it sits there, and the timing of the lyrics while they show. Beside a
/// title, the timing is a clock that opens it in the title's place, until the presses rest for a few seconds.
struct TopRowMiddle: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let titled: Bool
    let busy: Bool
    @State private var open = PlayerTestHooks.opensTiming
    @State private var closing: Task<Void, Never>?

    var body: some View {
        let timed = ui.lyricsViews > 0 && model.lyricsMark != nil && !busy && ui.notes == nil
        let stepper = timed && (!titled || open)
        let title = titled && !busy && !stepper
        ZStack {
            HStack(spacing: 4) {
                SongTitle(ui: ui, place: .top)
                if timed, titled {
                    PressButton(style: BareStyle(), action: {
                        Haptics.tap()
                        open = true
                        closeSoon()
                    }) {
                        Image(systemName: "clock")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.muted)
                            .frame(width: 32, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Lyrics timing")
                    .accessibilityIdentifier("lyricsTimingOpen")
                }
            }
            .opacity(title ? 1 : 0)
            .allowsHitTesting(title)
            .accessibilityHidden(!title)
            if stepper {
                LyricsTimingStepper(pressed: closeSoon)
                    .scratchHole()
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: stepper)
        .onChange(of: model.player.song?.id) { open = PlayerTestHooks.opensTiming }
    }

    private func closeSoon() {
        guard titled else { return }
        closing?.cancel()
        closing = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { open = false }
        }
    }
}
