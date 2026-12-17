import SwiftUI

/// How far the person got through a card's list of gestures: how many were made, in order, and how many rows show. A
/// row shows a moment after the gesture before it ticks.
@MainActor @Observable
final class TourChecklistProgress {
    let count: Int
    private(set) var done = 0
    private(set) var shown = 1

    init(count: Int) {
        self.count = count
    }

    /// The gesture of row `index` was made: its row ticks, and the next row comes in a moment later. A gesture made
    /// before its row shows doesn't count, so the rows tick in their order.
    func tick(_ index: Int, reduceMotion: Bool) {
        guard done == index else { return }
        withAnimation(.snappy(duration: 0.25)) { done += 1 }
        guard shown < count else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0)) {
                shown = max(shown, min(count, done + 1))
            }
        }
    }
}

/// A card's list of gestures to try, one row at a time, each with a circle that ticks once its gesture was made.
struct TourChecklist: View {
    struct Row {
        let id: String
        let gesture: LocalizedStringKey
        let result: LocalizedStringKey
    }

    let rows: [Row]
    let progress: TourChecklistProgress
    /// Each row's accessibility identifier is this, a dot and the row's id.
    let identifier: String
    let width: CGFloat
    /// Only the rows left show: the rows already done step aside.
    var hidesDone = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The height of `count` rows, kept free from the start, so what is above them stays still as they come in.
    static func height(_ count: Int) -> CGFloat {
        CGFloat(count) * 48 + CGFloat(max(0, count - 1)) * 4 + 20
    }

    var body: some View {
        let shown = Array(rows.prefix(progress.shown).enumerated()).filter { !hidesDone || $0.offset >= progress.done }
        VStack(alignment: .leading, spacing: 4) {
            ForEach(shown, id: \.element.id) { index, row in
                self.row(row, ticked: progress.done > index)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -10)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(width: width)
        .tourGlass(corner: 24)
        // Between a row that ticked and the next one coming in, with the rows done hidden, there is no row to show.
        .opacity(shown.isEmpty ? 0 : 1)
    }

    private func row(_ row: Row, ticked: Bool) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .strokeBorder(Theme.ink.opacity(ticked ? 0 : 0.25), lineWidth: 1.5)
                if ticked {
                    Circle().fill(SongsPalette.honey)
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(SongsPalette.honeyInk)
                }
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.gesture)
                    .font(Theme.font(15, .semibold))
                    .foregroundStyle(Theme.ink)
                Text(row.result)
                    .font(Theme.font(13, .medium))
                    .foregroundStyle(Theme.muted)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
        .frame(height: 48)
        .accessibilityElement(children: .combine)
        .accessibilityValue(ticked ? "Done" : "")
        .accessibilityIdentifier("\(identifier).\(row.id)")
    }
}
