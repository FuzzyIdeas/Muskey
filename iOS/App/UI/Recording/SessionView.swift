import SwiftUI

// The session view: a long recording as lines of waveform that scroll, opened from the recording screen. A pinch changes
// how much time each line holds and keeps the time under the fingers in place. A tap on a part enables or disables it,
// the handles at the ends of the enabled parts move them, the kind pills turn whole kinds on and off, and the
// sensitivity bars sort the recording again while the lines show it. Each enabled part is a track, Join makes
// neighbouring tracks one, and tracks and parts can be named where they show. Parts and tracks play on their own, and
// the whole recording plays as it is or with only its enabled parts.

/// What the lines draw, worked out once each time the recording's sound changes rather than for every line.
struct SessionSnapshot: Equatable {
    var duration: Double = 0
    var kinds: [SoundKind] = []
    var included: [Bool] = []
    var parts: [RecordingAnalysis.Piece] = []
    /// The enabled time, as the handles move it.
    var regions: [ClosedRange<Double>] = []
    var tracks: [StudioTrack] = []
    var totals: [SoundKind: Double] = [:]

    init() {}

    init(analysis: RecordingAnalysis?, tracks: [StudioTrack], duration: Double) {
        self.duration = duration
        self.tracks = tracks
        guard let analysis else { return }
        kinds = analysis.kinds()
        included = analysis.included()
        parts = analysis.parts(merging: StudioSession.merge)
        regions = analysis.regions()
        for kind in kinds { totals[kind, default: 0] += RecordingAnalysis.cell }
    }

    func cell(_ time: Double) -> Int { Int(time / RecordingAnalysis.cell) }

    func kind(at time: Double) -> SoundKind {
        let i = cell(time)
        return kinds.indices.contains(i) ? kinds[i] : .silence
    }

    func enabled(at time: Double) -> Bool {
        let i = cell(time)
        return included.indices.contains(i) && included[i]
    }
}

/// What a play button asked for, so the lines can show what plays.
enum SessionPlaying: Equatable {
    case all, enabled, part(ClosedRange<Double>), track(Double)
}

enum SessionScope: String, CaseIterable, Identifiable {
    case all = "All", enabled = "Enabled"
    var id: String { rawValue }
}

/// A name being typed where its track or part shows.
struct SessionEditing: Equatable {
    var track: Bool
    /// The start of the track or the part.
    var time: Double
    var text: String
}

/// An end of an enabled part that a finger moves, and where the finger has it.
struct SessionDrag: Equatable {
    var region: ClosedRange<Double>
    var start: Bool
    var time: Double

    /// The time that the drag enables (true) or disables (false), until the finger lifts.
    var change: (range: Range<Double>, enabled: Bool)? {
        let edge = start ? region.lowerBound : region.upperBound
        guard abs(time - edge) > 1e-9 else { return nil }
        if start {
            return time < edge ? (time ..< edge, true) : (edge ..< min(time, region.upperBound - RecordingAnalysis.cell), false)
        }
        return time > edge ? (edge ..< time, true) : (max(time, region.lowerBound + RecordingAnalysis.cell) ..< edge, false)
    }
}

@MainActor @Observable
final class SessionState {
    let studio: RecordingStudio
    /// Seconds on each line.
    var lineSeconds: Double
    var showSensitivity = false
    var scope: SessionScope = .all
    var playing: SessionPlaying?
    var editing: SessionEditing?
    var drag: SessionDrag?
    /// Where a finger moving the playhead has it.
    var scrub: Double?
    var scroll = ScrollPosition(idType: Int.self)
    var offset: CGFloat = 0
    var viewport: CGFloat = 600
    var width: CGFloat = 390
    /// When a finger last scrolled the lines, which pauses the lines following the playhead for a while.
    @ObservationIgnored var scrolledAt = Date.distantPast
    @ObservationIgnored var pinchStart: (seconds: Double, time: Double, y: CGFloat)?
    /// When two fingers last pinched. A finger of a pinch that started on the playhead or a handle moves it too, so a
    /// slide that ends this close to a pinch changes nothing.
    @ObservationIgnored var pinchedAt = Date.distantPast
    var pinchedLately: Bool { Date().timeIntervalSince(pinchedAt) < 0.5 }

    static let minSeconds = 10.0
    static let maxSeconds = 480.0
    static let inset: CGFloat = 16
    static let rowHeight: CGFloat = 104
    static let barTop: CGFloat = 24
    static let barHeight: CGFloat = 40
    static var baseline: CGFloat { barTop + barHeight + 2 }
    /// Where the track pills sit, inside the line's own height so that a tap on one never reaches the next line.
    static var labelTop: CGFloat { baseline + 12 }

    init(studio: RecordingStudio) {
        self.studio = studio
        lineSeconds = Self.fit(studio.duration, rows: 9)
    }

    /// Line length that shows `duration` in about `rows` lines, inside the limits.
    static func fit(_ duration: Double, rows: Int) -> Double {
        min(maxSeconds, max(minSeconds, (duration / Double(rows)).rounded(.up)))
    }

    var lane: UUID? { studio.selectedLane ?? studio.lanes.first?.id }
    var lineWidth: CGFloat { max(1, width - 2 * Self.inset) }
    func lineCount(_ duration: Double) -> Int { max(1, Int((duration / lineSeconds).rounded(.up))) }

    func x(_ time: Double, line: Int) -> CGFloat {
        Self.inset + CGFloat((time - Double(line) * lineSeconds) / lineSeconds) * lineWidth
    }

    /// The time at a point of the lines, in the coordinate space "lines".
    func time(at point: CGPoint, duration: Double) -> Double {
        let line = max(0, Int(point.y / Self.rowHeight))
        let fraction = min(1, max(0, Double((point.x - Self.inset) / lineWidth)))
        return min(duration, max(0, (Double(line) + fraction) * lineSeconds))
    }

    /// The line that an edge at `time` shows on: an end exactly between two lines shows at the end of the first.
    func line(of time: Double, end: Bool = false) -> Int {
        let line = Int(time / lineSeconds)
        if end, line > 0, abs(Double(line) * lineSeconds - time) < 1e-9 { return line - 1 }
        return line
    }

    static func snap(_ time: Double) -> Double { (time / RecordingAnalysis.cell).rounded() * RecordingAnalysis.cell }

    // MARK: Pinch

    func pinchChanged(_ magnification: CGFloat, at location: CGPoint, duration: Double) {
        pinchedAt = Date()
        if pinchStart == nil {
            pinchStart = (lineSeconds, time(at: CGPoint(x: location.x, y: location.y + offset), duration: duration), location.y)
        }
        guard let start = pinchStart else { return }
        var seconds = min(Self.maxSeconds, max(Self.minSeconds, start.seconds / Double(max(0.05, magnification))))
        // Steps keep the lines from being laid out again for every point of the pinch.
        seconds = seconds < 60 ? (seconds * 2).rounded() / 2 : (seconds / 2).rounded() * 2
        guard seconds != lineSeconds else { return }
        lineSeconds = seconds
        // The time under the fingers stays on the line under them.
        let row = (start.time / seconds).rounded(.down)
        let target = CGFloat(row) * Self.rowHeight + Self.barTop + Self.barHeight / 2 - start.y
        Task { @MainActor in self.scroll.scrollTo(y: max(0, target)) }
    }

    func pinchEnded() {
        pinchStart = nil
        pinchedAt = Date()
    }

    // MARK: Playing

    func togglePlay(kept: [ClosedRange<Double>]) {
        if studio.state == .playing {
            studio.pause()
            playing = nil
            return
        }
        switch scope {
        case .all:
            studio.play()
            playing = .all
        case .enabled:
            guard !kept.isEmpty else { return }
            studio.play(only: kept, from: studio.position)
            playing = .enabled
        }
    }

    func play(part: RecordingAnalysis.Piece) {
        Haptics.tap()
        studio.play(only: [part.range], from: nil)
        playing = .part(part.range)
    }

    func play(track: StudioTrack) {
        Haptics.tap()
        studio.play(only: track.parts, from: nil)
        playing = .track(track.id)
    }

    func play(from time: Double, kept: [ClosedRange<Double>]) {
        Haptics.tap()
        if studio.state == .playing { studio.pause() }
        studio.seek(to: time)
        playing = nil
        togglePlay(kept: kept)
    }

    /// Scrolls to the playhead's line while it plays, unless a finger scrolled in the last few seconds.
    func follow(_ time: Double) {
        guard Date().timeIntervalSince(scrolledAt) > 4 else { return }
        let top = CGFloat(Int(time / lineSeconds)) * Self.rowHeight
        guard top < offset || top + Self.rowHeight > offset + viewport else { return }
        withAnimation(.easeInOut(duration: 0.35)) { scroll.scrollTo(y: max(0, top - Self.rowHeight)) }
    }
}

struct SessionScreen: View {
    @State private var state: SessionState
    @Environment(\.dismiss) private var dismiss

    init(studio: RecordingStudio) {
        _state = State(initialValue: SessionState(studio: studio))
    }

    var body: some View {
        let studio = state.studio
        let duration = studio.duration
        let snapshot = SessionSnapshot(analysis: state.lane.flatMap { studio.analysis(of: $0) }, tracks: studio.tracks, duration: duration)
        VStack(spacing: 0) {
            SessionTopRow(state: state, name: studio.name, duration: duration) { dismiss() }
                .padding(.horizontal, 16)
            SessionKinds(state: state, snapshot: snapshot)
                .padding(.top, 6)
            if state.showSensitivity {
                SensitivityBars(studio: studio)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            SessionLines(state: state, snapshot: snapshot)
                .padding(.top, 8)
            SessionBottomRow(state: state, snapshot: snapshot)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
        }
        .background(Theme.background.ignoresSafeArea())
        .animation(.easeOut(duration: 0.25), value: state.showSensitivity)
        .onChange(of: studio.state) { _, new in
            if new != .playing { state.playing = nil }
        }
        .tint(Theme.honeyText)
    }
}

/// ✕, the recording's name and its length, and the button that shows the sensitivity bars.
private struct SessionTopRow: View {
    let state: SessionState
    let name: String
    let duration: Double
    let close: () -> Void

    var body: some View {
        ZStack {
            HStack(spacing: 8) {
                Text(name)
                    .font(Theme.font(17, .heavy))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Pill(text: timeText(duration))
            }
            .padding(.horizontal, 56)
            HStack {
                GlassRoundButton(systemImage: "xmark", label: "Close", action: close)
                    .accessibilityIdentifier("session-close")
                Spacer(minLength: 0)
                GlassRoundButton(systemImage: "slider.horizontal.3", label: "Sensitivity",
                                 tint: state.showSensitivity ? Theme.honeyTint : nil) {
                    Haptics.tap()
                    state.showSensitivity.toggle()
                }
                .accessibilityAddTraits(state.showSensitivity ? .isSelected : [])
                .accessibilityIdentifier("session-sensitivity")
            }
        }
        .frame(height: 52)
    }
}

/// A pill for each kind with its icon, its name and how long the recording has of it, which turns the whole kind on or
/// off.
private struct SessionKinds: View {
    let state: SessionState
    let snapshot: SessionSnapshot

    var body: some View {
        let kept = state.studio.keptKinds
        HStack(spacing: 6) {
            ForEach(SoundKind.allCases, id: \.self) { kind in
                KindPill(kind: kind, seconds: snapshot.totals[kind] ?? 0, on: kept.contains(kind)) {
                    Haptics.tick()
                    state.studio.setKept(kind, !kept.contains(kind))
                }
            }
        }
        .padding(.horizontal, 16)
    }
}

private struct KindPill: View {
    let kind: SoundKind
    let seconds: Double
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: kind.symbol)
                    .symbolFont(13, .semibold)
                    .foregroundStyle(on ? kind.color : Theme.muted.opacity(0.6))
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 0) {
                    Text(kind.title)
                        .themeFont(13, .semibold)
                        .foregroundStyle(on ? Theme.ink : Theme.muted.opacity(0.75))
                    Text(timeText(seconds))
                        .monospacedDigit()
                        .themeFont(11, .medium)
                        .foregroundStyle(Theme.muted.opacity(on ? 0.8 : 0.55))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(on ? kind.color.opacity(0.16) : Color.clear, in: .rect(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(on ? Color.clear : Theme.separator, lineWidth: 1))
            .contentShape(.rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(kind.title), \(timeText(seconds))")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("session-kind-\(kind.rawValue)")
    }
}

/// All or Enabled, Play, and the playhead's time.
private struct SessionBottomRow: View {
    @Bindable var state: SessionState
    let snapshot: SessionSnapshot

    var body: some View {
        let studio = state.studio
        HStack(spacing: 12) {
            Picker("Play", selection: $state.scope) {
                ForEach(SessionScope.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("session-scope")
            Spacer(minLength: 0)
            TimelineView(.animation(minimumInterval: 1 / 10, paused: studio.state != .playing)) { _ in
                Text("\(timeText(state.scrub ?? studio.position)) / \(timeText(snapshot.duration))")
                    .monospacedDigit()
                    .themeFont(14, .semibold)
                    .foregroundStyle(Theme.muted)
            }
            Button {
                state.togglePlay(kept: studio.kept)
            } label: {
                Image(systemName: studio.state == .playing ? "pause.fill" : "play.fill")
                    .symbolFont(20, .semibold)
                    .foregroundStyle(Color(Theme.honeyInk))
                    .frame(width: 56, height: 56)
                    .background(Color(Theme.honey), in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(studio.state == .playing ? "Pause" : "Play")
            .accessibilityIdentifier("session-play")
        }
        .frame(height: 64)
    }
}

/// The lines, each holding `lineSeconds` of the recording, in a scroll view that a pinch zooms.
private struct SessionLines: View {
    @Bindable var state: SessionState
    let snapshot: SessionSnapshot

    var body: some View {
        let count = state.lineCount(snapshot.duration)
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(0 ..< count, id: \.self) { line in
                    SessionLine(state: state, snapshot: snapshot, line: line)
                        .frame(height: SessionState.rowHeight)
                        .id(line)
                }
            }
            .overlay(alignment: .topLeading) { SessionPlayhead(state: state, duration: snapshot.duration) }
            // The playhead is inside the space too, so its slide reads the same times as the handles.
            .coordinateSpace(.named("lines"))
            .padding(.bottom, 24)
        }
        .scrollPosition($state.scroll)
        // A handle or the playhead that a hold picked up takes the finger from the lines until it lifts.
        .scrollDisabled(state.drag != nil || state.scrub != nil)
        .accessibilityIdentifier("session-lines")
        .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y + $0.contentInsets.top }) { _, y in state.offset = y }
        .onScrollPhaseChange { _, phase in
            if phase == .interacting { state.scrolledAt = Date() }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            state.width = size.width
            state.viewport = size.height
        }
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in state.pinchChanged(value.magnification, at: value.startLocation, duration: snapshot.duration) }
                .onEnded { _ in state.pinchEnded() }
        )
        .task(id: state.studio.state) {
            while state.studio.state == .playing, !Task.isCancelled {
                state.follow(state.studio.position)
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }
}

/// One line: the bars in the colour of their kind (faint where disabled), a thick line under the enabled time, the
/// parts that a tap enables or disables, the handles at the ends of the enabled parts, and the names of the tracks and
/// parts that start on it.
private struct SessionLine: View {
    let state: SessionState
    let snapshot: SessionSnapshot
    let line: Int

    var body: some View {
        let seconds = state.lineSeconds
        let from = Double(line) * seconds, to = min(snapshot.duration, from + seconds)
        let columns = max(1, Int(state.lineWidth / 3.2))
        let peaks = state.studio.peaks(lane: nil, columns: columns, in: from ... (from + seconds))
        let drag = state.drag
        let parts = snapshot.parts.filter { $0.range.upperBound > from && $0.range.lowerBound < to }
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                draw(&context, peaks: peaks, from: from, to: to, columns: columns, drag: drag)
            }
            ForEach(parts, id: \.range) { part in
                partTarget(part, from: from, to: to)
            }
            ForEach(edges(from: from, to: to), id: \.id) { edge in
                SessionHandle(state: state, region: edge.region, start: edge.start, duration: snapshot.duration)
                    .position(x: state.x(edge.time, line: line), y: SessionState.baseline)
            }
            SessionLabelRow {
                ForEach(snapshot.tracks.filter { state.line(of: $0.range.lowerBound) == line }) { track in
                    trackLabel(track)
                        .layoutValue(key: SessionLabelX.self, value: max(SessionState.inset, state.x(track.range.lowerBound, line: line) + 8))
                }
            }
            .padding(.trailing, SessionState.inset)
            .offset(y: SessionState.labelTop)
            ForEach(parts.filter { state.line(of: $0.range.lowerBound) == line && $0.range.lowerBound >= from }, id: \.range) { part in
                partLabel(part)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: Drawing

    private func draw(_ context: inout GraphicsContext, peaks: [Float], from: Double, to: Double, columns: Int, drag: SessionDrag?) {
        let step = state.lineSeconds / Double(columns)
        let pitch = state.lineWidth / CGFloat(columns)
        let bar = max(1, pitch * 0.62)
        let bottom = SessionState.barTop + SessionState.barHeight
        let change = drag?.change
        let enabled = { (t: Double) -> Bool in
            if let change, change.range.contains(t) { return change.enabled }
            return snapshot.enabled(at: t)
        }
        for c in 0 ..< min(columns, peaks.count) {
            let peak = peaks[c]
            let mid = from + (Double(c) + 0.5) * step
            guard peak >= 0, mid <= to else { break }
            let height = max(1.5, CGFloat(peak) * SessionState.barHeight)
            let x = SessionState.inset + CGFloat(c) * pitch + (pitch - bar) / 2
            let color = snapshot.kind(at: mid).color
            context.fill(Path(roundedRect: CGRect(x: x, y: bottom - height, width: bar, height: height), cornerRadius: bar / 2),
                         with: .color(enabled(mid) ? color : color.opacity(0.28)))
        }
        // The line under the bars: thick and honey under the enabled time, thin under the rest, with a gap where a part
        // ends and the next one starts.
        var t = from
        let cell = RecordingAnalysis.cell
        while t < to - 1e-9 {
            let on = enabled(t + cell / 2)
            var end = t + cell
            while end < to - 1e-9, enabled(end + cell / 2) == on, !snapshot.parts.contains(where: { abs($0.range.lowerBound - end) < 1e-9 }) {
                end += cell
            }
            end = min(end, to)
            let x0 = state.x(t, line: line) + 1, x1 = state.x(end, line: line) - 1
            if x1 > x0 {
                let height: CGFloat = on ? 3 : 1.5
                context.fill(Path(roundedRect: CGRect(x: x0, y: SessionState.baseline - height / 2, width: x1 - x0, height: height),
                                  cornerRadius: height / 2),
                             with: .color(on ? Color(Theme.honey) : Theme.muted.opacity(0.3)))
            }
            t = end
        }
    }

    // MARK: Parts

    /// A tap enables or disables the part, and a long press offers to play or name it.
    private func partTarget(_ part: RecordingAnalysis.Piece, from: Double, to: Double) -> some View {
        let x0 = state.x(max(part.range.lowerBound, from), line: line)
        let x1 = state.x(min(part.range.upperBound, to), line: line)
        let name = state.studio.partName(part.range)
        let label = "\(name ?? part.kind.title), \(part.included ? "enabled" : "disabled"), \(timeText(part.range.lowerBound)) to \(timeText(part.range.upperBound))"
        return Color.clear
            .frame(width: max(1, x1 - x0), height: SessionState.baseline + 8 - (SessionState.barTop - 10))
            .contentShape(Rectangle())
            .onTapGesture {
                guard let lane = state.lane else { return }
                Haptics.tick()
                state.studio.setPart(of: lane, part.range, kept: !part.included)
            }
            .contextMenu {
                Button("Play part", systemImage: "play.fill") { state.play(part: part) }
                Button("Play from here", systemImage: "forward.end.fill") {
                    state.play(from: part.range.lowerBound, kept: state.studio.kept)
                }
                Button(name == nil ? "Name part" : "Rename part", systemImage: "character.cursor.ibeam") {
                    state.editing = SessionEditing(track: false, time: part.range.lowerBound, text: name ?? "")
                }
                Button(part.included ? "Disable part" : "Enable part", systemImage: part.included ? "minus.circle" : "plus.circle") {
                    guard let lane = state.lane else { return }
                    state.studio.setPart(of: lane, part.range, kept: !part.included)
                }
            } preview: {
                SessionPartPreview(part: part, name: name)
            }
            .offset(x: x0, y: SessionState.barTop - 10)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: part.included ? "Disable part" : "Enable part") {
                guard let lane = state.lane else { return }
                state.studio.setPart(of: lane, part.range, kept: !part.included)
            }
            .accessibilityAction(named: "Play part") { state.play(part: part) }
    }

    @ViewBuilder
    private func partLabel(_ part: RecordingAnalysis.Piece) -> some View {
        let x = state.x(part.range.lowerBound, line: line)
        if let editing = state.editing, !editing.track, abs(editing.time - part.range.lowerBound) < 1e-9 {
            SessionNameField(state: state, placeholder: "Part name")
                .frame(width: min(200, state.lineWidth - (x - SessionState.inset)))
                .offset(x: x, y: -2)
        } else if let name = state.studio.partName(part.range) {
            Text(name)
                .themeFont(12, .semibold)
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
                .frame(maxWidth: max(40, SessionState.inset + state.lineWidth - x), alignment: .leading)
                .offset(x: x, y: 2)
                .allowsHitTesting(false)
        }
    }

    // MARK: Handles

    private struct Edge: Identifiable {
        var id: String { "\(time)-\(start)" }
        let region: ClosedRange<Double>
        let start: Bool
        let time: Double
    }

    /// The ends of the enabled parts that show on this line, one of them where the finger has it.
    private func edges(from: Double, to: Double) -> [Edge] {
        let drag = state.drag
        return snapshot.regions.flatMap { region -> [Edge] in
            [true, false].compactMap { start in
                var time = start ? region.lowerBound : region.upperBound
                if let drag, drag.region == region, drag.start == start { time = drag.time }
                guard state.line(of: time, end: !start) == line else { return nil }
                return Edge(region: region, start: start, time: time)
            }
        }
    }

    // MARK: Tracks

    @ViewBuilder
    private func trackLabel(_ track: StudioTrack) -> some View {
        if let editing = state.editing, editing.track, abs(editing.time - track.range.lowerBound) < 1e-9 {
            SessionNameField(state: state, placeholder: "Track name")
                .frame(width: min(220, state.lineWidth * 0.6))
        } else {
            let tracks = snapshot.tracks
            let next = tracks.firstIndex(of: track).map { $0 + 1 < tracks.count } ?? false
            Menu {
                Button("Play track", systemImage: "play.fill") { state.play(track: track) }
                Button(track.name == nil ? "Name track" : "Rename track", systemImage: "character.cursor.ibeam") {
                    state.editing = SessionEditing(track: true, time: track.range.lowerBound, text: track.name ?? "")
                }
                if next {
                    Button("Join with next track", systemImage: "link") { state.studio.joinTrack(at: track.range.lowerBound) }
                }
                if track.joined {
                    Button("Split track", systemImage: "scissors") { state.studio.splitTrack(at: track.range.lowerBound) }
                }
            } label: {
                HStack(spacing: 5) {
                    if track.name != nil {
                        Text("\(track.number)")
                            .monospacedDigit()
                            .themeFont(11, .heavy)
                            .foregroundStyle(Theme.honeyText)
                    }
                    Text(track.title)
                        .themeFont(12, .semibold)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(1)
                    if track.joined {
                        Image(systemName: "link")
                            .symbolFont(10, .semibold)
                            .foregroundStyle(Theme.muted)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Theme.card, in: .capsule)
                .overlay(Capsule().strokeBorder(Theme.cardLine, lineWidth: 1))
                .contentShape(.capsule)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel("\(track.title), \(timeText(track.length))")
            .accessibilityIdentifier("session-track-\(track.number)")
        }
    }
}

/// A short hold, then a slide: how a handle or the playhead is picked up. UIKit's long press fails as soon as a finger
/// moves before the hold is long enough, so a swipe that starts on a handle scrolls the lines and never moves it.
private struct SessionHoldDrag: UIGestureRecognizerRepresentable {
    enum Phase { case began, changed, ended, cancelled }
    var action: (Phase, CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = 0.15
        recognizer.allowableMovement = 8
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        let location = context.converter.location(in: .named("lines"))
        switch recognizer.state {
        case .began: action(.began, location)
        case .changed: action(.changed, location)
        case .ended: action(.ended, location)
        case .cancelled, .failed: action(.cancelled, location)
        default: break
        }
    }
}

/// Where a track pill would like to sit on its line.
private struct SessionLabelX: LayoutValueKey {
    static let defaultValue: CGFloat = 0
}

/// The track pills of one line, each at the start of its track and pushed right past the pill before it, so that the
/// pills of two short tracks never overlap. A pill that reaches the end of the line is cut short.
private struct SessionLabelRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var next = bounds.minX
        for view in subviews {
            let ideal = view.sizeThatFits(.unspecified)
            let x = min(max(bounds.minX + view[SessionLabelX.self], next), bounds.maxX - 44)
            let width = min(ideal.width, bounds.maxX - x)
            view.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(width: width, height: ideal.height))
            next = x + width + 4
        }
    }
}

/// The card that a long press on a part shows above its menu.
private struct SessionPartPreview: View {
    let part: RecordingAnalysis.Piece
    let name: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: part.kind.symbol)
                .symbolFont(15, .semibold)
                .foregroundStyle(part.kind.color)
                .frame(width: 34, height: 34)
                .background(part.kind.color.opacity(0.14), in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text(name ?? part.kind.title)
                    .themeFont(15, .semibold)
                    .foregroundStyle(Theme.ink)
                Text("\(timeText(part.range.lowerBound)) to \(timeText(part.range.upperBound))")
                    .monospacedDigit()
                    .themeFont(13)
                    .foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 12)
            Pill(text: part.included ? "Enabled" : "Disabled", tint: part.included ? Theme.honeyTint : Theme.fill,
                 textColor: part.included ? Theme.honeyText : Theme.muted)
        }
        .padding(14)
        .frame(width: 300)
        .background(Theme.card)
    }
}

/// A field where a track's or a part's name is typed, in its place on the line.
private struct SessionNameField: View {
    let state: SessionState
    let placeholder: String
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: Binding(get: { state.editing?.text ?? "" }, set: { state.editing?.text = $0 }))
            .themeFont(13, .semibold)
            .foregroundStyle(Theme.ink)
            .submitLabel(.done)
            .autocorrectionDisabled()
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Theme.card, in: .capsule)
            .overlay(Capsule().strokeBorder(Theme.honeyText.opacity(0.6), lineWidth: 1.5))
            .focused($focused)
            .onAppear { focused = true }
            .onSubmit(commit)
            .onChange(of: focused) { _, now in if !now { commit() } }
            .accessibilityIdentifier("session-name")
    }

    private func commit() {
        guard let editing = state.editing else { return }
        state.editing = nil
        state.studio.setName(editing.text, at: editing.time, track: editing.track)
    }
}

/// A handle at an end of an enabled part: a slide moves the end, across lines too, in steps of a quarter second, and
/// the part shows where it will end while the finger is down.
private struct SessionHandle: View {
    let state: SessionState
    let region: ClosedRange<Double>
    let start: Bool
    let duration: Double
    /// How far right of the edge the finger landed, so that picking up the handle doesn't move it.
    @State private var grab: CGFloat = 0

    var body: some View {
        let active = state.drag?.region == region && state.drag?.start == start
        ZStack {
            Capsule()
                .fill(Color(Theme.honey))
                .frame(width: 2, height: SessionState.barHeight + 6)
                .offset(y: -(SessionState.barHeight + 6) / 2)
            Circle()
                .fill(Color(Theme.honey))
                .frame(width: active ? 20 : 15, height: active ? 20 : 15)
                .overlay(Circle().strokeBorder(Theme.background, lineWidth: 2))
                .shadow(color: Theme.shadow, radius: 2, y: 1)
        }
        .frame(width: 36, height: 40)
        .contentShape(Rectangle())
        .gesture(SessionHoldDrag { phase, location in
            let edge = start ? region.lowerBound : region.upperBound
            switch phase {
            case .began:
                // Held long enough: the handle is picked up, and a slide moves it from here.
                Haptics.tap()
                grab = location.x - state.x(edge, line: state.line(of: edge, end: !start))
                state.drag = SessionDrag(region: region, start: start, time: edge)
            case .changed:
                let time = SessionState.snap(state.time(at: CGPoint(x: location.x - grab, y: location.y), duration: duration))
                if state.drag?.time != time {
                    Haptics.tick()
                    state.drag = SessionDrag(region: region, start: start, time: time)
                }
            case .ended:
                let time = state.drag?.time
                state.drag = nil
                guard let time, time != edge, let lane = state.lane, !state.pinchedLately else { return }
                state.studio.moveEdge(of: lane, part: region, start: start, to: time)
            case .cancelled:
                state.drag = nil
            }
        })
        .accessibilityLabel(start ? "Start of the enabled part" : "End of the enabled part")
    }
}

/// The playhead across its line, with its time in a pill above the bars that a slide moves.
private struct SessionPlayhead: View {
    let state: SessionState
    let duration: Double
    /// How far right of the playhead the finger landed on the pill.
    @State private var grab: CGFloat = 0

    var body: some View {
        let studio = state.studio
        TimelineView(.animation(minimumInterval: 1 / 30, paused: studio.state != .playing)) { _ in
            let time = state.scrub ?? studio.position
            let line = state.line(of: time, end: time >= duration)
            let x = state.x(time, line: line)
            let top = CGFloat(line) * SessionState.rowHeight
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Theme.ink)
                    .frame(width: 2, height: SessionState.barHeight + 4)
                    .position(x: x, y: top + SessionState.barTop + SessionState.barHeight / 2)
                Text(timeText(time))
                    .monospacedDigit()
                    .themeFont(11, .heavy)
                    .foregroundStyle(Theme.background)
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(Theme.ink, in: .capsule)
                    .frame(width: 64, height: 32)
                    .contentShape(Rectangle())
                    .gesture(SessionHoldDrag { phase, location in scrub(phase, location, x: x) })
                    .position(x: min(max(x, 30), state.width - 30), y: top + 9)
                    .accessibilityLabel("Playhead, \(timeText(time))")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func scrub(_ phase: SessionHoldDrag.Phase, _ location: CGPoint, x: CGFloat) {
        switch phase {
        case .began:
            Haptics.tap()
            grab = location.x - x
            state.scrub = state.studio.position
        case .changed:
            state.scrub = time(at: CGPoint(x: location.x - grab, y: location.y))
        case .ended:
            if let time = state.scrub, time != state.studio.position, !state.pinchedLately { state.studio.seek(to: time) }
            state.scrub = nil
        case .cancelled:
            state.scrub = nil
        }
    }

    /// The time under a finger on the pill, which sits above the bars of its line.
    private func time(at location: CGPoint) -> Double {
        state.time(at: CGPoint(x: location.x, y: location.y + SessionState.barTop), duration: duration)
    }
}
