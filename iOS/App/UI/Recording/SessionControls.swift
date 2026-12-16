import SwiftUI

// The session view's controls. On an iPhone they sit in a toolbar under the play row, like a tab bar: Sensitivity
// shows the bars above the play row, Parts, Record and Layers open a short sheet each, and Recordings goes to the list
// of recordings. On an iPad the same groups sit in a column on the right, always open while the iPad is held sideways,
// and behind a sidebar button while it is held upright.

/// A group of controls that opens in a short sheet from the toolbar.
enum SessionSheet: String, Identifiable {
    case parts, record, layers
    var id: String { rawValue }

    var title: String {
        switch self {
        case .parts: "Parts"
        case .record: "Continue recording in this session"
        case .layers: "Layers"
        }
    }
}

/// The rows of the groups: their height, the card they sit on and the line between two of them.
enum SessionRows {
    static let height: CGFloat = 48
}

struct SessionCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.horizontal, 14)
            .background(Theme.card, in: .rect(cornerRadius: 16, style: .continuous))
    }
}

struct SessionRowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Theme.separator)
            .frame(height: 0.5)
    }
}

/// The name over a group in the iPad column, and over the takes.
struct SessionGroupHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .themeFont(13, .semibold)
            .foregroundStyle(Theme.muted)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.leading, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A switch that animates what it changes on the lines.
@MainActor
private func sessionToggle(_ state: SessionState, _ key: ReferenceWritableKeyPath<SessionState, Bool>) -> Binding<Bool> {
    Binding(get: { state[keyPath: key] }, set: { new in
        Haptics.tick()
        withAnimation(UIAccessibility.isReduceMotionEnabled ? .easeInOut(duration: 0.15) : .snappy(duration: 0.25)) {
            state[keyPath: key] = new
        }
    })
}

// MARK: Toolbar

/// The iPhone's toolbar: a button for each group with its name under it. On an iPhone held sideways the buttons sit
/// in the play row without their names, so the lines keep the height.
struct SessionToolbar: View {
    let state: SessionState
    var compact = false

    var body: some View {
        let failed = state.studio.instrumentListening == .failed
        let progress = sessionInstrumentsProgress(state)
        HStack(spacing: compact ? 2 : 0) {
            SessionToolbarItem(title: "Sensitivity", on: state.showSensitivity, compact: compact, identifier: "session-sensitivity") {
                Haptics.tap()
                state.showSensitivity.toggle()
            } glyph: {
                Image(systemName: "slider.horizontal.3")
            }
            SessionToolbarItem(title: "Parts", on: state.sheet == .parts, compact: compact, identifier: "session-parts") {
                open(.parts)
            } glyph: {
                // Detecting the instruments, or a detecting that failed, shows on the button of the group that holds them.
                Image(systemName: "rectangle.split.2x1")
                    .overlay(alignment: .topTrailing) {
                        if failed {
                            Circle()
                                .fill(Theme.failed)
                                .frame(width: 7, height: 7)
                                .offset(x: 5, y: -3)
                                .accessibilityIdentifier("session-parts-badge")
                        } else if progress != nil {
                            SessionProgressRing(progress: progress, width: 2)
                                .frame(width: 12, height: 12)
                                .offset(x: 7, y: -6)
                        }
                    }
            }
            .accessibilityValue(failed ? "Could not detect instruments"
                : progress.map { "Detecting instruments, \(Int(($0 * 100).rounded()))%" } ?? "")
            SessionToolbarItem(title: "Record", on: state.sheet == .record, compact: compact, identifier: "session-record") {
                open(.record)
            } glyph: {
                ZStack {
                    Circle().strokeBorder(Theme.muted, lineWidth: 1.6)
                    Circle().fill(Theme.failed.opacity(0.85)).padding(5)
                }
                .frame(width: 19, height: 19)
            }
            if SessionLayersGroup.shown(state.studio) {
                SessionToolbarItem(title: "Layers", on: state.sheet == .layers, compact: compact, identifier: "session-layers") {
                    open(.layers)
                } glyph: {
                    Image(systemName: "square.3.layers.3d")
                }
            }
            SessionToolbarItem(title: "Recordings", on: false, compact: compact, identifier: "session-recordings") {
                Haptics.tap()
                state.openRecordings()
            } glyph: {
                Image(systemName: "list.bullet")
            }
        }
        // Deleting the second layer leaves nothing to do in Layers, so its sheet closes.
        .onChange(of: SessionLayersGroup.shown(state.studio)) { _, shown in
            if !shown, state.sheet == .layers { state.sheet = nil }
        }
    }

    private func open(_ sheet: SessionSheet) {
        Haptics.tap()
        state.sheet = sheet
    }
}

private struct SessionToolbarItem<Glyph: View>: View {
    let title: String
    let on: Bool
    let compact: Bool
    let identifier: String
    let action: () -> Void
    @ViewBuilder let glyph: () -> Glyph

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                glyph()
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 28, height: 22)
                if !compact {
                    Text(title)
                        .font(Theme.font(10.5, .heavy))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(on ? Theme.honeyText : Theme.muted)
            .frame(width: compact ? 40 : nil, height: compact ? 44 : 50)
            .frame(maxWidth: compact ? nil : .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

// MARK: Sheets

/// A group in a short sheet over the bottom of the lines, with its name and ✕ at the top. Each sheet is as tall as
/// its rows.
struct SessionGroupSheet: View {
    let state: SessionState
    let snapshot: SessionSnapshot
    let sheet: SessionSheet

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(sheet.title)
                    .font(Theme.font(17, .heavy))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button {
                    state.sheet = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 30, height: 30)
                        .background(Theme.fill, in: .circle)
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("session-sheet-close")
            }
            // A recording with many layers scrolls inside the sheet, which can also be pulled up to the top.
            ScrollView(.vertical) {
                switch sheet {
                case .parts: SessionPartsGroup(state: state, snapshot: snapshot)
                case .record: SessionRecordGroup(state: state, snapshot: snapshot)
                case .layers: SessionLayersGroup(state: state, snapshot: snapshot)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .presentationDetents(height > Self.tallest ? [.height(Self.tallest), .large] : [.height(height)])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.background)
        .tint(Theme.honeyText)
        // The question before a model downloads is asked from the sheet: an alert from a view under the session
        // screen would close the screen. Its buttons take the text colour, since honey reads too faint on an alert.
        .modelRequestAlert(shown: true)
        .tint(Theme.ink)
    }

    static let tallest: CGFloat = 520

    private var height: CGFloat {
        let top: CGFloat = 12 + 44 + 12, bottom: CGFloat = 28
        switch sheet {
        case .parts:
            return top + 3 * SessionRows.height + bottom
        case .record:
            return top + SessionRecordGroup.buttonsHeight + 2 * SessionRows.height + bottom
        case .layers:
            let lanes = CGFloat(max(1, state.studio.lanes.count))
            let takes: CGFloat = SessionLayersGroup.showsTakes(state.studio) ? 12 + 18 + 8 + 32 : 0
            return top + lanes * SessionLayersGroup.rowHeight + takes + bottom
        }
    }
}

// MARK: Groups

/// Show disabled parts, Play disabled parts and Instruments. Play disabled parts works only while the disabled parts
/// show, since a part that plays and doesn't show would leave the playhead nowhere on the lines.
struct SessionPartsGroup: View {
    let state: SessionState
    let snapshot: SessionSnapshot

    var body: some View {
        SessionCard {
            Toggle("Show disabled parts", isOn: sessionToggle(state, \.showDisabled))
                .toggleStyle(.switch)
                .frame(minHeight: SessionRows.height)
                .accessibilityIdentifier("session-show-disabled")
            SessionRowDivider()
            Toggle("Play disabled parts", isOn: sessionToggle(state, \.playDisabled))
                .toggleStyle(.switch)
                .frame(minHeight: SessionRows.height)
                .disabled(!state.showDisabled)
                .opacity(state.showDisabled ? 1 : 0.45)
                .accessibilityIdentifier("session-play-disabled")
            SessionRowDivider()
            // No switch style around this row: a switch inside its menu can't show, and iOS draws that item dimmed.
            SessionInstrumentsRow(state: state, snapshot: snapshot)
        }
        .tint(Color(Theme.honey))
        .themeFont(15, .semibold)
        .foregroundStyle(Theme.ink)
    }
}

/// Where to record more: from the end, or from the playhead with Overdub or Replace. Each button closes the session
/// view and records on the recording screen, and Stop there opens the session view again. Input opens the microphone's
/// sheet over the session view.
struct SessionRecordGroup: View {
    let state: SessionState
    let snapshot: SessionSnapshot
    @State private var showInput = false

    static let buttonsHeight: CGFloat = 64

    var body: some View {
        let studio = state.studio
        SessionCard {
            HStack(spacing: 6) {
                ForEach(SessionRecord.allCases) { how in
                    Button {
                        state.continueRecording(how)
                    } label: {
                        Text(how.label)
                            .themeFont(14, .semibold)
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .padding(.horizontal, 8)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(Theme.fill, in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(how == .end ? "Record at the end" : how.label)
                    .accessibilityIdentifier("session-record-\(how.rawValue)")
                }
            }
            .frame(height: Self.buttonsHeight)
            SessionRowDivider()
            Button {
                Haptics.tap()
                showInput = true
            } label: {
                HStack(spacing: 8) {
                    Text("Input")
                        .themeFont(15, .semibold)
                        .foregroundStyle(Theme.ink)
                        .fixedSize()
                    Spacer(minLength: 8)
                    Text(microphone)
                        .themeFont(14, .medium)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.muted.opacity(0.7))
                }
                .frame(minHeight: SessionRows.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Input")
            .accessibilityValue(microphone)
            .accessibilityIdentifier("session-input")
            SessionRowDivider()
            SessionLoopRow(state: state, snapshot: snapshot)
        }
        .sheet(isPresented: $showInput) {
            RecordingInputSheet(studio: studio).testAnimationsOff()
        }
    }

    /// The microphone in use, or the first one while iOS picks.
    private var microphone: String {
        let studio = state.studio
        return studio.inputs.first { $0.id == studio.input }?.name ?? studio.inputs.first?.name ?? ""
    }
}

/// Each layer with its volume, and a trash button that asks before it deletes the layer; the takes over the loop; and
/// the loop with its times.
struct SessionLayersGroup: View {
    let state: SessionState
    let snapshot: SessionSnapshot
    @State private var deleting: StudioLane?

    static let rowHeight: CGFloat = 52

    /// The take chips show for a loop that was recorded more than once.
    @MainActor
    static func showsTakes(_ studio: RecordingStudio) -> Bool { (RecordingScreenState.shownTakes(studio)?.count ?? 0) > 1 }

    /// A single layer has nothing to choose, mix or delete, so Layers shows only with another layer or with takes.
    @MainActor
    static func shown(_ studio: RecordingStudio) -> Bool { studio.lanes.count > 1 || showsTakes(studio) }

    var body: some View {
        let studio = state.studio
        let lanes = studio.lanes
        VStack(alignment: .leading, spacing: 12) {
            SessionCard {
                ForEach(Array(lanes.enumerated()), id: \.element.id) { index, lane in
                    if index > 0 { SessionRowDivider() }
                    laneRow(lane, index: index, deletable: lanes.count > 1)
                }
            }
            if Self.showsTakes(studio), let takes = RecordingScreenState.shownTakes(studio) {
                VStack(alignment: .leading, spacing: 8) {
                    SessionGroupHeader(title: "Takes")
                    takeChips(takes)
                }
            }
        }
        .alert(deleting.map { "Delete “\($0.name)”?" } ?? "",
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { lane in
            Button("Delete Layer", role: .destructive) {
                Haptics.tap()
                withAnimation(.snappy(duration: 0.25)) { studio.deleteLane(lane.id) }
            }
            .accessibilityIdentifier("session-lane-delete-confirm")
            Button("Cancel", role: .cancel) {}
        }
    }

    /// The layer's name, which a tap selects (its parts show on the lines, and Replace records over it), its volume
    /// from 0 to 150% with a catch at 100%, and the trash when the recording has another layer.
    private func laneRow(_ lane: StudioLane, index: Int, deletable: Bool) -> some View {
        let studio = state.studio
        let selected = lane.id == state.lane
        return HStack(spacing: 8) {
            Button {
                guard !selected else { return }
                Haptics.tick()
                studio.selectedLane = lane.id
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(selected ? Theme.honeyText : Theme.muted.opacity(0.6))
                    // The name keeps one line: it takes the room it needs before the slider, and on a row too narrow
                    // for both it shortens instead of wrapping.
                    Text(lane.name)
                        .themeFont(15, .semibold)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(lane.name)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .layoutPriority(1)
            .accessibilityIdentifier("session-lane-\(index + 1)")
            Slider(value: volume(lane), in: 0 ... 1.5)
                .tint(Color(Theme.honey))
                .frame(minWidth: 60)
                .accessibilityLabel("\(lane.name) volume")
                .accessibilityValue(RecordingText.percent(lane.volume))
                .accessibilityIdentifier("session-lane-volume-\(index + 1)")
            Text(RecordingText.percent(lane.volume))
                .monospacedDigit()
                .themeFont(13, .semibold)
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .frame(width: 40, alignment: .trailing)
                .accessibilityHidden(true)
            if deletable {
                Button {
                    Haptics.tap()
                    deleting = lane
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.redText)
                        .frame(width: 30, height: 30)
                        .background(Theme.redTint, in: .circle)
                        .frame(width: 34, height: 44)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete Layer")
                .accessibilityValue(lane.name)
                .accessibilityIdentifier("session-lane-delete-\(index + 1)")
            }
        }
        .frame(minHeight: Self.rowHeight)
    }

    private func volume(_ lane: StudioLane) -> Binding<Double> {
        let studio = state.studio
        return Binding(get: { Double(lane.volume) }, set: { value in
            var next = (Float(value) * 100).rounded() / 100
            if abs(next - 1) < 0.03 { next = 1 }
            guard abs(next - lane.volume) > 0.001 else { return }
            if next == 1 { Haptics.tick() }
            studio.setVolume(next, of: lane.id)
        })
    }

    /// Take 1, Take 2… for the takes over the loop: the take that plays is tinted, and a tap picks another.
    private func takeChips(_ takes: StudioTakes) -> some View {
        let studio = state.studio
        return ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(0 ..< takes.count, id: \.self) { index in
                    let chosen = index == takes.chosen
                    Button {
                        Haptics.tick()
                        studio.chooseTake(takes.id, index)
                    } label: {
                        Text("Take \(index + 1)")
                            .themeFont(13, .heavy)
                            .foregroundStyle(chosen ? Theme.honeyText : Theme.ink)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(chosen ? Theme.honeyTint : Theme.card, in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityIdentifier("session-take-\(index + 1)")
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

}

/// Loop with its times: on, the loop is the range that shows, or the part under the playhead; off, there is no loop.
/// While a loop is set, Play repeats it and Record records takes over it.
struct SessionLoopRow: View {
    let state: SessionState
    let snapshot: SessionSnapshot

    var body: some View {
        let studio = state.studio
        Toggle(isOn: loop) {
            HStack(spacing: 8) {
                Text("Loop")
                    .themeFont(15, .semibold)
                    .foregroundStyle(Theme.ink)
                    .fixedSize()
                Spacer(minLength: 8)
                if let range = studio.loop {
                    Pill(text: "\(timeText(range.lowerBound)) → \(timeText(range.upperBound))", tint: Theme.honeyTint,
                         textColor: Theme.honeyText)
                        .fixedSize()
                }
            }
        }
        .toggleStyle(.switch)
        .tint(Color(Theme.honey))
        .frame(minHeight: SessionRows.height)
        .disabled(studio.duration <= 0)
        .accessibilityIdentifier("session-loop")
    }

    private var loop: Binding<Bool> {
        let studio = state.studio
        return Binding(get: { studio.loop != nil }, set: { on in
            Haptics.tick()
            guard on else {
                studio.loop = nil
                return
            }
            let position = studio.position
            let part = snapshot.parts.first { $0.range.lowerBound <= position && position < $0.range.upperBound }?.range
            studio.loop = state.range ?? part ?? snapshot.parts.last?.range
        })
    }
}

/// The sensitivity bars, and the switch for the marks of everyday sounds on the lines, with the kinds found beside it.
struct SessionSensitivityPanel: View {
    let state: SessionState
    let snapshot: SessionSnapshot

    var body: some View {
        VStack(spacing: 8) {
            SensitivityBars(studio: state.studio)
            SessionEverydaySoundsRow(state: state, sounds: snapshot.sounds)
        }
    }
}

/// Everyday sounds: the glyphs of the kinds that the classifier found and their count in a pill, so that the switch
/// says what it shows before it is turned on. Nothing to show leaves the switch off and dimmed.
struct SessionEverydaySoundsRow: View {
    let state: SessionState
    let sounds: [RecordingAnalysis.Sound]

    var body: some View {
        let found = !sounds.isEmpty
        Toggle(isOn: Binding(get: { found && state.soundMarks }, set: { on in
            Haptics.tick()
            withAnimation(.easeOut(duration: 0.2)) { state.soundMarks = on }
        })) {
            HStack(spacing: 8) {
                Text("Everyday sounds")
                    .themeFont(15, .semibold)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 8)
                pill(found: found)
            }
        }
        .toggleStyle(.switch)
        .tint(Color(Theme.honey))
        .disabled(!found)
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(height: 40)
        .accessibilityValue(found ? "\(sounds.count) found" : "None found")
        .accessibilityIdentifier("session-sound-marks")
    }

    /// The kinds found, most frequent first, up to three of them.
    private var kinds: [RecordingAnalysis.Sound] {
        var counts: [String: Int] = [:]
        var first: [String: RecordingAnalysis.Sound] = [:]
        for sound in sounds {
            counts[sound.sound, default: 0] += 1
            if first[sound.sound] == nil { first[sound.sound] = sound }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3).compactMap { first[$0.key] }
    }

    private func pill(found: Bool) -> some View {
        HStack(spacing: 5) {
            ForEach(kinds, id: \.sound) { sound in
                Image(systemName: sound.symbol)
                    .font(.system(size: 11, weight: .semibold))
            }
            Text(found ? "\(sounds.count) found" : "None found")
                .monospacedDigit()
                .themeFont(13, .semibold)
        }
        .foregroundStyle(Theme.muted)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Theme.fill, in: .capsule)
        .fixedSize()
        .accessibilityHidden(true)
    }
}

// MARK: iPad

/// The iPad's column of controls: Sensitivity, whose header shows and hides the bars, then Parts, Continue recording,
/// Layers and Recordings, each group open.
struct SessionInspector: View {
    let state: SessionState
    let snapshot: SessionSnapshot

    static let width: CGFloat = 336

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    Haptics.tap()
                    state.showSensitivity.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Text("Sensitivity")
                            .themeFont(13, .semibold)
                            .foregroundStyle(Theme.muted)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.muted)
                            .rotationEffect(.degrees(state.showSensitivity ? 90 : 0))
                    }
                    .padding(.leading, 4)
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Sensitivity")
                .accessibilityAddTraits(state.showSensitivity ? [.isHeader, .isSelected] : .isHeader)
                .accessibilityIdentifier("session-sensitivity")
                if state.showSensitivity {
                    SessionSensitivityPanel(state: state, snapshot: snapshot)
                        .transition(.opacity)
                }
                SessionGroupHeader(title: SessionSheet.parts.title)
                    .padding(.top, 10)
                SessionPartsGroup(state: state, snapshot: snapshot)
                SessionGroupHeader(title: SessionSheet.record.title)
                    .padding(.top, 10)
                SessionRecordGroup(state: state, snapshot: snapshot)
                if SessionLayersGroup.shown(state.studio) {
                    SessionGroupHeader(title: SessionSheet.layers.title)
                        .padding(.top, 10)
                    SessionLayersGroup(state: state, snapshot: snapshot)
                }
                SessionCard {
                    Button {
                        Haptics.tap()
                        state.openRecordings()
                    } label: {
                        HStack(spacing: 8) {
                            Text("Recordings")
                                .themeFont(15, .semibold)
                                .foregroundStyle(Theme.ink)
                            Spacer(minLength: 8)
                            Text(spacedCount(state.studio.recordings.count))
                                .monospacedDigit()
                                .themeFont(14, .medium)
                                .foregroundStyle(Theme.muted)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.muted.opacity(0.7))
                        }
                        .frame(minHeight: SessionRows.height)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("session-recordings")
                }
                .padding(.top, 18)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
        .tint(Theme.honeyText)
        .animation(.easeOut(duration: 0.2), value: state.showSensitivity)
        .accessibilityIdentifier("session-inspector-column")
    }
}

// MARK: Play row

/// The trash at the left edge of the play row, away from Play: it asks before it deletes the recording, and the
/// recording screen closes with it.
struct SessionTrashButton: View {
    let state: SessionState
    @State private var confirming = false

    var body: some View {
        Button {
            Haptics.tap()
            confirming = true
        } label: {
            Image(systemName: "trash")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.redText)
                .frame(width: 34, height: 34)
                .background(Theme.redTint, in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Delete Recording")
        .accessibilityIdentifier("session-discard")
        .alert("Delete “\(state.studio.name)”?", isPresented: $confirming) {
            Button("Delete Recording", role: .destructive) { state.deleteRecording() }
                .accessibilityIdentifier("session-discard-confirm")
            Button("Cancel", role: .cancel) {}
        }
    }
}
