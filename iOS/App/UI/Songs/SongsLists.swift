import SwiftUI

/// The Queue in a list of the songs face: its songs, which a drag moves and a swipe takes out, under its heading. The
/// songs face lists it under Now playing, and the iPad's sidebar in its Queue tab.
struct SongsQueueSection: View {
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let queue = model.library.queue
        if !queue.isEmpty {
            Section {
                ForEach(Array(queue.enumerated()), id: \.offset) { index, song in
                    SongsRow(song: song, context: .queue, subtitle: song.artist, state: state, testID: "queue",
                             selected: state.queueSelecting ? state.queueSelection.contains(index) : nil,
                             select: state.queueSelecting ? { state.toggleQueueSelection(index) } : nil)
                        .songsSwipeActions("queue.\(index)", state: state) {
                            Button(role: .destructive) { state.removeFromQueue(at: index) } label: {
                                Label("Remove", systemImage: "minus.circle")
                            }
                            .tint(SongsTints.remove)
                        }
                        .listRowBackground(Theme.card)
                }
                .onMove { state.moveQueue(from: $0, to: $1) }
            } header: {
                SongsQueueHeader(count: queue.count, state: state)
            }
        }
    }
}

/// The Queue's heading with its count, Select and Clear. While Select is on, Remove takes away the picked rows and
/// Done ends it.
struct SongsQueueHeader: View {
    let count: Int
    let state: SongsState

    var body: some View {
        // The count stays beside the title, and the buttons go to the right.
        HStack(spacing: 8) {
            Text("Queue")
                .font(Theme.font(13, .semibold))
                .foregroundStyle(Theme.muted.opacity(0.8))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("queue-heading")
            Pill(text: spacedCount(count)).accessibilityIdentifier("queue-count")
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if state.queueSelecting {
                    let picked = state.queueSelection.count
                    SongsCapsuleButton(title: picked == 0 ? "Remove" : "Remove \(spacedCount(picked))", tint: picked == 0 ? Theme.fill : Theme.redTint,
                                       textColor: picked == 0 ? Theme.muted.opacity(0.5) : Theme.redText, height: 26) {
                        state.removeSelectedFromQueue()
                    }
                    .disabled(picked == 0)
                    .accessibilityIdentifier("queue-remove")
                    SongsCapsuleButton(title: "Done", height: 26) { state.toggleQueueSelecting() }
                        .accessibilityIdentifier("queue-done")
                } else {
                    SongsCapsuleButton(title: "Select", height: 26) { state.toggleQueueSelecting() }
                        .accessibilityIdentifier("queue-select")
                    SongsCapsuleButton(title: "Clear", height: 26) { state.clearQueue() }
                        .accessibilityIdentifier("queue-clear")
                }
            }
        }
        .textCase(nil)
        .frame(minHeight: 28)
    }
}

extension View {
    /// The look of the songs face's lists, which the iPad's sidebar shares: inset cards on the face's background, rows
    /// at least 40 points tall, and the keyboard going down when the list scrolls.
    func songsListStyle() -> some View {
        listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .listSectionSpacing(14)
            .environment(\.defaultMinListRowHeight, 40)
            .scrollDismissesKeyboard(.immediately)
    }
}

/// One line in place of an empty list, which says what to do next: no search results, and the empty tabs of the iPad's
/// sidebar.
struct SongsEmptyLine: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text)
            .font(Theme.font(15))
            .foregroundStyle(Theme.muted.opacity(0.7))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
    }
}
