import SwiftUI

/// The timing of the lyrics, in the middle of the top row while they show: − and + move the lines a quarter of a second
/// for each press and keep moving them while held, and a tap on the value between them puts the lines back.
///
/// It is small and faint until a press wakes it, and for a few seconds after the last one. A press on − or + moves the
/// lines at once either way, but the first tap on the value only wakes it: a reset reaches every device, so it takes a
/// tap on a value that shows its reset arrow.
struct LyricsTimingStepper: View {
    @Environment(AppModel.self) private var model
    /// After each press, for a row that hides the control once the presses rest.
    var pressed: () -> Void = {}
    /// On glass of its own over the backdrop, or on a plain fill in a panel that is glass already.
    var glass = true
    /// One of the three controls under tall lyrics, which doesn't fade while it rests.
    var cell = false
    /// − or + is about to move the lines, before its first step.
    var stepping: (() -> Void)?
    @State private var awake: Bool
    @State private var sleeping: Task<Void, Never>?
    @State private var holding: Task<Void, Never>?

    init(awake: Bool = false, glass: Bool = true, cell: Bool = false, stepping: (() -> Void)? = nil, pressed: @escaping () -> Void = {}) {
        _awake = State(initialValue: awake || PlayerTestHooks.opensTiming)
        self.glass = glass
        self.cell = cell
        self.stepping = stepping
        self.pressed = pressed
    }

    /// How long it stays awake after the last press.
    static let rest = Duration.seconds(5)

    private var shift: Double { model.lyricsTiming?.shift ?? 0 }

    var body: some View {
        HStack(spacing: 0) {
            step("minus", label: "Earlier", by: -LyricsShift.step)
                .accessibilityIdentifier("lyricsEarlier")
            Button {
                if awake, shift != 0 {
                    Haptics.tap()
                    model.setLyricsShift(0)
                }
                wake()
            } label: {
                if cell {
                    LyricsCellValue(name: Text("Timing")) { value.font(Theme.font(15, .bold)) }
                } else {
                    VStack(spacing: 0) {
                        Text("Lyrics timing")
                            .font(Theme.font(9.5, .semibold))
                            .foregroundStyle(Theme.muted)
                        value.font(Theme.font(13, .bold))
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(minWidth: 52, idealWidth: 66, maxWidth: 66, minHeight: 44)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(awake && shift != 0 ? "Reset lyrics timing" : "Lyrics timing")
            .accessibilityValue(LyricsShift.label(shift))
            .accessibilityIdentifier("lyricsTiming")
            step("plus", label: "Later", by: LyricsShift.step)
                .accessibilityIdentifier("lyricsLater")
        }
        .frame(maxWidth: cell ? .infinity : nil)
        .opacity(awake || cell ? 1 : 0.55)
        .background {
            if cell {
                EmptyView()
            } else if awake, glass {
                Color.clear.faceGlass(.regular, in: .capsule).transition(.opacity)
            } else {
                Capsule().fill(Theme.fill.opacity(awake ? 1 : 0.4)).transition(.opacity)
            }
        }
        // It keeps its place in the row at either size.
        .scaleEffect(awake || cell ? 1 : 0.82)
        .dynamicTypeSize(...DynamicTypeSize.large)
        .animation(.snappy(duration: 0.2), value: shift)
        .animation(.smooth(duration: 0.3), value: awake)
        .onDisappear {
            holding?.cancel()
            sleeping?.cancel()
        }
    }

    private var value: some View {
        HStack(spacing: 3) {
            Text(LyricsShift.label(shift))
                .monospacedDigit()
                .contentTransition(.numericText(value: shift))
            if awake, shift != 0 { Image(systemName: "arrow.counterclockwise").font(.system(size: 8.5, weight: .heavy)).foregroundStyle(Theme.muted) }
        }
        .foregroundStyle(Theme.ink)
    }

    private func wake() {
        awake = true
        sleeping?.cancel()
        sleeping = Task { @MainActor in
            try? await Task.sleep(for: Self.rest)
            if !Task.isCancelled { awake = false }
        }
        pressed()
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
        }, action: {
            stepping?()
            move(seconds)
        }) {
            if cell {
                LyricsCellGlyph(systemImage: symbol)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .frame(minWidth: 34, idealWidth: 44, maxWidth: 44, minHeight: 44)
                    // As easy to hit while it is drawn smaller.
                    .contentShape(Rectangle().inset(by: awake ? 0 : -5))
            }
        }
        .accessibilityLabel(label)
    }

    private func move(_ seconds: Double) {
        Haptics.tick()
        model.setLyricsShift(shift + seconds)
        wake()
    }
}

/// The timing between the tabs of a panel on the iPad and the lyrics under them. Its room stays while a song has no
/// lyrics to move, so the lyrics start at the same height for every song.
struct PanelLyricsTiming: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let shown = model.lyricsMark != nil
        LyricsTimingStepper(glass: false)
            .fixedSize()
            .frame(maxWidth: .infinity)
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
    }
}

/// The middle of the top row: the title when it sits there, and the timing of the lyrics while they show. Beside a
/// title, the timing is a clock that opens it in the title's place, until the presses rest for a few seconds.
struct TopRowMiddle: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let titled: Bool
    let busy: Bool
    /// Off over tall lyrics, which have the timing under them.
    var timing = true
    @State private var open = PlayerTestHooks.opensTiming
    @State private var closing: Task<Void, Never>?

    var body: some View {
        let timed = timing && ui.lyricsViews > 0 && model.lyricsMark != nil && !busy && ui.notes == nil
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
                LyricsTimingStepper(awake: titled, pressed: closeSoon)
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
            try? await Task.sleep(for: LyricsTimingStepper.rest)
            if !Task.isCancelled { open = false }
        }
    }
}
