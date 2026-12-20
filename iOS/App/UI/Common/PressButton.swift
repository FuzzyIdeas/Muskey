import SwiftUI

/// A button that acts the moment a finger lands on it, instead of when it lifts.
///
/// Every control whose tap means one thing only acts on the press: nothing that happens after the finger lands can
/// change what the tap does. That rules out a control with a double tap, a hold that does something else, or a swipe of
/// its own, and every control inside a scroll view, where the first moment of a touch can still become a scroll. Those
/// keep SwiftUI's `Button`, which acts on the lift. A hold that only adds to the tap, as an octave adds to Key up's
/// semitone, still acts on the press and finishes the rest when the hold is recognised.
///
/// It is still a `Button`, so VoiceOver, Full Keyboard Access and UI tests reach it as one, and a drag that starts on it
/// still reaches the gestures around it. The style shows the press as before; `PressFiring` runs the action when the
/// style sees the press begin, and the Button's own action, which comes on the lift, only runs when no press came
/// before it, as from VoiceOver or a keyboard.
struct PressButton<Label: View, Style: ButtonStyle>: View {
    let style: Style
    /// A finger went down on the button, or lifted from it.
    var touched: ((Bool) -> Void)?
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var latch = PressLatch()

    init(style: Style, touched: ((Bool) -> Void)? = nil, action: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.style = style
        self.touched = touched
        self.action = action
        self.label = label()
    }

    var body: some View {
        Button {
            if !latch.acted() { action() }
        } label: {
            label
        }
        .buttonStyle(PressFiring(base: style, latch: latch, touched: touched, action: action))
    }
}

/// The base style's look, with the action run as the press begins.
private struct PressFiring<Base: ButtonStyle>: ButtonStyle {
    let base: Base
    let latch: PressLatch
    let touched: ((Bool) -> Void)?
    let action: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        base.makeBody(configuration: configuration)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed {
                    latch.pressed()
                    action()
                } else {
                    latch.lifted()
                }
                touched?(pressed)
            }
    }
}

/// Whether the press already ran the action that the Button's own action would run again on the lift. A press that
/// slid off the button never gets that lift, so a press counts only while its lift is under a second old: VoiceOver
/// and the keyboard, which press nothing, still act.
@MainActor private final class PressLatch {
    private var pressedAt: Date?
    private var liftedAt: Date?

    func pressed() {
        pressedAt = .now
        liftedAt = nil
    }

    func lifted() { liftedAt = .now }

    /// The press ran the action, so the Button's action on the lift is skipped. Clears the press either way.
    func acted() -> Bool {
        defer { pressedAt = nil }
        guard pressedAt != nil else { return false }
        return liftedAt.map { Date.now.timeIntervalSince($0) < 1 } ?? true
    }
}

/// A style that leaves the label as it is, for a button whose background shows the press itself, like interactive glass.
struct BareStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
