import SwiftUI

// The instruments of a long recording in the session view: the Instruments button among the floating controls, whose
// menu moves the playhead to the next place where an instrument comes in, the glyphs of the instruments heard in each
// part, and a mark above the bars where an instrument comes in after a long stretch without it
// (RecordingInstruments.swift).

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

/// The Instruments button: a ring fills beside its label while the instruments are detected, it turns red when
/// detecting failed, and its menu holds Go to for each instrument that comes in somewhere and the switch for the marks.
struct SessionInstrumentsButton: View {
    let state: SessionState
    let snapshot: SessionSnapshot
    let glass: Namespace.ID
    @Environment(AppModel.self) private var model

    var body: some View {
        let listening = state.studio.instrumentListening
        let failed = listening == .failed
        let progress = sessionInstrumentsProgress(state)
        ZStack(alignment: .topTrailing) {
            Menu {
                menu(listening)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "guitars")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Instruments")
                        .themeFont(15, .semibold)
                    if progress != nil {
                        SessionProgressRing(progress: progress, width: 2.5)
                            .frame(width: 18, height: 18)
                            .background(Theme.muted.opacity(0.15), in: .circle)
                    }
                }
                .foregroundStyle(failed ? Theme.redText : Theme.ink)
                .padding(.horizontal, 16)
                .frame(height: SessionControls.size)
                .contentShape(.capsule)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .glassEffect(failed ? .regular.tint(Theme.redTint).interactive() : .regular.interactive(), in: .capsule)
            .glassEffectID("instruments", in: glass)
            .accessibilityValue(value(listening))
            .accessibilityIdentifier("session-instruments")

            if failed {
                Button {
                    state.studio.dismissInstruments()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(Theme.redText)
                        .frame(width: 20, height: 20)
                        .background(Theme.card, in: .circle)
                        .shadow(color: Theme.shadow, radius: 2, y: 1)
                }
                .buttonStyle(.plain)
                .offset(x: 6, y: -6)
                .accessibilityLabel("Dismiss")
            }
        }
    }

    @ViewBuilder
    private func menu(_ listening: InstrumentListening) -> some View {
        switch listening {
        case .listening:
            Text("Detecting instruments")
        case .failed:
            Text("Could not detect instruments")
            Button("Retry", systemImage: "arrow.clockwise") { state.studio.retryInstruments() }
        case .modelMissing:
            Text("Instruments separation model missing")
            if let download = state.instrumentDownload {
                Text("Downloading \(Int((download * 100).rounded()))%")
            } else {
                Button("Download", systemImage: "arrow.down") { downloadModel() }
            }
        case .done where snapshot.entrances.isEmpty && !snapshot.partInstruments.contains(where: { !$0.isEmpty }):
            Text("No instruments detected")
        case .idle, .done:
            EmptyView()
        }
        // The time under each row is the next entrance after the playhead, so this button is drawn again as the playhead
        // moves. It's one small view, never the lines.
        let coming = InstrumentHearing.shown.filter { stem in snapshot.entrances.contains { $0.stem == stem } }
        if !coming.isEmpty {
            Section("Go to") {
                ForEach(coming, id: \.self) { stem in
                    let next = snapshot.nextEntrance(of: stem, after: state.studio.position)
                    Button {
                        guard let next else { return }
                        state.jump(to: next)
                        state.closeControls()
                    } label: {
                        Text(SessionEntranceMark.comesIn([stem]))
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
    /// and the state keeps it, so it shows on the Controls button while the controls are closed.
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
        .foregroundStyle(Theme.muted.opacity(0.75))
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

    static func title(_ moment: [InstrumentEntrance]) -> String { comesIn(moment.map(\.stem)) }

    /// "Guitar comes in", "Drums come in", "Bass and Piano come in".
    static func comesIn(_ stems: [Stem]) -> String {
        let names = stems.map(\.name)
        let list = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1] : names.first ?? ""
        let plural = stems.count > 1 || stems.first.map { [.drums, .vocals, .winds].contains($0) } == true
        return "\(list) \(plural ? "come" : "comes") in"
    }

    var body: some View {
        let moments = moments
        Menu {
            ForEach(moments, id: \.first?.time) { moment in
                Section(moments.count > 1 ? "\(Self.title(moment)), \(timeText(moment[0].time))" : Self.title(moment)) {
                    Button("Play from here", systemImage: "forward.end.fill") { play(moment[0].time) }
                }
            }
        } label: {
            HStack(spacing: 3) {
                ForEach(entrances, id: \.self) { entrance in
                    Image(systemName: entrance.stem.symbol)
                        .font(.system(size: 9, weight: .bold))
                }
            }
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 4)
            .frame(minWidth: 18, minHeight: 16)
            .background(Theme.muted.opacity(0.14), in: .capsule)
            .frame(minWidth: 28, minHeight: 28)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(moments.map { "\(Self.title($0)), \(timeText($0[0].time))" }.joined(separator: "; "))
        .accessibilityIdentifier("session-entrance-\(entrances.first.map { "\($0.stem.name.lowercased())-\(Int($0.time))" } ?? "")")
    }
}
