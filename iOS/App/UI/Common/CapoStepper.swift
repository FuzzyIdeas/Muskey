import SwiftUI

/// The capo for the tab and the chords, with round buttons that move it a fret down or up, as in the Mac's status bar.
/// A double tap on the text takes the capo off.
/// The notes screen shows it beside the tempo, and the lyrics beside the Chords pill. The text keeps the width of its
/// longest form, so that the buttons stay where they are.
struct CapoStepper: View {
    let capo: Int
    /// The identifier of the text, and of the buttons with `Down` and `Up` after it.
    let identifier: String
    let set: (Int) -> Void

    var body: some View {
        HStack(spacing: 5) {
            step("minus", label: "Capo down", by: -1).disabled(capo == 0)
            ZStack {
                Text("No capo").hidden()
                Text("Capo \(NotesCapoStore.highest)").hidden()
                Text(capo == 0 ? "No capo" : "Capo \(capo)")
                    .foregroundStyle(capo == 0 ? Theme.muted : Theme.ink.opacity(0.85))
                    .contentTransition(.numericText(value: Double(capo)))
                    .accessibilityIdentifier(identifier)
            }
            .monospacedDigit()
            .fixedSize()
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                guard capo != 0 else { return }
                Haptics.tick()
                set(0)
            }
            step("plus", label: "Capo up", by: 1).disabled(capo >= NotesCapoStore.highest)
        }
        .animation(.snappy(duration: 0.2), value: capo)
    }

    private func step(_ symbol: String, label: String, by amount: Int) -> some View {
        Button {
            Haptics.tick()
            set(max(0, min(NotesCapoStore.highest, capo + amount)))
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 8.5, weight: .heavy))
                .foregroundStyle(Theme.ink)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Theme.ink.opacity(0.08)))
                .frame(width: 26, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier + (amount < 0 ? "Down" : "Up"))
    }
}
