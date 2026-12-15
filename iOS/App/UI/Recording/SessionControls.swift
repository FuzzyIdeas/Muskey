import SwiftUI

/// Where the footer keeps room for the floating controls, so the screen can draw them there, above the lines.
struct SessionControlsSlot: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = nextValue() ?? value }
}

/// The session view's controls in one Liquid Glass button in the footer, beside Play. A tap grows All | Enabled,
/// Sensitivity and Instruments above it, with the glass morphing between the shapes, like the controls on the songs
/// face. While instruments are detected a ring fills around the closed button, and a red dot shows that detecting
/// failed.
struct SessionControls: View {
    @Bindable var state: SessionState
    let snapshot: SessionSnapshot
    @Namespace private var glass

    /// The height of a control, and the space between two of them.
    static let size: CGFloat = 48
    static let spacing: CGFloat = 10

    var body: some View {
        GlassEffectContainer(spacing: Self.spacing) {
            VStack(alignment: .trailing, spacing: Self.spacing) {
                if state.controlsOpen {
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

    /// All shows the whole recording and plays it, Enabled only the enabled parts.
    private var scope: some View {
        Picker("Play", selection: $state.scope) {
            ForEach(SessionScope.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .padding(.horizontal, 6)
        .frame(height: Self.size)
        .glassEffect(.regular, in: .capsule)
        .glassEffectID("scope", in: glass)
        .accessibilityIdentifier("session-scope")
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
