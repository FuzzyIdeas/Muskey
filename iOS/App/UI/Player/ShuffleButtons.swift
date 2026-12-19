import SwiftUI

/// Shuffle in the heading of a list of songs, on the back of the record and in an album's heading on the songs face.
/// Each tap draws a new smart shuffle, and a list that plays already is shuffled from the song that plays, which plays
/// on. It shows in honey while the list plays shuffled, and a long press on it plays the list in order again.
struct ShuffleButton: View {
    let shuffled: Bool
    let shuffle: () -> Void
    let playInOrder: () -> Void

    var body: some View {
        let button = Button {
            shuffle()
        } label: {
            Image(systemName: "shuffle")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(shuffled ? Theme.honeyText : Theme.muted)
                .frame(width: 34, height: 26)
                .background(shuffled ? Theme.honeyTint : Theme.fill, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Shuffle")
        .accessibilityValue(shuffled ? "Shuffled" : "")
        .accessibilityIdentifier("shuffle")
        if shuffled {
            button
                .contextMenu {
                    Button { playInOrder() } label: { Label("Play in order", systemImage: "list.number") }
                }
                .accessibilityAction(named: "Play in order") { playInOrder() }
        } else {
            button
        }
    }
}

/// Save order, beside Shuffle while an album plays in a shuffled order that differs from its own: it writes the order
/// into the album's songs as their track numbers. A save that failed shows its red pill with Retry.
struct SaveOrderButton: View {
    let state: Player.OrderSave
    let save: () -> Void

    var body: some View {
        if state == .failed {
            HStack(spacing: 6) {
                Pill(text: "Save failed", tint: Theme.redTint, textColor: Theme.redText)
                    .fixedSize()
                    .accessibilityIdentifier("save-order-failed")
                SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText, height: 26) { save() }
                    .accessibilityLabel("Save order again")
                    .accessibilityIdentifier("save-order-retry")
            }
        } else {
            Button {
                save()
            } label: {
                HStack(spacing: 5) {
                    if state == .saving { ProgressView().controlSize(.mini) }
                    Text("Save order")
                }
                .font(Theme.font(12, .semibold))
                .foregroundStyle(Theme.ink)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Theme.fill, in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(state == .saving)
            .accessibilityIdentifier("save-order")
        }
    }
}

extension Player {
    /// Shuffles the list from a button: a new shuffle, or a light warning when the list has nothing to shuffle.
    func shuffleFromButton() {
        if reshuffle() { Haptics.tap() } else { Haptics.warning() }
    }
}
