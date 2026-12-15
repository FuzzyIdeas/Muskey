import SwiftUI

/// Share: audio files of a recording's tracks, for the share sheet. The tracks with a switch each, music on and the rest
/// off as in Save, the format, and with more than one track picked one file per track or one joined file. Share writes
/// the files and opens the share sheet with them.
struct SessionShareSheet: View {
    let studio: RecordingStudio
    /// The recording's name, which a joined file gets.
    let name: String
    let close: () -> Void

    @State private var rows: [SessionExportRow] = []
    @State private var joined = false
    @State private var progress: (done: Int, total: Int)?
    @State private var failed = false
    /// The row whose track a tap started, while it plays.
    @State private var playingRow: Double?

    private var onRows: [SessionExportRow] { rows.filter(\.on) }
    private var fileCount: Int { joined || onRows.count < 2 ? min(1, onRows.count) : onRows.count }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    tracks
                    if onRows.count > 1 { files }
                    format
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            shareButton
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
        }
        .background(Theme.background.ignoresSafeArea())
        .task { rows = studio.exportRows() }
        .onDisappear { stopTrack() }
        .animation(.snappy(duration: 0.25), value: onRows.count > 1)
    }

    private var topBar: some View {
        ZStack {
            Text("Share")
                .font(Theme.font(17, .bold))
                .foregroundStyle(Theme.ink)
            HStack {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 40, height: 40)
                        .background(Theme.fill, in: .circle)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Close")
                .accessibilityIdentifier("share-close")
                Spacer()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var tracks: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Tracks")
                    .font(Theme.font(15, .bold))
                    .foregroundStyle(Theme.ink)
                Pill(text: "\(onRows.count == 1 ? "1 track" : "\(onRows.count) tracks") · \(timeText(onRows.reduce(0) { $0 + $1.length }))")
                    .accessibilityIdentifier("share-count")
                Spacer(minLength: 0)
            }
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    trackRow(index, row)
                    if index < rows.count - 1 {
                        Divider().overlay(Theme.separator).padding(.leading, 40)
                    }
                }
            }
            .background(Theme.card, in: .rect(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.cardLine, lineWidth: 1) }
        }
    }

    private func trackRow(_ index: Int, _ row: SessionExportRow) -> some View {
        let plays = playingRow == row.id && studio.state == .playing
        return HStack(spacing: 10) {
            Group {
                if plays {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(Theme.honey))
                        .symbolEffect(.variableColor.iterative, isActive: true)
                } else {
                    Text("\(index + 1)")
                        .font(Theme.font(13, .bold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.muted)
                }
            }
            .frame(width: 20, alignment: .trailing)
            Image(systemName: row.kind.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(row.kind.color)
                .frame(width: 16)
            Text(row.name)
                .font(Theme.font(15, .semibold))
                .foregroundStyle(row.on ? Theme.ink : Theme.muted.opacity(0.7))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(timeText(row.length))
                .font(Theme.font(13, .semibold))
                .monospacedDigit()
                .foregroundStyle(Theme.muted)
            Toggle("", isOn: Binding(get: { rows[index].on }, set: { on in
                Haptics.tick()
                rows[index].on = on
            }))
            .labelsHidden()
            .tint(Color(Theme.honey))
            .accessibilityLabel(row.name)
            .accessibilityIdentifier("share-row-\(index)")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 50)
        // A tap on the row plays its track, and a second tap stops it. The switch keeps its own taps.
        .contentShape(Rectangle())
        .onTapGesture { togglePlay(row) }
        .accessibilityAction(named: plays ? "Stop" : "Play") { togglePlay(row) }
        .disabled(progress != nil)
    }

    /// One file per track, or the picked tracks joined into one file, in the order they were played.
    private var files: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Files")
                .font(Theme.font(12, .bold))
                .foregroundStyle(Theme.muted.opacity(0.8))
                .accessibilityHidden(true)
            HStack(spacing: 6) {
                choice("One file per track", on: !joined, identifier: "share-separate") { joined = false }
                choice("One joined file", on: joined, identifier: "share-joined") { joined = true }
            }
        }
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Files")
    }

    /// The format of the files, as a value: the only one the iPhone writes for now.
    private var format: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Format")
                .font(Theme.font(12, .bold))
                .foregroundStyle(Theme.muted.opacity(0.8))
                .accessibilityHidden(true)
            Pill(text: "AAC · \(SessionExport.shareBitRate / 1000) kbps")
                .accessibilityLabel("Format, AAC, \(SessionExport.shareBitRate / 1000) kilobits per second")
                .accessibilityIdentifier("share-format")
        }
    }

    private func choice(_ title: String, on: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button {
            guard !on else { return }
            Haptics.tick()
            withAnimation(.snappy(duration: 0.2)) { action() }
        } label: {
            Text(title)
                .font(Theme.font(14, .semibold))
                .foregroundStyle(on ? Theme.ink : Theme.muted)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(on ? Theme.card : Theme.fill, in: .capsule)
                .overlay { Capsule().strokeBorder(on ? Theme.cardLine : .clear, lineWidth: 1) }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private var shareButton: some View {
        let busy = progress != nil
        let title: String = if let progress {
            "File \(min(progress.total, progress.done + 1)) of \(progress.total)"
        } else if failed {
            "Retry"
        } else {
            fileCount == 1 ? "Share 1 File" : "Share \(fileCount) Files"
        }
        return Button(action: share) {
            HStack(spacing: 8) {
                if busy {
                    ProgressView(value: Double(progress?.done ?? 0), total: Double(max(1, progress?.total ?? 1)))
                        .progressViewStyle(.circular)
                        .tint(Color(Theme.honeyInk))
                } else {
                    Image(systemName: failed ? "arrow.clockwise" : "square.and.arrow.up")
                        .font(.system(size: 16, weight: .semibold))
                }
                Text(title)
                    .font(Theme.font(16, .bold))
                    .monospacedDigit()
            }
            .foregroundStyle(failed ? Theme.redText : Color(Theme.honeyInk))
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(failed ? Theme.redTint : Color(Theme.honey), in: .rect(cornerRadius: 18, style: .continuous))
            .contentShape(.rect(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(busy || onRows.isEmpty)
        .opacity(onRows.isEmpty ? 0.5 : 1)
        .accessibilityIdentifier("share-go")
    }

    private func togglePlay(_ row: SessionExportRow) {
        Haptics.tap()
        if studio.state == .playing, playingRow == row.id {
            studio.pause()
            playingRow = nil
            return
        }
        studio.play(only: row.parts, from: nil)
        playingRow = row.id
    }

    private func stopTrack() {
        guard playingRow != nil else { return }
        if studio.state == .playing { studio.pause() }
        playingRow = nil
    }

    private func share() {
        guard !onRows.isEmpty else { return }
        stopTrack()
        failed = false
        progress = (0, fileCount)
        Task { @MainActor in
            do {
                let urls = try await studio.shareFiles(rows, joined: joined, name: name) { done, total in progress = (done, total) }
                progress = nil
                Haptics.flip()
                ShareSheet.present(urls)
            } catch {
                progress = nil
                Haptics.tap()
                failed = true
            }
        }
    }
}
