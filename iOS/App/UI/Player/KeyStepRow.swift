import SwiftUI

/// The row under the title: Key down, the key that plays and Key up, as large round buttons that are easy to hit
/// without looking. On the lyrics face, Back 30 seconds and Forward 30 seconds take the two ends of the row for singing
/// along. On the record face their places stay empty, so the three key buttons don't move when the face turns. While a
/// preset plays, Dislike and Like take these two places there.
///
/// Under the record the row is faint and a little smaller (`quiet`), since Now Playing reads best as the record and the
/// title alone. A finger on any of its buttons brings it up at once, and it fades back 3 seconds after the last finger
/// lifts (`PlayerUI.keyRowAwake`). VoiceOver always gets the full row.
///
/// A tap on Key down or Key up steps a semitone and a hold an octave, as ↓ and ↑ do on the Mac. The semitone comes as
/// the finger lands (`PressButton`), and a hold turns it into the octave. A double tap on the key sets the song back to
/// its key, as the second tap lands, and a long press on it turns Lock key on or off. The key's menu opens with a long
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
    /// One of the three controls under tall lyrics (`LyricsControls`): the key as a value between − and +, without
    /// circles or the 30 second buttons, which are in the dock there.
    var cell = false
    /// The shift before the semitone that the last press of Key down or Key up stepped, which a hold of that press
    /// turns into an octave from.
    @State private var pressedFrom: Int?

    var body: some View {
        if cell { value } else { row }
    }

    private var value: some View {
        HStack(spacing: 0) {
            keyDown
            KeyCircle(ui: ui, touched: { _ in }, cell: true)
                .disabled(model.player.song == nil)
            keyUp
        }
        .frame(maxWidth: .infinity)
    }

    private var keyDown: some View {
        SingButton(systemImage: "minus", label: "Key down", identifier: "keyDown", cell: cell, touched: touched, hold: { held(-1) }) { step(-1) }
            .disabled(model.player.song == nil || model.player.semitones <= -12)
            .accessibilityAction(named: "Octave down") { octave(-1) }
    }

    private var keyUp: some View {
        SingButton(systemImage: "plus", label: "Key up", identifier: "keyUp", cell: cell, touched: touched, hold: { held(1) }) { step(1) }
            .disabled(model.player.song == nil || model.player.semitones >= 12)
            .accessibilityAction(named: "Octave up") { octave(1) }
    }

    private var row: some View {
        let player = model.player
        let none = player.song == nil
        // Without a song the record face shows no row at all, as the old key pill row showed nothing.
        let hidden = none && quiet && !singing
        let faint = quiet && !singing && !ui.keyRowAwake && !voiceOver
        let judges = quiet && !singing && player.canJudge
        return HStack(spacing: 0) {
            Group {
                ZStack {
                    seconds("gobackward.30", label: "Back 30 seconds", identifier: "back30", by: -30)
                    if judges { verdict(.excluded).transition(.opacity) }
                }
                keyDown
                KeyCircle(ui: ui, touched: touched)
                    .disabled(none)
                keyUp
                ZStack {
                    seconds("goforward.30", label: "Forward 30 seconds", identifier: "forward30", by: 30)
                    if judges { verdict(.liked).transition(.opacity) }
                }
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
        .animation(.easeInOut(duration: 0.25), value: judges)
        // The places of the two outer buttons are empty under the record, unless a preset plays.
        .scratchHole(width: singing || judges ? 1 : 0.6)
    }

    /// Back 30 seconds or Forward 30 seconds, which only the lyrics face shows. The record face keeps its place empty.
    private func seconds(_ systemImage: String, label: String, identifier: String, by offset: Double) -> some View {
        SingButton(systemImage: systemImage, label: label, identifier: identifier, touched: touched) { model.player.skip(offset) }
            .disabled(model.player.song == nil)
            .opacity(singing ? 1 : 0)
            .allowsHitTesting(singing)
            .accessibilityHidden(!singing)
    }

    /// Like or Dislike for the song that plays in a preset. Dislike goes on to the next song, with the record flying off as
    /// for Next.
    private func verdict(_ kind: SongPreset.Verdict.Kind) -> some View {
        let liked = kind == .liked, on = model.player.verdict == kind
        return SingButton(systemImage: (liked ? "hand.thumbsup" : "hand.thumbsdown") + (on ? ".fill" : ""), label: liked ? "Like" : "Dislike",
                          identifier: liked ? "blend-like" : "blend-dislike", color: !on ? Theme.ink : liked ? Theme.honeyText : Theme.redText,
                          fill: !on ? Theme.fill : liked ? Theme.honeyTint : Theme.redTint, touched: touched) {
            model.player.judge(kind) { play in ui.fly(forward: true, of: model, play: play) }
        }
        .accessibilityValue(on ? "On" : "Off")
    }

    private func touched(_ down: Bool) {
        ui.keyRowTouched(down)
    }

    private func step(_ semitones: Int) {
        let player = model.player
        let from = player.semitones
        pressedFrom = from
        if cell { ui.rowPressed { player.setSemitones(from) } }
        player.setSemitones(player.semitones + semitones)
    }

    /// A hold of Key down or Key up: the semitone that its press stepped becomes an octave from the key before it. When
    /// that octave would pass an octave from the song's key, the key goes back to where the press found it and the button
    /// shakes.
    private func held(_ direction: Int) -> Bool {
        let player = model.player
        guard let from = pressedFrom else { return octave(direction) }
        pressedFrom = nil
        let target = from + 12 * direction
        guard player.song != nil, abs(target) <= 12 else {
            player.setSemitones(from)
            return false
        }
        player.setSemitones(target)
        return true
    }

    /// An octave up or down, while the key stays within an octave of the song's key. Past that, the button shakes.
    @discardableResult private func octave(_ direction: Int) -> Bool {
        let player = model.player
        guard player.canShiftOctave(direction) else { return false }
        player.shiftOctave(direction)
        return true
    }
}

/// The key that plays, in a circle as large as the buttons beside it, with the shift in a small badge on its top right
/// edge once it changed. The circle turns red while Lock key is on. It isn't a button, since a single tap does nothing: a double
/// tap sets the song back to its key, and a long press turns Lock key on or off.
///
/// The double tap acts as the second finger lands, not when it lifts, so it reads its own touches: a quick touch that
/// stays still and lifts within 0.3 seconds is a tap, and a touch that lands within 0.35 seconds of a tap's lift resets.
private struct KeyCircle: View {
    @Environment(AppModel.self) private var model
    let ui: PlayerUI
    let touched: (Bool) -> Void
    /// The key as a value with its name under it, in the row under tall lyrics.
    var cell = false
    @GestureState private var down = false
    /// When the finger that is down landed.
    @State private var landedAt: Date?
    /// When the last tap lifted, which the next touch counts from as the second tap.
    @State private var tappedAt = Date.distantPast
    /// When a long press last turned Lock key on or off. The double tap is ignored for a moment after it, since the
    /// lift of the long press and a quick tap after it can read as two taps.
    @State private var heldAt = Date.distantPast
    /// When the second touch of a double tap reset the key as it landed, so the double tap gesture doesn't reset it again.
    @State private var resetAt = Date.distantPast
    @State private var shakes = 0

    var body: some View {
        let player = model.player
        let changed = player.semitones != 0 || ui.relative
        let heard = player.originalKey.map { KeySpelling.heard($0, shift: player.semitones, relative: ui.relative) }
        face(heard: heard, changed: changed, player: player)
            .pressLook(down)
            .shake(shakes)
            // A double tap whose second touch came too quickly for the drag below to see it land (XCUITest's taps do)
            // resets the key when that touch lifts.
            .onTapGesture(count: 2) {
                guard Date.now.timeIntervalSince(resetAt) > 0.5, Date.now.timeIntervalSince(heldAt) > 1 else { return }
                reset()
            }
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .updating($down) { _, down, _ in down = true }
                .onChanged { _ in
                    guard landedAt == nil else { return }
                    landedAt = .now
                    if Date.now.timeIntervalSince(tappedAt) < 0.35, Date.now.timeIntervalSince(heldAt) > 1 {
                        tappedAt = .distantPast
                        resetAt = .now
                        reset()
                    }
                }
                .onEnded { value in
                    let quick = landedAt.map { Date.now.timeIntervalSince($0) < 0.3 } ?? false
                    let still = hypot(value.translation.width, value.translation.height) < 12
                    tappedAt = quick && still ? .now : .distantPast
                    landedAt = nil
                })
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in
                    heldAt = .now
                    toggleLock()
                })
            .onChange(of: down) { _, now in
                // A touch that the system took back never ends the drag, so the next one starts clean.
                if !now { landedAt = nil }
                touched(now)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Key")
            .accessibilityValue(spokenValue(heard: heard, player: player))
            .accessibilityAction(named: "Reset key") { reset() }
            .accessibilityAction(named: player.keepKey ? "Unlock key" : "Lock key") { toggleLock() }
            .keyMenuActions(ui: ui)
            .accessibilityIdentifier("keyPill")
    }

    @ViewBuilder private func face(heard: MusicKey?, changed: Bool, player: Player) -> some View {
        if cell {
            let color = player.keepKey ? Theme.redText : changed ? Theme.honeyText : Theme.ink
            let shift = FifthsRing.label(ofShift: player.semitones)
            LyricsCellValue(name: Text(heard != nil && player.semitones != 0 ? "Key \(shift)" : "Key"),
                            color: player.keepKey ? Theme.redText : Theme.muted) {
                Group {
                    if let heard {
                        KeyNameText(key: heard, size: 19, weight: .bold)
                    } else {
                        Text(shift).font(Theme.font(17, .bold))
                    }
                }
                .foregroundStyle(color)
            }
            .animation(.snappy(duration: 0.25), value: player.semitones)
        } else {
            KeyCircleFace(heard: heard, semitones: player.semitones, changed: changed, locked: player.keepKey, waiting: player.keyPending)
                .contentShape(.circle)
        }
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

/// A button of the key row: large and round, easy to hit without looking while singing. It acts as the finger lands.
private struct SingButton: View {
    let systemImage: String
    let label: String
    let identifier: String
    /// − or + of the row under tall lyrics, without a circle.
    var cell = false
    var color = Theme.ink
    var fill = Theme.fill
    /// A finger went down on the button, or lifted from it, which wakes the faint row.
    let touched: (Bool) -> Void
    /// What a hold does after the press acted, which says whether it did anything.
    var hold: (() -> Bool)?
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var shake = 0

    var body: some View {
        PressButton(style: PressStyle(), touched: touched) {
            action()
            Haptics.tick()
        } label: {
            Group {
                if cell {
                    LyricsCellGlyph(systemImage: systemImage)
                } else {
                    SingGlyph(systemImage: systemImage, enabled: enabled, color: color, fill: fill)
                        .contentShape(.circle)
                }
            }
            .shake(shake)
        }
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.45)
            .onEnded { _ in
                guard let hold else { return }
                if hold() { Haptics.flip() } else { shake += 1 }
            })
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}
