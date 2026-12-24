import SwiftUI

/// The back of the field: the saved recordings and the drafts, newest first, each in its own container. A tap opens one
/// in the session view, which closes back onto the list; a swipe left deletes it with Undo, a swipe right shares it; a long press has the rest. Under a long
/// recording: Review, which opens it in the session view, or Edit recording and Open in library once it is saved. Under
/// the open recording, once it is saved: Transcribe notes, Separate instruments and Share. A pull down past the top turns the field back.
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
    /// Transcribe notes, Separate instruments and Share, under the open recording.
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
                        // Without the parts on a narrow screen.
                        ViewThatFits(in: .horizontal) {
                            if recording.isSession {
                                Text(RecordingText.details(recording) + " · \(recording.parts) \(recording.parts == 1 ? "part" : "parts")")
                            }
                            Text(RecordingText.details(recording))
                        }
                        .font(Theme.font(12, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted.opacity(0.8))
                        .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 3) {
                        // The room of the share button, which lies over this one.
                        if nextShown { Color.clear.frame(width: Self.shareSize, height: Self.shareSize) }
                        Text(RecordingText.date(recording.date))
                            .font(Theme.font(12, .semibold))
                            .foregroundStyle(Theme.muted.opacity(0.75))
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(open ? .isSelected : [])
            .accessibilityIdentifier("rec-row-\(index + 1)")
            .overlay(alignment: .topTrailing) {
                if nextShown { shareButton }
            }
            let actions = self.actions
            if !actions.isEmpty {
                RecordingActions(actions: actions)
                    .padding([.horizontal, .bottom], 10)
                    .transition(.opacity)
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
            Button { state.play(recording, then: .stems) } label: { Label("Separate instruments", systemImage: "square.3.layers.3d") }
                .disabled(!saved)
            Button { state.share(recording) } label: { Label("Share", systemImage: "square.and.arrow.up") }
                .disabled(!saved)
            Button(role: .destructive) { state.delete(recording) } label: { Label("Delete", systemImage: "trash") }
        }
        .animation(.snappy(duration: 0.2), value: open)
    }

    private var sessionTitle: String { recording.reviewed ? "Edit recording" : "Review" }
    private var sessionSymbol: String { recording.reviewed ? "waveform" : "text.alignleft" }

    private static let shareSize: CGFloat = 32

    /// Share, above the date. A finger can land a little beside the circle.
    private var shareButton: some View {
        Button { state.share(recording) } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .offset(y: -1)
                .frame(width: Self.shareSize, height: Self.shareSize)
                .background(Theme.card, in: .circle)
                .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
                .padding([.top, .trailing], 10)
                .padding([.leading, .bottom], 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Share")
        .accessibilityIdentifier("rec-after-share")
        .transition(.opacity)
    }

    private var actions: [RecordingAction] {
        var actions: [RecordingAction] = []
        if recording.isSession {
            actions.append(RecordingAction(id: "rec-review-\(index + 1)", title: sessionTitle, symbol: sessionSymbol) { state.review(recording) })
            if recording.reviewed, state.model.library.sessions.contains(recording.id) {
                actions.append(RecordingAction(id: "rec-album-\(index + 1)", title: "Open in library", lines: "Open in\nlibrary", symbol: "square.stack") {
                    Haptics.tap()
                    state.showAlbum(of: recording.id, named: recording.name)
                })
            }
        }
        if nextShown {
            actions.append(RecordingAction(id: "rec-after-notes", title: "Transcribe notes", symbol: "music.note") { state.play(recording, then: .notes) })
            actions.append(RecordingAction(id: "rec-after-stems", title: "Separate instruments", symbol: "square.3.layers.3d") { state.play(recording, then: .stems) })
        }
        return actions
    }
}

/// A button under a recording. `lines` breaks its title for a square, where one word goes on each line otherwise.
private struct RecordingAction: Identifiable {
    let id: String
    let title: String
    var lines: String?
    let symbol: String
    let perform: () -> Void

    var squareTitle: String { lines ?? title.replacingOccurrences(of: " ", with: "\n") }
}

/// The buttons under a recording, across its whole width: one as a capsule, and more in one row of tiles with the symbol
/// over the label. Three or four tiles are as tall as each of four is wide, so four of them are squares. Two are wide
/// enough for a label on one line, and lower.
private struct RecordingActions: View {
    let actions: [RecordingAction]
    /// An iPhone's width, until the row is measured.
    @State private var width: CGFloat = 330

    private static let spacing: CGFloat = 6
    private static let tallest: CGFloat = 80

    var body: some View {
        HStack(spacing: Self.spacing) {
            if actions.count < 2 {
                ForEach(actions) { action in
                    SongsCapsuleButton(title: action.title, systemImage: action.symbol, tint: Theme.card, height: 32, fill: true, textSize: 13,
                                       action: action.perform)
                        .accessibilityIdentifier(action.id)
                }
            } else {
                let side = min(Self.tallest, share(of: 4))
                let size = textSize
                ForEach(actions) { tile($0, side: side, textSize: size) }
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// Two buttons have room for their labels on one line.
    private var oneLine: Bool { actions.count == 2 }

    private func tile(_ action: RecordingAction, side: CGFloat, textSize: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let height = oneLine ? side * 0.7 : side
        return Button(action: action.perform) {
            VStack(spacing: 4) {
                Image(systemName: action.symbol)
                    .font(.system(size: side * 0.24, weight: .semibold))
                    .frame(height: side * 0.3)
                Text(oneLine ? action.title : action.squareTitle)
                    .font(Theme.font(textSize, .bold))
                    .multilineTextAlignment(.center)
                    .fixedSize()
            }
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(Theme.card, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.title)
        .accessibilityIdentifier(action.id)
    }

    private func share(of count: Int) -> CGFloat {
        max(0, (width - Self.spacing * CGFloat(count - 1)) / CGFloat(count))
    }

    /// One size for all the labels: the largest up to 12.5 points at which the longest line fits in its tile.
    private var textSize: CGFloat {
        let base = UIFont.systemFont(ofSize: 10, weight: .bold)
        let font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 10) } ?? base
        let longest = actions.flatMap { oneLine ? [Substring($0.title)] : $0.squareTitle.split(separator: "\n") }
            .map { (String($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        guard longest > 0 else { return 12.5 }
        return min(12.5, (share(of: actions.count) - 12) / longest * 10)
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
