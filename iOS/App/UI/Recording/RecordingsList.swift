import SwiftUI

/// The back of the field: the saved recordings and the drafts, newest first, each in its own container. A tap opens one
/// in the session view, which closes back onto the list; a swipe left deletes it with Undo, a swipe right shares it; a long press has the rest. Under a long
/// recording: Review, which opens it in the session view, or Edit recording and Open in library once it is saved. Under
/// the open recording, once it is saved: Transcribe notes, Stems and Share. A pull down past the top turns the field back.
struct RecordingsList: View {
    let state: RecordingScreenState

    var body: some View {
        let studio = state.studio
        let recordings = studio.recordings
        let shape = RoundedRectangle(cornerRadius: StudioField.corner, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Recordings")
                    .font(Theme.font(17, .heavy))
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                if !recordings.isEmpty {
                    Pill(text: RecordingText.count(recordings))
                        .accessibilityIdentifier("rec-list-count")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)
            Rectangle()
                .fill(Theme.ink.opacity(0.1))
                .frame(height: 1)
                .padding(.horizontal, 16)
            if recordings.isEmpty {
                Text("No recordings yet")
                    .font(Theme.font(15, .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("rec-empty")
            } else {
                rows(recordings)
            }
        }
        .background(Theme.card)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.cardLine, lineWidth: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("rec-recordings")
        .accessibilityAction(named: "Close recordings") { state.flip(false) }
    }

    private func rows(_ recordings: [StudioRecording]) -> some View {
        let open = state.studio.recordingID
        return ScrollViewReader { reader in
            List {
                ForEach(Array(recordings.enumerated()), id: \.element.id) { index, recording in
                    RecordingRow(state: state, recording: recording, index: index, open: recording.id == open)
                        .id(recording.id)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 10)
            // The pull that turns the field back ends the scroll at once: a list that keeps scrolling while it turns
            // edge-on gets a NaN offset from UIKit (TrackListDisc).
            .scrollDisabled(!state.flipped)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, top in
                if top < -56, state.flipped { state.flip(false) }
            }
            .onChange(of: state.flipped) { _, flipped in
                // After a Save the saved recording is at the top.
                if flipped, let first = recordings.first { reader.scrollTo(first.id, anchor: .top) }
            }
        }
    }
}

/// One recording: its small waveform, its name with Unsaved on a draft, the key, tempo, length and parts, and the date. A
/// long recording has Review or Edit recording under it. The open recording has an amber waveform, with what can be
/// done with it next under it once it is saved.
private struct RecordingRow: View {
    let state: RecordingScreenState
    let recording: StudioRecording
    let index: Int
    let open: Bool

    private var saved: Bool { recording.file != nil }
    /// Transcribe notes, Stems and Share, under the open recording.
    private var nextShown: Bool { open && saved && !recording.unsaved }
    private var container: RoundedRectangle { RoundedRectangle(cornerRadius: 16, style: .continuous) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { state.open(recording) } label: {
                HStack(spacing: 10) {
                    MiniWave(peaks: recording.peaks, color: open ? Theme.honeyBar : Theme.ink.opacity(0.45))
                        .frame(width: 40, height: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(recording.name)
                                .font(Theme.font(15, .heavy))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            if recording.unsaved {
                                Text("Unsaved")
                                    .font(Theme.font(11, .heavy))
                                    .foregroundStyle(Theme.muted)
                                    .padding(.horizontal, 7)
                                    .frame(height: 18)
                                    .background(Theme.fill, in: .capsule)
                                    .fixedSize()
                            }
                        }
                        Text(RecordingText.details(recording) + (recording.isSession ? " · \(recording.parts) \(recording.parts == 1 ? "part" : "parts")" : ""))
                            .font(Theme.font(12, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.muted.opacity(0.8))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(RecordingText.date(recording.date))
                        .font(Theme.font(12, .semibold))
                        .foregroundStyle(Theme.muted.opacity(0.75))
                        .fixedSize()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(open ? .isSelected : [])
            .accessibilityIdentifier("rec-row-\(index + 1)")
            if recording.isSession || nextShown {
                VStack(spacing: 6) {
                    if recording.isSession {
                        HStack(spacing: 6) {
                            action(sessionTitle, symbol: sessionSymbol, id: "rec-review-\(index + 1)") { state.review(recording) }
                            if recording.reviewed, state.model.library.sessions.contains(recording.id) {
                                action("Open in library", symbol: "square.stack", id: "rec-album-\(index + 1)") {
                                    Haptics.tap()
                                    state.showAlbum(of: recording.id, named: recording.name)
                                }
                            }
                        }
                    }
                    if nextShown {
                        // Without their symbols on a narrow screen.
                        ViewThatFits(in: .horizontal) {
                            nextActions(symbols: true)
                            nextActions(symbols: false)
                        }
                        .transition(.opacity)
                    }
                }
                .padding([.horizontal, .bottom], 10)
            }
        }
        .background(Theme.fill, in: container)
        .contentShape(.contextMenuPreview, container)
        .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) { state.delete(recording) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            // A draft has nothing to share until it is saved.
            if saved {
                Button { state.share(recording) } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .tint(Color(Theme.honey))
            }
        }
        .contextMenu {
            if recording.isSession {
                Button { state.review(recording) } label: { Label(sessionTitle, systemImage: sessionSymbol) }
            }
            Button { state.play(recording, then: .nothing) } label: { Label("Play in player", systemImage: "play") }
                .disabled(!saved)
            Button { state.play(recording, then: .notes) } label: { Label("Transcribe notes", systemImage: "music.note") }
                .disabled(!saved)
            Button { state.play(recording, then: .stems) } label: { Label("Stems", systemImage: "square.3.layers.3d") }
                .disabled(!saved)
            Button { state.share(recording) } label: { Label("Share", systemImage: "square.and.arrow.up") }
                .disabled(!saved)
            Button(role: .destructive) { state.delete(recording) } label: { Label("Delete", systemImage: "trash") }
        }
        .animation(.snappy(duration: 0.2), value: open)
    }

    private var sessionTitle: String { recording.reviewed ? "Edit recording" : "Review" }
    private var sessionSymbol: String { recording.reviewed ? "waveform" : "text.alignleft" }

    private func nextActions(symbols: Bool) -> some View {
        HStack(spacing: 6) {
            action("Transcribe notes", symbol: symbols ? "music.note" : nil, id: "rec-after-notes") { state.play(recording, then: .notes) }
            action("Stems", symbol: symbols ? "square.3.layers.3d" : nil, id: "rec-after-stems") { state.play(recording, then: .stems) }
            action("Share", symbol: symbols ? "square.and.arrow.up" : nil, id: "rec-after-share") { state.share(recording) }
        }
    }

    /// The buttons of a row share its whole width, from the waveform to the date.
    private func action(_ title: String, symbol: String?, id: String, perform: @escaping () -> Void) -> some View {
        SongsCapsuleButton(title: title, systemImage: symbol, tint: Theme.card, height: 32, fill: true, textSize: 13,
                           action: perform)
            .accessibilityIdentifier(id)
    }
}

/// A recording's small waveform in a list row, from its 48 levels.
private struct MiniWave: View {
    let peaks: [Float]
    let color: Color

    var body: some View {
        Canvas { context, size in
            // The peaks of an older file are read a moment after the list shows, so the row keeps a line until then.
            guard !peaks.isEmpty else {
                context.fill(Path(roundedRect: CGRect(x: 0, y: size.height / 2 - 0.5, width: size.width, height: 1), cornerRadius: 0.5),
                             with: .color(color.opacity(0.5)))
                return
            }
            let step = size.width / CGFloat(peaks.count)
            for (i, peak) in peaks.enumerated() {
                let height = max(1, CGFloat(min(1, max(0, peak))) * size.height)
                context.fill(Path(roundedRect: CGRect(x: CGFloat(i) * step, y: (size.height - height) / 2, width: max(0.8, step * 0.6), height: height),
                                  cornerRadius: 0.4), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}
