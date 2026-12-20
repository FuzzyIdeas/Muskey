import SwiftUI

/// The key that plays, which a click up or down on the Siri Remote moves a semitone higher or lower while it is
/// focused, and a hold moves an octave, as Key up and Key down do under the iPhone's lyrics. The key stays within an
/// octave of the song's key, and the control shakes at that limit. It shows the key that plays, with the shift under it
/// once the key changed ("F♯" over "+2"), and arrows above and below it while it is focused.
///
/// It works wherever it is placed: the clicks up and down reach it through `TVFocus.adjusts`, and `click` does the
/// rest.
struct TVKeyControl: View {
    @Environment(TVPlayer.self) private var player
    let caption: String?
    /// The lock on the control while Lock key is on, for a place where Lock key isn't beside it.
    var showsLock = false
    /// The clicks that hit the limit, which shake the control.
    let shakes: Int
    let action: () -> Void

    var body: some View {
        let shift = player.changes.semitones
        TVControl(caption: caption, action: action) {
            TVKeyFace(heard: player.heardKey, semitones: shift, locked: showsLock && player.locks.key, shakes: shakes,
                      atTop: shift >= 12, atBottom: shift <= -12)
        }
        .accessibilityLabel("Key")
        .accessibilityValue([player.heardKey.map(\.longName), shift != 0 ? FifthsRing.label(ofShift: shift) : nil].compactMap(\.self).joined(separator: ", "))
    }

    /// A click up (1) or down (−1) on the focused control: a semitone, or an octave after a hold. Past an octave from
    /// the song's key, nothing changes and the control shakes.
    static func click(_ direction: Int, held: Bool, player: TVPlayer, remote: TVRemoteState) {
        let shift = player.changes.semitones + direction * (held ? 12 : 1)
        guard player.song != nil, abs(shift) <= 12 else {
            remote.keyShakes += 1
            return
        }
        player.setSemitones(shift)
    }
}

/// The row that Key opens: Key down, the key and Key up, as under the iPhone's lyrics, and Lock key. A click on Key down
/// or Key up steps a semitone and a hold steps an octave, and a click on a changed key sets the song back to its key.
struct TVKeyRow: View {
    @Environment(TVPlayer.self) private var player
    let remote: TVRemoteState
    var focus: FocusState<TVFocus?>.Binding

    var body: some View {
        let shift = player.changes.semitones
        HStack(spacing: 34) {
            SectionLabel(text: "Key").magnified()
            TVKeyStep(direction: -1)
                .focused(focus, equals: .keyDown)
            TVKeyControl(caption: shift != 0 ? "Reset key" : "Key", shakes: remote.keyShakes) {
                if shift != 0 { player.setSemitones(0) }
            }
            .focused(focus, equals: .keyCircle)
            TVKeyStep(direction: 1)
                .focused(focus, equals: .keyUp)
            if player.canKeepKey {
                TVControl(caption: nil, plate: .capsule, action: player.toggleKeepKey) {
                    LockLabel(title: "Lock key", isOn: player.locks.key)
                }
                .focused(focus, equals: .lockKey)
            }
        }
    }
}

/// Key down or Key up: a click steps a semitone, and a hold steps an octave, as the iPhone's buttons do. Past an octave
/// from the song's key, the button shakes.
private struct TVKeyStep: View {
    @Environment(TVPlayer.self) private var player
    let direction: Int
    /// The press was held, so its end doesn't click.
    @State private var held = false
    @State private var shakes = 0

    var body: some View {
        let shift = player.changes.semitones
        let limit = direction < 0 ? shift <= -12 : shift >= 12
        TVControl(caption: direction < 0 ? "Key down" : "Key up") {
            guard !held else {
                held = false
                return
            }
            step(held: false)
        } face: {
            SingGlyph(systemImage: direction < 0 ? "minus" : "plus", enabled: !limit)
                .keyframeAnimator(initialValue: 0.0, trigger: shakes) { view, x in view.offset(x: x) } keyframes: { _ in
                    KeyframeTrack { SpringKeyframe(5, duration: 0.06); SpringKeyframe(-4, duration: 0.08); SpringKeyframe(0, duration: 0.1) }
                }
        }
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
            held = true
            step(held: true)
        })
    }

    private func step(held: Bool) {
        let shift = player.changes.semitones + direction * (held ? 12 : 1)
        guard abs(shift) <= 12 else {
            shakes += 1
            return
        }
        player.setSemitones(shift)
    }
}

/// The iPhone's key circle, with the arrows that the focus shows.
private struct TVKeyFace: View {
    @Environment(\.isFocused) private var focused
    let heard: MusicKey?
    let semitones: Int
    let locked: Bool
    let shakes: Int
    let atTop: Bool
    let atBottom: Bool

    var body: some View {
        KeyCircleFace(heard: heard, semitones: semitones, changed: semitones != 0)
            .overlay(alignment: .topTrailing) {
                if locked { TVLockBadge() }
            }
            .overlay(alignment: .top) { arrow("chevron.compact.up", dim: atTop).alignmentGuide(.top) { $0[.bottom] + 3 } }
            .overlay(alignment: .bottom) { arrow("chevron.compact.down", dim: atBottom).alignmentGuide(.bottom) { $0[.top] - 3 } }
            .keyframeAnimator(initialValue: 0.0, trigger: shakes) { view, x in view.offset(x: x) } keyframes: { _ in
                KeyframeTrack { SpringKeyframe(5, duration: 0.06); SpringKeyframe(-4, duration: 0.08); SpringKeyframe(0, duration: 0.1) }
            }
    }

    private func arrow(_ name: String, dim: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(Theme.ink.opacity(dim ? 0.25 : 0.8))
            .opacity(focused ? 1 : 0)
            .animation(.snappy(duration: 0.2), value: focused)
    }
}

/// The lock on Key, Tempo or Instruments in the row of controls while it is on, in Lock key's red.
struct TVLockBadge: View {
    var body: some View {
        Image(systemName: "lock.fill")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(Theme.redText)
            .frame(width: 18, height: 18)
            .background(Theme.redTint, in: .circle)
            .background(Theme.background, in: .circle)
            .offset(x: 2, y: -2)
    }
}
