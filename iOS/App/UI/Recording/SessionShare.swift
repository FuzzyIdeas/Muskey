import SwiftUI

/// Share: audio files of a recording's tracks, for the share sheet. Each track is a row with a tick box, its name and
/// length, and a small waveform of its parts: a tap on the waveform plays the track and a second tap pauses it, and a
/// tap anywhere else on the row ticks or unticks it. Music is ticked and the rest isn't, as in Save. Under the tracks,
/// the format (one setting with Save's), and with more than one track ticked one joined file or one file per track.
/// Share writes the files and opens the share sheet with them.
struct SessionShareSheet: View {
    let studio: RecordingStudio
    /// The recording's name, which a joined file gets.
    let name: String
    let close: () -> Void

    @Environment(AppModel.self) private var model
    @State private var rows: [SessionExportRow] = []
    /// The levels of each row's waveform, by row id.
    @State private var waves: [Double: [Float]] = [:]
    @State private var joined = true
    @State private var progress: (done: Int, total: Int)?
    @State private var failed = false
    /// The row whose track a tap on its waveform started, while it plays and after a pause, so the next tap goes on
    /// from where it paused.
    @State private var playingRow: Double?

    private var onRows: [SessionExportRow] { rows.filter(\.on) }
    private var seconds: Double { onRows.reduce(0) { $0 + $1.length } }
    private var fileCount: Int { joined || onRows.count < 2 ? min(1, onRows.count) : onRows.count }
    private var format: SessionFormat { SessionFormat.effective(model.settings.sessionFormat) }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    tracks
                    SessionFormatPicker(format: Binding(get: { format }, set: { model.settings.sessionFormat = $0 }), title: "Format",
                                        seconds: seconds, shape: studio.recordingShape, id: "share")
                        .disabled(progress != nil)
                    if onRows.count > 1 { files }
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
        .task {
            rows = studio.exportRows()
            waves = Dictionary(rows.map { ($0.id, wave(of: $0)) }) { first, _ in first }
        }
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
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                trackRow(index, row)
                if index < rows.count - 1 {
                    Divider().overlay(Theme.separator).padding(.leading, 44)
                }
            }
        }
        .background(Theme.card, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.cardLine, lineWidth: 1) }
    }

    private func trackRow(_ index: Int, _ row: SessionExportRow) -> some View {
        let previewed = playingRow == row.id
        let plays = previewed && studio.state == .playing
        return HStack(spacing: 10) {
            // The tick box, the name and the length tick the row; the waveform beside them previews it.
            Button {
                Haptics.tick()
                rows[index].on.toggle()
            } label: {
                HStack(spacing: 10) {
                    SessionTick(on: row.on)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.name)
                            .font(Theme.font(15, .bold))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        Text(timeText(row.length))
                            .font(Theme.font(12, .semibold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.muted)
                    }
                    .frame(width: 104, alignment: .leading)
                    .opacity(row.on ? 1 : 0.38)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(row.name)
            .accessibilityValue(timeText(row.length))
            .accessibilityAddTraits(row.on ? .isSelected : [])
            .accessibilityIdentifier("share-row-\(index)")

            Button { togglePlay(row) } label: {
                Group {
                    if plays {
                        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                            SessionTrackWave(levels: waves[row.id] ?? [], color: row.kind.color, progress: fraction(of: row), date: timeline.date)
                        }
                    } else {
                        SessionTrackWave(levels: waves[row.id] ?? [], color: row.kind.color, progress: previewed ? fraction(of: row) : nil, date: nil)
                    }
                }
                .frame(height: 26)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .opacity(row.on ? 1 : 0.38)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(plays ? "Pause \(row.name)" : "Play \(row.name)")
            .accessibilityIdentifier("share-wave-\(index)")
        }
        .padding(.horizontal, 12)
        .frame(height: 54)
        .disabled(progress != nil)
    }

    /// One joined file of the ticked tracks in the order they were played, or one file per track.
    private var files: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Files")
                .font(Theme.font(12, .bold))
                .foregroundStyle(Theme.muted.opacity(0.8))
                .accessibilityHidden(true)
            HStack(spacing: 8) {
                filesChoice("One joined file", symbol: "rectangle", on: joined, identifier: "share-joined") { joined = true }
                filesChoice("One file per track", symbol: "rectangle.split.3x1", on: !joined, identifier: "share-separate") { joined = false }
            }
        }
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Files")
        .disabled(progress != nil)
    }

    private func filesChoice(_ title: String, symbol: String, on: Bool, identifier: String, action: @escaping () -> Void) -> some View {
        Button {
            guard !on else { return }
            Haptics.tick()
            withAnimation(.snappy(duration: 0.2)) { action() }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                Text(title)
                    .font(Theme.font(14, .bold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(on ? Theme.honeyTint : Theme.card, in: .rect(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(on ? Color(Theme.honey) : Theme.separator, lineWidth: 1.5)
            }
            .contentShape(.rect(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private var shareButton: some View {
        let busy = progress != nil
        let count = onRows.count
        let title: String = if let progress {
            "File \(min(progress.total, progress.done + 1)) of \(progress.total)"
        } else if failed {
            "Retry"
        } else if count == 0 {
            "Share"
        } else {
            count == 1 ? "Share 1 track" : "Share \(count) tracks"
        }
        let size = SessionFormat.sizeText(format.bytes(seconds: seconds, rate: studio.recordingShape.rate, channels: studio.recordingShape.channels))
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
                if !busy, !failed, count > 0 {
                    Pill(text: "\(timeText(seconds)) · \(size)", tint: Theme.card, textColor: Theme.muted)
                        .accessibilityIdentifier("share-count")
                }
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

    /// The levels of a row's waveform: the mix over each of its parts, in columns shared out by their lengths.
    private func wave(of row: SessionExportRow, columns: Int = 48) -> [Float] {
        let length = row.length
        guard length > 0 else { return [] }
        var levels: [Float] = []
        for (i, part) in row.parts.enumerated() {
            let share = (part.upperBound - part.lowerBound) / length * Double(columns)
            let count = i == row.parts.count - 1 ? max(1, columns - levels.count) : max(1, Int(share.rounded()))
            levels += studio.peaks(lane: nil, columns: count, in: part).map { max(0, $0) }
        }
        return levels
    }

    /// How much of a row's track the playhead has passed, 0…1, over its parts without the time between them.
    private func fraction(of row: SessionExportRow) -> Double {
        let time = studio.position
        var played = 0.0
        for part in row.parts {
            if time >= part.upperBound {
                played += part.upperBound - part.lowerBound
            } else {
                if time > part.lowerBound { played += time - part.lowerBound }
                break
            }
        }
        return row.length > 0 ? min(1, played / row.length) : 0
    }

    private func togglePlay(_ row: SessionExportRow) {
        Haptics.tap()
        if studio.state == .playing, playingRow == row.id {
            studio.pause()
            return
        }
        // After a pause the track goes on from where it paused, and from its start once it played to its end.
        let resume = playingRow == row.id && fraction(of: row) < 0.999 ? studio.position : nil
        studio.play(only: row.parts, from: resume)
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
        let format = format
        Task { @MainActor in
            do {
                let urls = try await studio.shareFiles(rows, joined: joined, name: name, format: format) { done, total in progress = (done, total) }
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

/// The round tick box of a track row: an empty ring, or filled honey with a check.
struct SessionTick: View {
    let on: Bool

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(on ? Color(Theme.honey) : Theme.separator, lineWidth: 2)
                .background(on ? Color(Theme.honey) : .clear, in: .circle)
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(Color(Theme.honeyInk))
                .opacity(on ? 1 : 0)
        }
        .frame(width: 22, height: 22)
        .animation(.snappy(duration: 0.15), value: on)
    }
}

/// The small waveform of a track: one bar per level in the colour of its kind. While the track is previewed, the bars
/// that played are full and the rest are faint.
struct SessionTrackWave: View {
    let levels: [Float]
    let color: Color
    /// 0…1 of the track that played, nil while it isn't previewed.
    let progress: Double?
    /// The timeline's date while the track plays, read in the canvas so that it draws every frame.
    let date: Date?

    var body: some View {
        Canvas { context, size in
            _ = date
            guard !levels.isEmpty else { return }
            let step = size.width / CGFloat(levels.count)
            let bar = max(1, step * 0.62)
            for (i, level) in levels.enumerated() {
                let height = max(1.5, CGFloat(level) * size.height)
                let rect = CGRect(x: CGFloat(i) * step + (step - bar) / 2, y: (size.height - height) / 2, width: bar, height: height)
                let played = progress.map { (Double(i) + 0.5) / Double(levels.count) <= $0 } ?? true
                context.fill(Path(roundedRect: rect, cornerRadius: bar / 2), with: .color(color.opacity(played ? 1 : 0.35)))
            }
        }
        .accessibilityHidden(true)
    }
}
