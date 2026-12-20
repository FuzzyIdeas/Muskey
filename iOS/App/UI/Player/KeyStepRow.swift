import SwiftUI

/// The row under the title: Key down, the key that plays and Key up, as large round buttons that are easy to hit
/// without looking. On the lyrics face, Back 30 seconds and Forward 30 seconds take the two ends of the row for singing
/// along. On the record face their places stay empty, so the three key buttons don't move when the face turns.
///
/// Under the record the row is faint and a little smaller (`quiet`), since Now Playing reads best as the record and the
/// title alone. A finger on any of its buttons brings it up at once, and it fades back 3 seconds after the last finger
/// lifts (`PlayerUI.keyRowAwake`). VoiceOver always gets the full row.
///
/// A tap on Key down or Key up steps a semitone and a hold an octave, as ↓ and ↑ do on the Mac. A double tap on the key
/// sets the song back to its key, and a long press on it turns Lock key on or off. The key's menu opens with a long
/// press on the ring.
struct KeyStepRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let ui: PlayerUI
    /// The lyrics show on the disc, so Back 30 seconds and Forward 30 seconds show at the ends of the row.
    var singing = false
    /// Faint and smaller while no finger is on it. Off under the lyrics, where the row is for singing along, and in the
    /// tour, where the row is what the card shows.
    var quiet = true

    var body: some View {
        let player = model.player
        let none = player.song == nil
        // Without a song the record face shows no row at all, as the old key pill row showed nothing.
        let hidden = none && quiet && !singing
        let faint = quiet && !singing && !ui.keyRowAwake && !voiceOver
        HStack(spacing: 0) {
            Group {
                seconds("gobackward.30", label: "Back 30 seconds", identifier: "back30", by: -30)
                SingButton(systemImage: "minus", label: "Key down", identifier: "keyDown", touched: touched, hold: { octave(-1) }) { step(-1) }
                    .disabled(none || player.semitones <= -12)
                    .accessibilityAction(named: "Octave down") { octave(-1) }
                KeyCircle(ui: ui, touched: touched)
                    .disabled(none)
                SingButton(systemImage: "plus", label: "Key up", identifier: "keyUp", touched: touched, hold: { octave(1) }) { step(1) }
                    .disabled(none || player.semitones >= 12)
                    .accessibilityAction(named: "Octave up") { octave(1) }
                seconds("goforward.30", label: "Forward 30 seconds", identifier: "forward30", by: 30)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 2)
        // One layer, so the faint row fades as a whole and the circles don't show through each other's edges.
        .compositingGroup()
        .opacity(hidden ? 0 : faint ? 0.3 : 1)
        .scaleEffect(faint ? 0.86 : 1)
        .allowsHitTesting(!hidden)
        .accessibilityHidden(hidden)
        .animation(.easeInOut(duration: 0.25), value: singing)
        .animation(.easeInOut(duration: 0.25), value: hidden)
    }

    /// Back 30 seconds or Forward 30 seconds, which only the lyrics face shows. The record face keeps its place empty.
    private func seconds(_ systemImage: String, label: String, identifier: String, by offset: Double) -> some View {
        SingButton(systemImage: systemImage, label: label, identifier: identifier, touched: touched) { model.player.skip(offset) }
            .disabled(model.player.song == nil)
            .opacity(singing ? 1 : 0)
            .allowsHitTesting(singing)
            .accessibilityHidden(!singing)
    }

    private func touched(_ down: Bool) {
        ui.keyRowTouched(down)
    }

    private func step(_ semitones: Int) {
        let player = model.player
        player.setSemitones(player.semitones + semitones)
    }

    /// An octave up or down, while the key stays within an octave of the song's key. Past that, the button shakes.
    @discardableResult private func octave(_ direction: Int) -> Bool {
        let player = model.player
        guard player.canShiftOctave(direction) else { return false }
        player.shiftOctave(direction)
        return true
    }
}

/// The key that plays, in a circle as large as the buttons beside it, with the shift raised beside the key's name once
/// it changed and a lock on its edge while Lock key is on. It isn't a button, since a single tap does nothing: a double
/// tap sets the song back to its key, and a long press turns Lock key on or off.
private struct KeyCircle: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let touched: (Bool) -> Void
    @GestureState private var pressing = false
    /// When a long press last turned Lock key on or off. The double tap is ignored for a moment after it, since the
    /// lift of the long press and a quick tap after it can read as two taps.
    @State private var heldAt = Date.distantPast
    @State private var shakes = 0

    var body: some View {
        let player = model.player
        let changed = player.semitones != 0 || ui.relative
        let heard = player.originalKey.map { KeySpelling.heard($0, shift: player.semitones, relative: ui.relative) }
        KeyCircleFace(heard: heard, semitones: player.semitones, changed: changed, locked: player.keepKey, waiting: player.keyPending)
            .contentShape(.circle)
            .pressLook(pressing)
            .shake(shakes)
            .onTapGesture(count: 2) {
                guard Date.now.timeIntervalSince(heldAt) > 1 else { return }
                reset()
            }
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.45)
                .updating($pressing) { now, pressing, _ in pressing = now }
                .onEnded { _ in
                    heldAt = .now
                    toggleLock()
                })
            .onChange(of: pressing) { _, now in touched(now) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Key")
            .accessibilityValue(spokenValue(heard: heard, player: player))
            .accessibilityAction(named: "Reset key") { reset() }
            .accessibilityAction(named: player.keepKey ? "Unlock key" : "Lock key") { toggleLock() }
            .keyMenuActions(ui: ui)
            .accessibilityIdentifier("keyPill")
    }

    /// "D major, +2, Locked": the key that plays, its shift once it changed, and the lock while it is on. A song
    /// without a key has only its shift in semitones.
    private func spokenValue(heard: MusicKey?, player: Player) -> String {
        let shift = FifthsRing.label(ofShift: player.semitones)
        var parts = heard.map { [KeySpelling.spoken($0)] + (player.semitones != 0 ? [shift] : []) } ?? ["\(shift) semitones"]
        if player.keepKey { parts.append("Locked") }
        return parts.joined(separator: ", ")
    }

    private func reset() {
        let player = model.player
        guard player.semitones != 0 || ui.relative else { return }
        ui.resetKey(player)
        Haptics.tick()
    }

    /// Lock key moves the next songs to the key that plays, so it turns on only once the key changed. A key in the
    /// song's key shakes instead, and Lock key turns off at any time.
    private func toggleLock() {
        let player = model.player
        guard player.canKeepKey else {
            shakes += 1
            return
        }
        player.toggleKeepKey()
        Haptics.flip()
    }
}

/// A button of the key row: large and round, easy to hit without looking while singing.
private struct SingButton: View {
    let systemImage: String
    let label: String
    let identifier: String
    /// A finger went down on the button, or lifted from it, which wakes the faint row.
    let touched: (Bool) -> Void
    /// What a hold does instead of the tap, which says whether it did anything.
    var hold: (() -> Bool)?
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    /// The touch was held, so its end doesn't tap. A new touch clears it, also after a hold that ended off the button.
    @State private var held = false
    @GestureState private var pressing = false
    @State private var shake = 0

    var body: some View {
        Button {
            guard !held else {
                held = false
                return
            }
            action()
            Haptics.tick()
        } label: {
            SingGlyph(systemImage: systemImage, enabled: enabled)
                .contentShape(.circle)
                .shake(shake)
        }
        .buttonStyle(TouchStyle(touched: touched))
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).updating($pressing) { now, pressing, _ in pressing = now }
            .onEnded { _ in
                guard let hold else { return }
                held = true
                if hold() { Haptics.flip() } else { shake += 1 }
            })
        .onChange(of: pressing) { _, now in if now { held = false } }
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// `PressStyle`'s look, which also says when a finger goes down on the button and when it lifts. The button's own
/// press lasts until the lift, also through a hold, where the long press beside it ends as soon as it is recognised.
private struct TouchStyle: ButtonStyle {
    let touched: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .pressLook(configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, now in touched(now) }
    }
}
