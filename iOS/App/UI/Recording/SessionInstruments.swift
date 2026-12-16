import SwiftUI

// The instruments of a long recording in the session view: the Instruments row of the Parts group, whose menu moves the
// playhead to the next place where an instrument comes in, the glyphs of the instruments heard in each part, and a mark
// above the bars where an instrument comes in after a long stretch without it (RecordingInstruments.swift).

/// How far detecting the instruments, or downloading their model, has come, while one of them runs.
@MainActor
func sessionInstrumentsProgress(_ state: SessionState) -> Double? {
    if let download = state.instrumentDownload { return download }
    if case let .listening(fraction) = state.studio.instrumentListening { return fraction }
    return nil
}

/// A ring that fills around a round control, or beside a label, while `progress` runs.
struct SessionProgressRing: View {
    let progress: Double?
    var width: CGFloat = 3

    var body: some View {
        if let progress {
            Circle()
                .trim(from: 0, to: max(0.02, progress))
                .stroke(Color(Theme.honey), style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(width / 2)
                .animation(.linear(duration: 0.2), value: progress)
        }
    }
}

/// The Instruments row of the Parts group: a ring with Detecting while the instruments are detected, a red Retry pill
/// with ✕ when detecting failed, Download while the separation model is missing, and once detected, the instruments
/// heard, whose menu holds Go to for each instrument that comes in somewhere and the switch for the marks.
struct SessionInstrumentsRow: View {
    let state: SessionState
    let snapshot: SessionSnapshot
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Text("Instruments")
                .themeFont(15, .semibold)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 8)
            control(state.studio.instrumentListening)
        }
        .frame(minHeight: SessionRows.height)
    }

    /// The instruments heard anywhere in the recording, in the order that the player lists them.
    private var heard: [Stem] {
        InstrumentHearing.shown.filter { stem in
            snapshot.partInstruments.contains { $0.contains(stem) } || snapshot.entrances.contains { $0.stem == stem }
        }
    }

    @ViewBuilder
    private func control(_ listening: InstrumentListening) -> some View {
        if let progress = sessionInstrumentsProgress(state) {
            let downloading = state.instrumentDownload != nil
            HStack(spacing: 7) {
                SessionProgressRing(progress: progress, width: 2.5)
                    .frame(width: 18, height: 18)
                    .background(Theme.muted.opacity(0.15), in: .circle)
                Text(downloading ? "Downloading" : "Detecting")
                    .themeFont(14, .semibold)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Instruments")
            .accessibilityValue(value(listening))
            .accessibilityIdentifier("session-instruments")
        } else {
            switch listening {
            case .failed:
                failure
            case .modelMissing:
                // The size shows beside the button, as in Settings > Models, so the button downloads without a
                // question. A question from this sheet closed the sheet when it was answered.
                HStack(spacing: 8) {
                    Pill(text: "\(ModelKind.instruments.megabytes) MB").fixedSize()
                    capsule("Download", identifier: "session-instruments") { downloadModel() }
                        .accessibilityLabel("Download instrument separation model")
                        .accessibilityValue("\(ModelKind.instruments.megabytes) MB")
                }
            case .idle where heard.isEmpty:
                capsule("Detect", identifier: "session-instruments") { state.studio.listenForInstruments() }
                    .accessibilityLabel("Detect instruments")
            default:
                found
            }
        }
    }

    /// The instruments heard, or None detected, with the menu.
    private var found: some View {
        let heard = heard
        let names = heard.map(\.name)
        return Menu {
            menu
        } label: {
            HStack(spacing: 5) {
                Text(names.isEmpty ? "None detected" : names.joined(separator: " · "))
                    .themeFont(14, .semibold)
                    .foregroundStyle(names.isEmpty ? Theme.muted : Theme.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.muted)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Instruments")
        .accessibilityValue(names.isEmpty ? "None detected" : names.joined(separator: ", "))
        .accessibilityIdentifier("session-instruments")
    }

    /// Detecting failed: Retry on a red pill, and ✕ to put the row back until the next detecting.
    private var failure: some View {
        HStack(spacing: 2) {
            Button("Retry") { state.studio.retryInstruments() }
                .accessibilityLabel("Retry detecting instruments")
                .accessibilityIdentifier("session-instruments")
            Button {
                state.studio.dismissInstruments()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .heavy))
                    .frame(width: 28, height: 28)
                    .contentShape(.circle)
            }
            .accessibilityLabel("Dismiss")
            .accessibilityIdentifier("session-instruments-dismiss")
        }
        .buttonStyle(.plain)
        .themeFont(14, .semibold)
        .foregroundStyle(Theme.redText)
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .frame(height: 32)
        .background(Theme.redTint, in: .capsule)
    }

    private func capsule(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text(title)
                .themeFont(14, .semibold)
                .foregroundStyle(Theme.honeyText)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Theme.honeyTint, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private var menu: some View {
        // The time under each row is the next entrance after the playhead, so this row is drawn again as the playhead
        // moves. It's one small view, never the lines.
        let coming = InstrumentHearing.shown.filter { stem in snapshot.entrances.contains { $0.stem == stem } }
        if !coming.isEmpty {
            Section("Go to") {
                ForEach(coming, id: \.self) { stem in
                    let next = snapshot.nextEntrance(of: stem, after: state.studio.position)
                    Button {
                        guard let next else { return }
                        state.jump(to: next)
                        state.sheet = nil
                    } label: {
                        Text(stem.name)
                        if let next { Text(timeText(next)) }
                        Image(systemName: stem.symbol)
                    }
                    .accessibilityIdentifier("session-next-\(stem.name.lowercased())")
                }
            }
        }
        Section {
            Toggle("Instrument marks", systemImage: "flag", isOn: Binding(get: { state.instrumentMarks }, set: { on in
                Haptics.tick()
                state.instrumentMarks = on
            }))
            // A menu draws a toggle as a checked item only in the automatic style.
            .toggleStyle(.automatic)
        }
    }

    private func value(_ listening: InstrumentListening) -> String {
        if let download = state.instrumentDownload { return "Downloading \(Int((download * 100).rounded()))%" }
        return switch listening {
        case let .listening(fraction): "Detecting instruments, \(Int((fraction * 100).rounded()))%"
        case .failed: "Could not detect instruments"
        case .modelMissing: "Instruments separation model missing"
        case .idle, .done: ""
        }
    }

    /// Downloads the instruments separation model, then detects. The model store reports the progress as it downloads,
    /// and the state keeps it, so it shows on the Parts button while its sheet is closed.
    private func downloadModel() {
        guard let models = model.models, state.instrumentDownload == nil else { return }
        state.instrumentDownload = 0
        Task { @MainActor in
            let poll = Task { @MainActor in
                while !Task.isCancelled {
                    if let fraction = models.downloading[.instruments] { state.instrumentDownload = fraction }
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
            defer {
                poll.cancel()
                state.instrumentDownload = nil
            }
            _ = try? await models.download(.instruments)
            state.studio.retryInstruments()
        }
    }
}

/// The glyphs of the instruments heard in a part, after its name.
struct SessionPartInstruments: View {
    let stems: [Stem]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(stems, id: \.self) { stem in
                Image(systemName: stem.symbol)
                    .font(.system(size: 9, weight: .semibold))
            }
        }
        // Faint, so that the part's name and the track names read first on a busy line.
        .foregroundStyle(Theme.muted.opacity(0.45))
        .accessibilityElement()
        .accessibilityLabel(stems.map(\.name).joined(separator: ", "))
    }
}

/// The mark above the bars where instruments come in after a long stretch without them, one for the instruments that
/// come in close to each other on the line. A tap shows what comes in, and plays from there.
struct SessionEntranceMark: View {
    /// The instruments that come in, sorted by time.
    let entrances: [InstrumentEntrance]
    let play: (Double) -> Void

    /// The instruments that come in at the same moment, together.
    private var moments: [[InstrumentEntrance]] {
        var groups: [[InstrumentEntrance]] = []
        for entrance in entrances {
            if let last = groups.last?.first, abs(last.time - entrance.time) < 1 {
                groups[groups.count - 1].append(entrance)
            } else {
                groups.append([entrance])
            }
        }
        return groups
    }

    /// The names of the instruments that come in at one moment: "Guitar, Drums".
    static func names(_ moment: [InstrumentEntrance]) -> String { moment.map(\.stem.name).joined(separator: ", ") }

    var body: some View {
        let moments = moments
        Menu {
            ForEach(moments, id: \.first?.time) { moment in
                Section(moments.count > 1 ? "\(Self.names(moment)) · \(timeText(moment[0].time))" : Self.names(moment)) {
                    Button("Play from here", systemImage: "forward.end.fill") { play(moment[0].time) }
                }
            }
        } label: {
            HStack(spacing: 3) {
                ForEach(entrances, id: \.self) { entrance in
                    Image(systemName: entrance.stem.symbol)
                        .font(.system(size: 9, weight: .semibold))
                }
            }
            // As faint as the glyphs in the part labels and the sound marks, so the track names and times stand out.
            .foregroundStyle(Theme.muted.opacity(0.5))
            .padding(.horizontal, 4)
            .frame(minWidth: 18, minHeight: 16)
            .background(Theme.muted.opacity(0.08), in: .capsule)
            .frame(minWidth: 28, minHeight: 28)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(moments.map { "\(Self.names($0)), \(timeText($0[0].time))" }.joined(separator: "; "))
        .accessibilityIdentifier("session-entrance-\(entrances.first.map { "\($0.stem.name.lowercased())-\(Int($0.time))" } ?? "")")
    }
}
