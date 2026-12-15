import SwiftUI

/// Where the footer keeps room for the floating controls, so the screen can draw them there, above the lines.
struct SessionControlsSlot: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = nextValue() ?? value }
}

/// The session view's controls in one Liquid Glass button in the footer, beside Play. A tap grows Discard, Record,
/// Play, Sensitivity and Instruments above it, with the glass morphing between the shapes, like the controls on the songs
/// face. While instruments are detected a ring fills around the closed button, and a red dot shows that detecting
/// failed.
struct SessionControls: View {
    @Bindable var state: SessionState
    let snapshot: SessionSnapshot
    @Namespace private var glass
    @Namespace private var choice

    /// The height of a control, and the space between two of them.
    static let size: CGFloat = 48
    static let spacing: CGFloat = 10

    var body: some View {
        GlassEffectContainer(spacing: Self.spacing) {
            VStack(alignment: .trailing, spacing: Self.spacing) {
                if state.controlsOpen {
                    if state.canDiscard { discard }
                    record
                    scope
                    sensitivity
                    SessionInstrumentsButton(state: state, snapshot: snapshot, glass: glass)
                }
                toggle
            }
        }
    }

    private var toggle: some View {
        let open = state.controlsOpen
        let failed = state.studio.instrumentListening == .failed
        let progress = sessionInstrumentsProgress(state)
        return Button {
            Haptics.tap()
            state.setControls(open: !open)
        } label: {
            Image(systemName: open ? "xmark" : "ellipsis")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Self.size, height: Self.size)
                .overlay {
                    if !open { SessionProgressRing(progress: progress) }
                }
                .overlay(alignment: .topTrailing) {
                    if failed, !open {
                        Circle()
                            .fill(Theme.failed)
                            .frame(width: 9, height: 9)
                            .padding(1.5)
                            .background(Theme.background, in: .circle)
                            .offset(x: -6, y: 6)
                            .transition(.scale.combined(with: .opacity))
                            .accessibilityIdentifier("session-controls-badge")
                    }
                }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .glassEffectID("toggle", in: glass)
        .accessibilityLabel(open ? "Close controls" : "Controls")
        .accessibilityValue(open ? "" : failed ? "Could not detect instruments"
            : progress.map { "Detecting instruments, \(Int(($0 * 100).rounded()))%" } ?? "")
        .accessibilityIdentifier("session-controls")
    }

    /// What Play plays and the lines show: the whole recording, or only its enabled parts. Two buttons that are as wide
    /// as their names, because a segmented Picker gives both segments the width of the longer name, and the pair then
    /// doesn't fit beside the screen's edge on a small phone.
    private var scope: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Play")
                .themeFont(11, .semibold)
                .foregroundStyle(Theme.muted)
                .padding(.leading, 12)
                .accessibilityHidden(true)
            HStack(spacing: 2) {
                ForEach(SessionScope.allCases) { option in
                    let on = state.scope == option
                    Button {
                        guard !on else { return }
                        Haptics.tick()
                        withAnimation(UIAccessibility.isReduceMotionEnabled ? .easeInOut(duration: 0.15) : .snappy(duration: 0.25)) {
                            state.scope = option
                        }
                    } label: {
                        Text(option.label)
                            .themeFont(14, .semibold)
                            .foregroundStyle(on ? Theme.ink : Theme.muted)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background {
                                if on {
                                    Capsule()
                                        .fill(Theme.card)
                                        .shadow(color: Theme.shadow, radius: 3, y: 1)
                                        .matchedGeometryEffect(id: "picked", in: choice)
                                }
                            }
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("session-scope-\(option.rawValue)")
                }
            }
        }
        .padding(.top, 6)
        .padding([.horizontal, .bottom], 5)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .glassEffectID("scope", in: glass)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Play")
        .accessibilityIdentifier("session-scope")
    }

    /// Where to record more: from the end, or from the playhead with Overdub or Replace. Each button closes the session
    /// view and records on the recording screen.
    private var record: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Circle()
                    .fill(Theme.failed)
                    .frame(width: 6, height: 6)
                Text("Record")
                    .themeFont(11, .semibold)
                    .foregroundStyle(Theme.muted)
            }
            .padding(.leading, 12)
            .accessibilityHidden(true)
            HStack(spacing: 4) {
                ForEach(SessionRecord.allCases) { how in
                    Button {
                        Haptics.tap()
                        state.closeControls()
                        state.record(how)
                    } label: {
                        Text(how.label)
                            .themeFont(14, .semibold)
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(Theme.fill, in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(how == .end ? "Record at the end" : how.label)
                    .accessibilityIdentifier("session-record-\(how.rawValue)")
                }
            }
        }
        .padding(.top, 6)
        .padding([.horizontal, .bottom], 5)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .glassEffectID("record", in: glass)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Record")
        .accessibilityIdentifier("session-record")
    }

    /// Drops the changes since the last Save, or the whole recording when it was never saved, and closes the screen.
    private var discard: some View {
        Button {
            Haptics.tap()
            state.closeControls()
            state.discard()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "trash")
                    .font(.system(size: 16, weight: .semibold))
                Text("Discard")
                    .themeFont(15, .semibold)
            }
            .foregroundStyle(Theme.redText)
            .padding(.horizontal, 16)
            .frame(height: Self.size)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(Theme.redTint).interactive(), in: .capsule)
        .glassEffectID("discard", in: glass)
        .accessibilityIdentifier("session-discard")
    }

    private var sensitivity: some View {
        let on = state.showSensitivity
        return Button {
            Haptics.tap()
            state.showSensitivity.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .semibold))
                Text("Sensitivity")
                    .themeFont(15, .semibold)
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 16)
            .frame(height: Self.size)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(on ? .regular.tint(Theme.honeyTint).interactive() : .regular.interactive(), in: .capsule)
        .glassEffectID("sensitivity", in: glass)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("session-sensitivity")
    }
}

/// While the floating controls are open, a tap or a drag anywhere else on the session view closes them.
struct SessionControlsCatcher: View {
    let state: SessionState

    var body: some View {
        if state.controlsOpen {
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { state.closeControls() }
                .gesture(DragGesture(minimumDistance: 6).onChanged { _ in state.closeControls() })
                .accessibilityHidden(true)
        }
    }
}
